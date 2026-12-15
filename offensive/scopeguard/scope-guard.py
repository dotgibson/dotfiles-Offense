#!/usr/bin/env python3
# dotfiles-Offense/offensive/scopeguard/scope-guard.py
# ──────────────────────────────────────────────────────────────────────────────
# SCOPE GUARD — refuse a scanner run whose targets are not in the engagement's scope.
#
# `mkengagement` writes scope/scope.txt FIRST so the rules of engagement exist before
# any tool runs. Until now nothing ever READ it: the file was a promise, not a gate.
# This script is the gate. scope-guard.zsh wraps nmap/nxc/ffuf/nuclei/… in the shell
# and calls `check` before the real binary runs; a non-zero exit means the tool never
# starts.
#
# FAIL CLOSED, everywhere. Every path that cannot PROVE a target is in scope refuses:
#   - no active engagement, or no readable scope file           → refuse
#   - an IN SCOPE section with no entries                       → refuse
#   - a scope entry this parser does not understand             → refuse (whole run)
#   - a target it cannot classify, or a target-list file that   → refuse
#     is missing, unreadable, or not a regular file (a FIFO or
#     /dev/fd/N would be consumed by the check and reach the
#     tool empty)
#   - a CIDR that only PARTLY overlaps scope, or that overlaps  → refuse
#     an OUT SCOPE entry the command does not itself --exclude
#   - a hostname with a netmask (scanme.example/24) — checking  → refuse
#     it would need DNS, and this guard never resolves anything
#
# HOSTNAMES ARE MATCHED BY NAME, NEVER RESOLVED. Resolving would send the client's
# names to whatever DNS the box uses before the scope decision is made, and a name
# that resolves into an in-scope CIDR is still not a name the ROE authorized. List the
# names you are authorized to hit. `*.acme.example` covers subdomains only; the apex
# `acme.example` must be listed on its own.
#
# THIS IS A GUARDRAIL, NOT A SANDBOX. `command nmap …`, `/usr/bin/nmap …`, a script, or
# a tool not in the wrapped list all bypass it. It exists to catch the fat-fingered
# octet and the stale shell history, which is how real out-of-scope incidents happen.
#
# The scope file grammar is the one `mkengagement` already writes:
#
#   IN SCOPE   : 10.10.0.0/16, app.acme.example   # comment
#                *.corp.acme.example
#                10.20.0.5-10.20.0.40
#   OUT SCOPE  : 10.10.5.0/24                     # prod DB segment
#                mail.corp.acme.example
#   CONSTRAINTS: …                                # any other LABEL: ends a section
#
# Entries are split on whitespace and commas; `#` starts a comment. An entry is an
# IPv4/IPv6 address or CIDR, an IPv4 range (a.b.c.d-e.f.g.h or a.b.c.d-N), a hostname,
# a `*.` wildcard, or a URL (its host is used).
#
# Usage (normally via the `scope` shell command or the tool wrappers, not by hand):
#   scope-guard.py check --tool nmap [--stdin-targets] -- <tool argv…>
#   scope-guard.py test <target>…      classify + verdict each target, no tool run
#   scope-guard.py show                print the parsed scope
#   scope-guard.py targets             in-scope IP space minus exclusions (CIDRs)
#   common: --scope FILE (default $SCOPE_FILE, else $ENGAGEMENT/scope/scope.txt)
#           --log FILE   (default $SCOPE_GUARD_LOG, else beside the scope file)
#
# Exit status: 0 allowed, 1 refused, 2 usage/internal error (also a refusal).
# Python 3.8+, stdlib only — it runs before the tool, on whatever box the role layer
# is stacked on.
# ──────────────────────────────────────────────────────────────────────────────
import argparse
import ipaddress
import os
import re
import stat
import sys
from datetime import datetime, timezone
from urllib.parse import urlsplit

EXIT_ALLOW, EXIT_REFUSE, EXIT_ERROR = 0, 1, 2

IN_LABELS = {"IN SCOPE", "INSCOPE", "SCOPE", "IN-SCOPE"}
OUT_LABELS = {"OUT SCOPE", "OUT OF SCOPE", "OUTSCOPE", "OUT-OF-SCOPE", "EXCLUDE", "EXCLUDED", "EXCLUSIONS"}
# `LABEL:` followed by whitespace or end of line. The trailing (\s|$) is what keeps an
# uppercase IPv6 like `FE80::1` or a URL scheme (`HTTPS://`) from reading as a label.
LABEL_RE = re.compile(r"^\s*([A-Z][A-Z0-9 _/-]*?)\s*:(?=\s|$)(.*)$")
HOST_LABEL_RE = re.compile(r"^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?$")
# nmap octet syntax: 10.0.0.1-50, 10.0.1,3.0-255, 10.0.0.*
OCTET_RE = r"(?:\*|\d{1,3}(?:-\d{1,3})?(?:,\d{1,3}(?:-\d{1,3})?)*)"
NMAP_RANGE_RE = re.compile(r"^%s\.%s\.%s\.%s$" % ((OCTET_RE,) * 4))
# A dotted token whose last label is one of these is a FILE NAME, not a host, when it
# appears as a free-floating flag value (e.g. `-o out.json`). Positional targets of
# nmap/nxc/masscan never use this list — every positional there is a target.
FILE_EXTS = {
    "txt", "lst", "list", "xml", "json", "jsonl", "csv", "tsv", "html", "htm", "md",
    "nmap", "gnmap", "log", "out", "yaml", "yml", "conf", "cfg", "ini", "py", "sh",
    "zip", "gz", "tar", "req", "pcap", "db", "sqlite", "ndjson", "tmp",
}
FUZZ_KEYWORD = "FUZZ"
MAX_NMAP_RANGE = 1 << 16  # beyond this an octet range is refused as unverifiable


class ScopeError(Exception):
    """The scope file itself is unusable. Always a refusal."""


class Refusal(Exception):
    """A target (or the way it was supplied) cannot be proven in scope."""

    def __init__(self, target, reason):
        super().__init__("%s: %s" % (target, reason))
        self.target, self.reason = target, reason


# ── entries ───────────────────────────────────────────────────────────────────
class HostEntry:
    __slots__ = ("name", "wildcard")

    def __init__(self, name, wildcard):
        self.name, self.wildcard = name, wildcard

    def matches(self, host):
        if self.wildcard:
            return host.endswith("." + self.name)
        return host == self.name

    def __str__(self):
        return ("*." if self.wildcard else "") + self.name


def normalize_host(raw):
    h = raw.strip().rstrip(".").lower()
    if not h or len(h) > 253:
        return None
    labels = h.split(".")
    if not all(HOST_LABEL_RE.match(lb) for lb in labels):
        return None
    return h


def ipv4_range(text):
    """a.b.c.d-e.f.g.h or a.b.c.d-N → list of networks, else None."""
    if text.count("-") != 1:
        return None
    lo, hi = text.split("-")
    try:
        start = ipaddress.IPv4Address(lo)
    except ValueError:
        return None
    if hi.isdigit() and "." not in hi:
        hi = lo.rsplit(".", 1)[0] + "." + hi
    try:
        end = ipaddress.IPv4Address(hi)
    except ValueError:
        return None
    if end < start:
        return None
    return list(ipaddress.summarize_address_range(start, end))


def parse_ip(text):
    """An address or CIDR → [network], an IPv4 range → [networks], else None."""
    try:
        return [ipaddress.ip_network(text, strict=False)]
    except ValueError:
        pass
    return ipv4_range(text)


def parse_scope_entry(tok):
    """One scope-file token → list of networks or [HostEntry]. Raises ScopeError."""
    raw = tok
    if "://" in tok:
        host = urlsplit(tok).hostname
        if not host:
            raise ScopeError("scope entry %r: URL has no host" % raw)
        tok = host
    nets = parse_ip(tok)
    if nets:
        return nets
    wildcard = tok.startswith("*.")
    name = normalize_host(tok[2:] if wildcard else tok)
    if name is None:
        raise ScopeError("scope entry %r is not an IP, CIDR, range, hostname or *.wildcard" % raw)
    return [HostEntry(name, wildcard)]


class Scope:
    def __init__(self, path):
        self.path = path
        self.in_nets, self.out_nets = [], []
        self.in_hosts, self.out_hosts = [], []
        self._parse()
        if not (self.in_nets or self.in_hosts):
            raise ScopeError("IN SCOPE is empty in %s — nothing is authorized yet" % path)
        self.in_union = list(ipaddress.collapse_addresses(n for n in self.in_nets if n.version == 4)) + list(
            ipaddress.collapse_addresses(n for n in self.in_nets if n.version == 6)
        )

    def _parse(self):
        try:
            with open(self.path, encoding="utf-8") as fh:
                lines = fh.read().splitlines()
        except OSError as e:
            raise ScopeError("cannot read scope file %s (%s)" % (self.path, e.strerror or e))
        section = None
        for n, line in enumerate(lines, 1):
            m = LABEL_RE.match(line)
            if m:
                label = " ".join(m.group(1).split())
                section = "in" if label in IN_LABELS else "out" if label in OUT_LABELS else None
                body = m.group(2)
            else:
                body = line
            if section is None:
                continue
            body = body.split("#", 1)[0]
            for tok in re.split(r"[\s,]+", body):
                if not tok or tok in ("-", "*", "•"):
                    continue
                try:
                    entries = parse_scope_entry(tok)
                except ScopeError as e:
                    raise ScopeError("%s line %d: %s" % (self.path, n, e))
                for e in entries:
                    if isinstance(e, HostEntry):
                        (self.in_hosts if section == "in" else self.out_hosts).append(e)
                    else:
                        (self.in_nets if section == "in" else self.out_nets).append(e)

    # ── verdicts ─────────────────────────────────────────────────────────────
    def check_net(self, raw, net, excludes=()):
        if not any(net.version == u.version and net.subnet_of(u) for u in self.in_union):
            if any(net.version == u.version and net.overlaps(u) for u in self.in_union):
                raise Refusal(raw, "only partly inside IN SCOPE")
            raise Refusal(raw, "not in IN SCOPE")
        cover = list(ipaddress.collapse_addresses(e for e in excludes if e.version == net.version))
        for out in self.out_nets:
            if out.version != net.version or not out.overlaps(net):
                continue
            hit = out if out.subnet_of(net) else net
            if any(hit.subnet_of(c) for c in cover):
                continue  # the command itself --excludes it
            what = "is" if net.subnet_of(out) else "overlaps"
            raise Refusal(raw, "%s OUT SCOPE %s" % (what, out))

    def check_host(self, raw, host):
        if FUZZ_KEYWORD.lower() in host.split("."):
            # vhost/subdomain fuzzing: the fuzzed label can become ANY name under the
            # suffix, so the suffix must be wildcard-authorized and hold no exclusion.
            labels = host.split(".")
            suffix = ".".join(labels[labels.index(FUZZ_KEYWORD.lower()) + 1:])
            if not suffix:
                raise Refusal(raw, "fuzzed host has no fixed suffix")
            if not any(e.wildcard and (suffix == e.name or suffix.endswith("." + e.name)) for e in self.in_hosts):
                raise Refusal(raw, "fuzzing names under %s needs *.%s in IN SCOPE" % (suffix, suffix))
            for e in self.out_hosts:
                # an excluded name somewhere under the suffix, or a wildcard exclusion
                # that swallows the whole suffix — either way a fuzzed name can land on it
                below = e.name.endswith("." + suffix)
                covers = e.wildcard and (suffix == e.name or suffix.endswith("." + e.name))
                if below or covers:
                    raise Refusal(raw, "fuzzing %s could reach OUT SCOPE %s" % (suffix, e))
            return
        for e in self.out_hosts:
            if e.matches(host):
                raise Refusal(raw, "matches OUT SCOPE %s" % e)
        if not any(e.matches(host) for e in self.in_hosts):
            raise Refusal(raw, "host not listed in IN SCOPE (names are matched, never resolved)")


# ── target classification ─────────────────────────────────────────────────────
class Target:
    __slots__ = ("raw", "nets", "host")

    def __init__(self, raw, nets=None, host=None):
        self.raw, self.nets, self.host = raw, nets, host


def nmap_octets(spec):
    vals = set()
    if spec == "*":
        return set(range(256))
    for part in spec.split(","):
        a, _, b = part.partition("-")
        lo, hi = int(a), int(b) if b else int(a)
        if lo > 255 or hi > 255 or hi < lo:
            raise ValueError
        vals.update(range(lo, hi + 1))
    return vals


def nmap_range_nets(raw):
    specs = raw.split(".")
    try:
        octs = [sorted(nmap_octets(s)) for s in specs]
    except ValueError:
        return None
    count = 1
    for o in octs:
        count *= len(o)
    if count > MAX_NMAP_RANGE:
        raise Refusal(raw, "octet range expands to %d addresses — split it or use a CIDR" % count)
    addrs = (
        ipaddress.IPv4Address("%d.%d.%d.%d" % (a, b, c, d))
        for a in octs[0] for b in octs[1] for c in octs[2] for d in octs[3]
    )
    return list(ipaddress.collapse_addresses(addrs))


# Fuzzing keywords. ffuf substitutes a keyword ANYWHERE in a URL or header value, and
# `-w list.txt:KW` names custom ones. A keyword that is a WHOLE hostname label can be
# reasoned about — the label becomes any name under the suffix, so the suffix must be
# wildcard-authorized with no exclusion beneath it. A keyword INSIDE a label
# (preFUZZ.acme.example) can produce names no rule here can enumerate, so it refuses.
DEFAULT_KEYWORDS = frozenset({FUZZ_KEYWORD})
_keywords = set(DEFAULT_KEYWORDS)


def fuzz_host(raw, host):
    """Host text with its original case → normalized name, whole-label keywords
    rewritten to the `fuzz` sentinel label. None when not a valid hostname."""
    out = []
    for lb in host.rstrip(".").split("."):
        if lb in _keywords:
            out.append(FUZZ_KEYWORD.lower())
        elif any(k in lb for k in _keywords):
            raise Refusal(raw, "fuzz keyword inside a hostname label cannot be checked — fuzz a whole label")
        else:
            out.append(lb)
    return normalize_host(".".join(out))


def _host_target(raw, host):
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    nets = parse_ip(host)
    if nets:
        return Target(raw, nets=nets)
    name = fuzz_host(raw, host)
    return Target(raw, host=name) if name else None


def url_host(tok):
    """The authority's host, CASE PRESERVED (urlsplit().hostname lowercases, which
    would hide a keyword). None when there is no host."""
    netloc = urlsplit(tok).netloc.rsplit("@", 1)[-1]
    if netloc.startswith("["):
        end = netloc.find("]")
        return netloc[: end + 1] if end > 0 else None
    return (netloc.rsplit(":", 1)[0] if ":" in netloc else netloc) or None


HOST_HEADER_RE = re.compile(r"(?i)^\s*host\s*:\s*(\S+)\s*$")


def classify(tok, strict):
    """A token → Target, or None when it is not target-shaped.

    strict=True: the token IS a target (a positional, or a -u/-iL value) — anything
    unrecognisable raises a Refusal. strict=False: a free-floating flag value — only
    obviously target-shaped tokens (URL, IP, dotted hostname) count.
    """
    raw = tok
    m = HOST_HEADER_RE.match(tok)
    if m:
        # A `-H "Host: x"` header names the vhost actually requested: once recognized it
        # is a definite target, so it is classified STRICTLY — a single-label or
        # file-looking name must not slip past as "not target-shaped".
        t = classify(m.group(1), strict=True)
        t.raw = raw
        return t
    if re.search(r"\s", tok):
        if strict:
            raise Refusal(raw, "unrecognized target")
        return None
    if "://" in tok:
        try:
            host = url_host(tok)
        except ValueError:
            host = None
        if not host:
            if strict:
                raise Refusal(raw, "URL has no host")
            return None
        t = _host_target(raw, host)
        if t is None:
            raise Refusal(raw, "URL host is not a valid hostname or IP")
        return t
    nets = parse_ip(tok)
    if nets:
        return Target(raw, nets=nets)
    if NMAP_RANGE_RE.match(tok) and re.search(r"[-,*]", tok):
        nets = nmap_range_nets(tok)
        if nets:
            return Target(raw, nets=nets)
    if "/" in tok and normalize_host(tok.split("/", 1)[0]) and tok.split("/", 1)[1].isdigit():
        raise Refusal(raw, "hostname with a netmask cannot be checked without DNS — list the CIDR instead")
    # host:port (but not a bare IPv6, already handled by parse_ip above)
    hp = tok
    if tok.count(":") == 1:
        h, _, port = tok.partition(":")
        if port.isdigit():
            hp = h
            nets = parse_ip(h)
            if nets:
                return Target(raw, nets=nets)
    if strict:
        t = _host_target(raw, hp)
        if t is None:
            raise Refusal(raw, "unrecognized target")
        return t
    if "@" in tok or "=" in tok or tok.startswith("-"):
        return None
    if "." not in hp or not normalize_host(hp.replace(FUZZ_KEYWORD, "x")):
        return None
    name = fuzz_host(raw, hp)
    if not name:
        return None
    tld = name.rsplit(".", 1)[1]
    if not tld.isalpha() or tld in FILE_EXTS or os.path.exists(tok):
        return None
    return Target(raw, host=name)


# ── per-tool argv knowledge ───────────────────────────────────────────────────
# Flags are listed ONLY where the knowledge is certain. The asymmetry is the safety
# property: an unknown flag consumes nothing, so its value is classified as if it
# were a target (worst case: a false refusal). Listing a BOOLEAN flag as value-taking
# would swallow whatever follows it — a false ALLOW — so a flag goes in `skip`/`value`
# only when it definitely takes an argument. As a second line of defence, a skip/value
# flag never consumes a following token that is itself a flag (`-sa -request req.txt`
# reads -request, not "the value of -sa"), so a mislisted boolean can only swallow a
# bare word, never the option that carries the target.
#
#   positional  every non-flag argument is a target (strict); else heuristic
#   target      flag whose value is a target (strict)
#   files       flag whose value is a FILE of targets, one per line
#   rawreq      flag whose value is a raw HTTP request file (Host: / request line)
#   excludes    flag whose value lists addresses the tool itself will skip
#   skip        value-taking flag whose value is never a target (output, wordlist,
#               creds, proxy — a proxy at 127.0.0.1:8080 is not a target)
#   value       value-taking flag whose value is checked heuristically
#   arity       skip flags taking more than one value: an int, or "+" for "every
#               following non-flag token" (nxc's argparse nargs="+" on -u/-p/-H)
#   split       comma-separated target lists (-u a.example,b.example)
#   stdin       reads targets from stdin when piped
#   subcmd      number of leading positionals that are verbs, not targets
#   mode        the first positional is a mode (gobuster dir|dns|vhost|fuzz); the
#               mode_* tables add flags that only exist in that mode
#   attached    short flags accept an attached value (-uhttp://x, -iLhosts.txt)
#   deny        flags that pick targets the guard cannot see (nmap -iR random hosts,
#               a config/resume file, nuclei -uncover's search results) — refused
#   info        flags that make a run target-free by design (help, version, update);
#               a run with NO target and none of these is refused, because a target
#               the guard did not find is still a target (ffuf's default config, …)
#
# Header flags (-H/--headers) are deliberately NOT in any `skip` set: `-H "Host: x"`
# is how vhost fuzzing picks its target, so a header value is always looked at.
COMMON_INFO = {"-h", "--help", "-help", "-hh", "-V", "--version", "-version"}
GO_UPDATE_INFO = {"-update", "-up", "-ut", "-update-templates", "-utd", "-tv", "-templates-version"}
TOOLS = {
    "nmap": dict(
        positional=True,
        attached=True,
        files={"-iL"},
        excludes={"--exclude", "--excludefile"},
        skip={
            "-oN", "-oX", "-oG", "-oA", "-oS", "-oM", "-e", "-S", "-D", "--dns-servers",
            "--datadir", "--servicedb", "--versiondb", "--stylesheet",
            "--script", "--script-args", "--script-args-file", "--proxies", "--spoof-mac",
            "-g", "--source-port", "--data", "--data-string", "--data-length", "--ip-options",
        },
        value={
            "-p", "--exclude-ports", "--top-ports", "--port-ratio", "--min-rate", "--max-rate",
            "--max-retries", "--host-timeout", "--scan-delay", "--max-scan-delay",
            "--min-hostgroup", "--max-hostgroup", "--min-parallelism", "--max-parallelism",
            "--min-rtt-timeout", "--max-rtt-timeout", "--initial-rtt-timeout", "--ttl",
            "--mtu", "--version-intensity", "--script-timeout", "--stats-every",
            "-sI", "-b",
        },
        deny={"-iR", "--resume"},
        info=COMMON_INFO | {"--iflist"},
    ),
    "masscan": dict(
        positional=True,
        attached=True,
        files={"-iL", "--includefile"},
        excludes={"--exclude", "--excludefile"},
        skip={
            "-oX", "-oL", "-oJ", "-oG", "-oB", "-oD", "--output-filename",
            "--adapter", "-e", "--adapter-ip", "--adapter-mac", "--router-mac",
            "--source-ip", "--source-port",
        },
        value={"-p", "--ports", "--rate", "--retries", "--wait", "--ttl", "--top-ports"},
        # a config or paused-scan file carries its own `range =` lines
        deny={"-c", "--conf", "--resume"},
        info=COMMON_INFO | {"--echo", "--iflist", "--readscan"},
    ),
    "nxc": dict(
        positional=True,
        subcmd=1,
        positional_files=True,
        attached=True,
        target={"--kdcHost"},
        skip={
            "-u", "--username", "-p", "--password", "-H", "--hash", "--hashes", "-d",
            "--domain", "-M", "--module", "-o", "--options", "-x", "-X", "--log",
            "--aesKey", "--exec-method", "--codec", "--dns-server", "--put-file",
            "--get-file", "-t", "--threads", "--timeout", "--jitter", "--port",
            "--gfail-limit", "--ufail-limit", "--fail-limit", "--collection",
            # ldap roast flags whose value is an OUTPUT FILE, never a target:
            # `--asreproast asrep.txt` / `--kerberoasting spns.txt`. Without these the
            # guard reads the filename as a positional and fails closed on a clean run.
            "--asreproast", "--kerberoasting",
        },
        arity={
            "-u": "+", "--username": "+", "-p": "+", "--password": "+", "-H": "+",
            "--hash": "+", "--hashes": "+", "--aesKey": "+", "-M": "+", "--module": "+",
            "-o": "+", "--options": "+", "--put-file": 2, "--get-file": 2,
        },
        info=COMMON_INFO | {"-L", "--list-modules", "--options"},
    ),
    "ffuf": dict(
        target={"-u"},
        rawreq={"-request"},
        skip={
            "-w", "-o", "-of", "-od", "-x", "-replay-proxy", "-b", "-d", "-X",
            "-request-proto", "-e", "-input-cmd", "-input-num", "-mode",
            "-fc", "-fl", "-fr", "-fs", "-fw", "-ft", "-mc", "-ml", "-mr", "-ms", "-mw",
            "-mt", "-t", "-p", "-rate", "-timeout", "-maxtime", "-maxtime-job",
            "-recursion-depth", "-recursion-strategy", "-debug-log", "-ack",
            "-cc", "-ck", "-search", "-scraperfile", "-scrapers",
        },
        # an explicit config can carry its own URL and Host header
        deny={"-config"},
        info=COMMON_INFO,
    ),
    "feroxbuster": dict(
        target={"-u", "--url"},
        attached=True,
        stdin_flag="--stdin",
        rawreq={"--request-file"},
        skip={
            "-w", "--wordlist", "-o", "--output", "-p", "--proxy", "-P", "--replay-proxy",
            "-b", "--cookies", "-x", "--extensions", "-m", "--methods",
            "--data", "-a", "--user-agent", "-t", "--threads", "-d", "--depth",
            "-L", "--scan-limit", "--rate-limit", "--time-limit", "-T", "--timeout",
            "-s", "--status-codes", "-C", "--filter-status", "-S", "--filter-size",
            "-W", "--filter-words", "-N", "--filter-lines", "-X", "--filter-regex",
            "--filter-similar-to", "--dont-scan", "--debug-log",
            "--parallel", "--server-certs", "--client-cert", "--client-key", "--protocol",
            "-R", "--replay-codes", "--query", "-Q",
        },
        # a saved state restores the previous run's targets unchecked
        deny={"--resume-from"},
        info=COMMON_INFO | {"-U", "--update"},
    ),
    "gobuster": dict(
        mode=True,
        target={"-u", "--url"},
        skip={
            "-w", "--wordlist", "-o", "--output", "--proxy", "-c",
            "--cookies", "-x", "--extensions", "-a", "--useragent", "-t", "--threads",
            "--delay", "--timeout", "-s", "--status-codes", "-b",
            "--status-codes-blacklist", "-p", "--pattern",
            "--exclude-length", "-m", "--method", "-U", "--username", "-P", "--password",
            "--retry-attempts", "--client-cert-pem", "--client-cert-pem-key",
            "--client-cert-p12", "--client-cert-p12-password", "--domain-wordlist",
        },
        # -r is a RESOLVER only in dns mode; in the HTTP modes it is the boolean
        # follow-redirect switch and must consume nothing.
        mode_skip={"dns": {"-r", "--resolver"}},
        # dns mode: -d is a SUFFIX every wordlist entry is prepended to, so it is
        # checked as a fuzzed name (FUZZ.<domain>), not as one host.
        mode_fuzz_suffix={"dns": {"-d", "--domain"}},
        info=COMMON_INFO | {"help", "version", "completion"},
    ),
    "nuclei": dict(
        target={"-u", "-target"},
        files={"-l", "-list"},
        split=True,
        stdin=True,
        deny={"-uc", "-uncover", "-uq", "-uncover-query", "-resume"},
        skip={
            "-t", "-templates", "-w", "-workflows", "-o", "-output", "-p", "-proxy",
            "-config", "-tags", "-etags", "-itags", "-severity", "-s",
            "-es", "-id", "-eid", "-et", "-tc", "-a", "-author", "-pt", "-ept", "-rc",
            "-c", "-rl", "-rate-limit", "-bs", "-timeout", "-retries", "-stats-interval",
            "-se", "-me", "-markdown-export", "-je", "-jle", "-tp",
            "-iserver", "-itoken", "-V", "-var", "-r", "-resolvers",
            "-cc", "-trace-log", "-error-log", "-ud", "-im",
            "-input-mode", "-headless-options",
        },
        info=COMMON_INFO | GO_UPDATE_INFO | {"-tl", "-td"},
    ),
    "httpx-toolkit": dict(
        target={"-u", "-target"},
        files={"-l", "-list"},
        split=True,
        stdin=True,
        skip={
            "-o", "-output", "-http-proxy", "-proxy", "-r", "-resolvers", "-ports",
            "-p", "-path", "-x", "-mc", "-ml", "-fc", "-fl", "-ms", "-fs", "-er", "-t",
            "-threads", "-rl", "-rate-limit", "-timeout", "-retries", "-srd",
            "-store-response-dir", "-config", "-body",
        },
        info=COMMON_INFO | GO_UPDATE_INFO,
    ),
    "katana": dict(
        target={"-u"},
        files={"-list"},
        split=True,
        stdin=True,
        skip={
            "-o", "-output", "-proxy", "-config", "-d", "-depth",
            "-ct", "-crawl-duration", "-c", "-concurrency", "-p", "-parallelism",
            "-rl", "-rate-limit", "-timeout", "-retry", "-f", "-field", "-sf",
            "-store-field", "-ef", "-em", "-mr", "-fr", "-cs", "-crawl-scope", "-cos",
            "-srd", "-store-response-dir", "-r", "-resolvers", "-fc",
        },
        info=COMMON_INFO | GO_UPDATE_INFO,
    ),
}
TOOLS["netexec"] = TOOLS["nxc"]


def read_target_file(flag, path):
    try:
        st = os.stat(path)
    except OSError:
        raise Refusal(path, "%s target file not found" % flag)
    if not stat.S_ISREG(st.st_mode):
        # A FIFO / process substitution / /dev/fd/N would be drained by this check
        # and reach the tool empty — refuse rather than read it.
        raise Refusal(path, "%s target file is not a regular file — write it to disk first" % flag)
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            lines = fh.read().splitlines()
    except OSError as e:
        raise Refusal(path, "%s target file unreadable (%s)" % (flag, e.strerror))
    return [ln.strip() for ln in lines if ln.strip() and not ln.lstrip().startswith("#")]


def raw_request_targets(flag, path):
    """Every host a raw request file can send to: the Host header AND, for an
    absolute-form request line (`GET http://x/ HTTP/1.1`), its authority — ffuf
    rewrites Host from that URL, so checking the header alone would be wrong."""
    lines = read_target_file(flag, path)
    found = []
    if lines:
        parts = lines[0].split()
        if len(parts) >= 2 and "://" in parts[1]:
            found.append(parts[1])
    for ln in lines[1:]:
        m = re.match(r"(?i)^host\s*:\s*(\S+)", ln)
        if m:
            found.append(m.group(1))
            break
    if not found:
        raise Refusal(path, "%s request file has no Host: header" % flag)
    return found


def _looks_like_flag(tok):
    return tok.startswith("-") and len(tok) > 1


def extract(tool, argv, stdin_lines=None):
    """argv → (targets, excludes). Raises Refusal for anything unverifiable."""
    global _keywords
    spec = TOOLS[tool]
    targets, excludes = [], []
    positional_seen = 0
    mode = None
    files = spec.get("files", set())
    tflags = spec.get("target", set())
    rawreq = spec.get("rawreq", set())
    excl = spec.get("excludes", set())
    value = spec.get("value", set())
    deny = spec.get("deny", set())
    arity = spec.get("arity", {})

    # ffuf `-w list.txt:KW` names a custom keyword; collect them before classifying.
    _keywords = set(DEFAULT_KEYWORDS)
    if tool == "ffuf":
        for j, t in enumerate(argv):
            val = argv[j + 1] if t == "-w" and j + 1 < len(argv) else (t[3:] if t.startswith("-w=") else None)
            if val and ":" in val:
                kw = val.rsplit(":", 1)[1]
                if re.match(r"^[A-Za-z0-9_]+$", kw):
                    _keywords.add(kw)

    def add(tok, strict, split=False):
        for part in (tok.split(",") if split else [tok]):
            if not part:
                continue
            t = classify(part, strict)
            if t is not None:
                targets.append(t)

    def add_excludes(flag, val):
        items = read_target_file(flag, val) if flag.endswith("file") else val.split(",")
        for it in items:
            nets = parse_ip(it.strip())
            if nets:
                excludes.extend(nets)

    i, end_of_flags = 0, False
    while i < len(argv):
        tok = argv[i]
        i += 1
        if not end_of_flags and tok == "--":
            end_of_flags = True
            continue
        if not end_of_flags and _looks_like_flag(tok):
            skip = spec.get("skip", set()) | spec.get("mode_skip", {}).get(mode, set())
            fuzz_sfx = spec.get("mode_fuzz_suffix", {}).get(mode, set())
            # `-flag=value` and `--flag=value`: Go's flag package, pflag, clap, argparse
            # and getopt_long_only all accept the single-dash spelling too.
            flag, eq, val = tok.partition("=")
            attached = None
            if not eq and flag not in deny | files | tflags:
                for f in sorted(deny | files | tflags, key=len, reverse=True):
                    if f.startswith("--") or not tok.startswith(f):
                        continue
                    # -iL/-list style (3+ chars) always; a 2-char flag only for tools
                    # whose parser really takes -uVALUE (nmap, clap, argparse)
                    if len(f) >= 3 or spec.get("attached"):
                        flag, attached = f, tok[len(f):]
                        break
            if flag in deny:
                raise Refusal(flag, "this flag chooses targets the scope guard cannot check")
            target_like = flag in files | tflags | rawreq | excl | fuzz_sfx
            takes = target_like or flag in skip | value
            if takes and not eq and attached is None:
                n = arity.get(flag, 1)
                if target_like:
                    if i >= len(argv) or _looks_like_flag(argv[i]):
                        raise Refusal(flag, "flag is missing its value")
                    val = argv[i]
                    i += 1
                else:
                    vals = []
                    while i < len(argv) and not _looks_like_flag(argv[i]) and (n == "+" or len(vals) < n):
                        vals.append(argv[i])
                        i += 1
                    if flag in value:
                        for v in vals:
                            add(v, strict=False)
                    continue  # a skip/value flag with no value just behaves as a boolean
            elif attached is not None:
                val = attached
            elif not takes:
                if eq:
                    add(val, strict=False)  # unknown -flag=value: look at the value
                continue
            if flag in files:
                for ln in read_target_file(flag, val):
                    add(ln, strict=True, split=spec.get("split", False))
            elif flag in rawreq:
                for t in raw_request_targets(flag, val):
                    add(t, strict=True)
            elif flag in fuzz_sfx:
                add(FUZZ_KEYWORD + "." + val.lstrip("."), strict=True)
            elif flag in tflags:
                add(val, strict=True, split=spec.get("split", False))
            elif flag in excl:
                add_excludes(flag, val)
            elif flag in value:
                add(val, strict=False)
            continue
        positional_seen += 1
        if spec.get("mode") and positional_seen == 1:
            mode = tok  # gobuster dir|dns|vhost|fuzz|…
            continue
        if positional_seen <= spec.get("subcmd", 0):
            continue  # nxc smb|ldap|winrm…
        if spec.get("positional"):
            if spec.get("positional_files") and os.path.isfile(tok):
                for ln in read_target_file("target", tok):
                    add(ln, strict=True)
            else:
                add(tok, strict=True)
        else:
            add(tok, strict=False)

    # gobuster vhost --append-domain sends Host: <word>.<url host> — a fuzzed name.
    if tool == "gobuster" and mode == "vhost" and "--append-domain" in argv:
        for t in list(targets):
            if t.host:
                add(FUZZ_KEYWORD + "." + t.host, strict=True)

    for ln in stdin_lines or ():
        if ln.strip() and not ln.lstrip().startswith("#"):
            add(ln.strip(), strict=True, split=spec.get("split", False))
    return targets, excludes


def target_free_ok(tool, argv):
    """A run with no target is allowed only when it is target-free BY DESIGN."""
    spec = TOOLS[tool]
    if not argv:
        return True
    if any(t.partition("=")[0] in spec.get("info", ()) for t in argv):
        return True
    words = [t for t in argv if not _looks_like_flag(t)]
    # `nxc smb` / `gobuster dir` alone print usage
    return len(argv) == len(words) == 1 and (spec.get("subcmd") or spec.get("mode"))


# ── logging ───────────────────────────────────────────────────────────────────
def default_log(scope_path):
    if os.environ.get("SCOPE_GUARD_LOG"):
        return os.environ["SCOPE_GUARD_LOG"]
    if scope_path:
        return os.path.join(os.path.dirname(os.path.abspath(scope_path)), "scope-guard.log")
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")
    return os.path.join(state, "dotfiles-offense", "scope-guard.log")


def write_log(path, verdict, tool, detail):
    """One line per decision. Targets and reasons only — NEVER argv, which carries
    passwords and hashes (nxc -p/-H). A log that cannot be written is reported but
    does not flip the verdict: a refusal still refuses."""
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    line = "%s %-6s %-13s %s\n" % (stamp, verdict, tool, detail)
    try:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(line)
    except (OSError, ValueError) as e:
        print("scope-guard: could not write log %s (%s)" % (path, getattr(e, "strerror", None) or e), file=sys.stderr)


# ── commands ──────────────────────────────────────────────────────────────────
def resolve_scope_path(arg):
    if arg:
        return arg
    if os.environ.get("SCOPE_FILE"):
        return os.environ["SCOPE_FILE"]
    eng = os.environ.get("ENGAGEMENT")
    if eng:
        return os.path.join(eng, "scope", "scope.txt")
    return None


def say(msg):
    print("scope-guard: " + msg, file=sys.stderr)


def load_scope(path):
    if not path:
        raise ScopeError("no active engagement ($ENGAGEMENT unset) — run mkengagement/eng first")
    return Scope(path)


def verdicts(scope, targets, excludes=()):
    refused = []
    for t in targets:
        try:
            if t.nets is not None:
                for n in t.nets:
                    scope.check_net(t.raw, n, excludes)
            else:
                scope.check_host(t.raw, t.host)
        except Refusal as r:
            refused.append(r)
    return refused


def cmd_check(a):
    tool = a.tool
    scope_path = resolve_scope_path(a.scope)
    log = a.log or default_log(scope_path)
    argv = list(a.argv)
    if argv and argv[0] == "--":
        argv = argv[1:]
    if tool not in TOOLS:
        say("%s is not a tool this guard understands — refusing" % tool)
        write_log(log, "REFUSE", tool, 'reason="unknown tool"')
        return EXIT_REFUSE
    stdin_lines = None
    spec = TOOLS[tool]
    if a.stdin_targets and (spec.get("stdin") or spec.get("stdin_flag") in argv):
        stdin_lines = sys.stdin.read().splitlines()
    try:
        targets, excludes = extract(tool, argv, stdin_lines)
    except Refusal as r:
        say("REFUSED %s — %s: %s" % (tool, r.target, r.reason))
        write_log(log, "REFUSE", tool, 'target=%s reason="%s"' % (r.target, r.reason))
        return EXIT_REFUSE
    if not targets:
        if target_free_ok(tool, argv):
            return EXIT_ALLOW  # --help, --version, -update-templates … nothing to hit
        reason = "no target found to check — a target the guard cannot see is still a target"
        say("REFUSED %s — %s" % (tool, reason))
        write_log(log, "REFUSE", tool, 'reason="%s"' % reason)
        return EXIT_REFUSE
    try:
        scope = load_scope(scope_path)
    except ScopeError as e:
        say("REFUSED %s — %s" % (tool, e))
        write_log(log, "REFUSE", tool, 'targets=%s reason="%s"' % (",".join(t.raw for t in targets), e))
        return EXIT_REFUSE
    refused = verdicts(scope, targets, excludes)
    if refused:
        for r in refused:
            say("REFUSED %s — %s: %s" % (tool, r.target, r.reason))
            write_log(log, "REFUSE", tool, 'target=%s reason="%s" scope=%s' % (r.target, r.reason, scope.path))
        say("nothing ran. Fix the target or the scope file (%s)." % scope.path)
        return EXIT_REFUSE
    write_log(log, "ALLOW", tool, "targets=%s" % ",".join(sorted({t.raw for t in targets})))
    return EXIT_ALLOW


def cmd_test(a):
    try:
        scope = load_scope(resolve_scope_path(a.scope))
    except ScopeError as e:
        say(str(e))
        return EXIT_REFUSE
    rc = EXIT_ALLOW
    for raw in a.targets:
        try:
            t = classify(raw, strict=True)
            refused = verdicts(scope, [t])
        except Refusal as r:
            refused = [r]
        if refused:
            rc = EXIT_REFUSE
            print("OUT   %s  (%s)" % (raw, "; ".join(r.reason for r in refused)))
        else:
            print("IN    %s" % raw)
    return rc


def cmd_show(a):
    try:
        scope = load_scope(resolve_scope_path(a.scope))
    except ScopeError as e:
        say(str(e))
        return EXIT_REFUSE
    print("scope file : %s" % scope.path)
    print("IN SCOPE   :")
    for e in scope.in_nets + scope.in_hosts:
        print("  + %s" % e)
    print("OUT SCOPE  :")
    for e in scope.out_nets + scope.out_hosts:
        print("  - %s" % e)
    return EXIT_ALLOW


def cmd_targets(a):
    try:
        scope = load_scope(resolve_scope_path(a.scope))
    except ScopeError as e:
        say(str(e))
        return EXIT_REFUSE
    for net in scope.in_union:
        pieces = [net]
        for out in scope.out_nets:
            nxt = []
            for p in pieces:
                if out.version == p.version and out.overlaps(p):
                    if p.subnet_of(out):
                        continue
                    nxt.extend(p.address_exclude(out))
                else:
                    nxt.append(p)
            pieces = nxt
        for p in ipaddress.collapse_addresses(pieces):
            print(p)
    out_names = {e.name for e in scope.out_hosts if not e.wildcard}
    for e in scope.in_hosts:
        if e.wildcard:
            say("*.%s cannot be enumerated — list concrete names to scan them" % e.name)
        elif e.name not in out_names and not any(o.matches(e.name) for o in scope.out_hosts):
            print(e.name)
    return EXIT_ALLOW


def main(argv=None):
    p = argparse.ArgumentParser(prog="scope-guard", description="Refuse targets outside the engagement scope.")
    p.add_argument("--scope", help="scope file (default $SCOPE_FILE, else $ENGAGEMENT/scope/scope.txt)")
    p.add_argument("--log", help="decision log (default beside the scope file)")
    sub = p.add_subparsers(dest="cmd")
    c = sub.add_parser("check", help="vet a tool's argv; exit 0 only if every target is in scope")
    c.add_argument("--tool", required=True)
    c.add_argument("--stdin-targets", action="store_true", help="also read targets from stdin")
    c.add_argument("argv", nargs=argparse.REMAINDER)
    t = sub.add_parser("test", help="print IN/OUT for each target")
    t.add_argument("targets", nargs="+")
    sub.add_parser("show", help="print the parsed scope")
    sub.add_parser("targets", help="in-scope IP space minus exclusions, one CIDR per line")
    a = p.parse_args(argv)
    try:
        if a.cmd == "check":
            return cmd_check(a)
        if a.cmd == "test":
            return cmd_test(a)
        if a.cmd == "show":
            return cmd_show(a)
        if a.cmd == "targets":
            return cmd_targets(a)
        p.print_help(sys.stderr)
        return EXIT_ERROR
    except Exception as e:  # fail closed on anything unexpected
        say("internal error, refusing: %r" % (e,))
        return EXIT_ERROR


if __name__ == "__main__":
    sys.exit(main())

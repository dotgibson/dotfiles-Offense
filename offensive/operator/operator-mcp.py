#!/usr/bin/env python3
# dotfiles-Offense/offensive/operator/operator-mcp.py
# ──────────────────────────────────────────────────────────────────────────────
# OPERATOR MCP — the engagement toolkit, exposed to an MCP client (Claude Code).
#
# A stdio MCP server that hands an agent the three things the offensive role layer
# already owns, and NOTHING that bypasses their guards:
#
#   • the htpx corpus      — read-only; search + read ATT&CK-tagged red↔blue pairs
#   • the engagement notes — append-only to $ENGAGEMENT/notes.md, the same file `note`
#                            writes, fail-closed exactly like `_eng_writeroot`
#   • safe recon           — nmap/nxc/ffuf/nuclei/… run ONLY after the SAME scope guard
#                            (offensive/scopeguard/scope-guard.py) clears every target
#
# Why this design and not the obvious one:
#
#   FAIL CLOSED, like the guard it rides on. Every tool that could touch a target or
#   write to disk refuses unless it can prove it is safe: `recon` won't launch a binary
#   whose argv the scope guard would refuse, and won't launch one at all with no active
#   engagement (no scope file = nothing authorized). `note` refuses with no engagement
#   rather than writing somewhere arbitrary. The corpus tools are the only ones that
#   work with no engagement, because reading a cheatsheet hits no one.
#
#   NO NEW ATTACK SURFACE. `recon` does not take a shell string — it takes a tool name
#   off a fixed allowlist and an argv LIST, exec'd without a shell. The allowlist is
#   exactly the set the scope guard wraps; a tool it cannot vet is a tool this server
#   will not run. There is no "run arbitrary command" tool, on purpose: an agent that
#   wants one can be told to use the terminal, where the operator sees it.
#
#   STDLIB ONLY. Like scope-guard.py and mkreport.py, this runs on a fresh Kali box with
#   no pip install — so the MCP framing is hand-rolled newline-delimited JSON-RPC 2.0
#   (the MCP stdio transport), not the `mcp` package.
#
#   DNS IS NEVER RESOLVED. The scope guard matches hostnames by name and resolves
#   nothing; this server shells out to that same guard and adds no resolution of its own.
#
# This is a GUARDRAIL, not a sandbox — the same caveat the scope guard carries. An
# operator with a shell can always run the binary directly; this exists so an AGENT
# driving the engagement cannot fat-finger an out-of-scope octet or scribble client
# data into the wrong tree.
#
# Protocol: MCP over stdio, newline-delimited JSON-RPC 2.0. Implements `initialize`,
# `notifications/initialized`, `tools/list`, `tools/call`, `ping`. Python 3.8+.
#
# Register with Claude Code (from an active engagement, so $ENGAGEMENT is inherited):
#   claude mcp add operator -- python3 "$DOTFILES_OFFENSE/offensive/operator/operator-mcp.py"
# See offensive/operator/README.md for the scope-aware config and the security notes.
# ──────────────────────────────────────────────────────────────────────────────
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

SERVER_NAME = "operator"
SERVER_VERSION = "0.1.0"
PROTOCOL_VERSION = "2024-11-05"

# Repo root: offensive/operator/operator-mcp.py → parents[2]. $DOTFILES_OFFENSE wins
# when set (the launcher exports it), so a symlinked script still finds the real tree.
_env_root = os.environ.get("DOTFILES_OFFENSE")
REPO = Path(_env_root).resolve() if _env_root and Path(_env_root).is_dir() \
    else Path(__file__).resolve().parents[2]
CORPUS = REPO / "offensive" / "companion" / "entries"
SCOPE_GUARD = REPO / "offensive" / "scopeguard" / "scope-guard.py"

# Exactly the tools the scope guard wraps (offensive/scopeguard/scope-guard.zsh). A tool
# the guard cannot vet is a tool `recon` will not launch — fail closed, no exceptions.
RECON_TOOLS = (
    "nmap", "masscan", "nxc", "netexec",
    "ffuf", "feroxbuster", "gobuster", "nuclei",
    "httpx-toolkit", "katana",
)
RECON_TIMEOUT_DEFAULT = 300
RECON_TIMEOUT_MAX = 1800
RECON_OUTPUT_CAP = 60_000  # chars of combined stdout+stderr returned to the client


class ToolError(Exception):
    """A tool call that failed for a reason the operator should see (not a crash)."""


# ── engagement + scope plumbing ────────────────────────────────────────────────
def engagement_root():
    """$ENGAGEMENT if it is set and a directory, else None. Mirrors _eng_writeroot's
    first branch; this server never falls through to $PWD (an MCP server has no
    meaningful cwd for the operator), so no engagement simply means fail closed."""
    e = os.environ.get("ENGAGEMENT", "").strip()
    if e and Path(e).is_dir():
        return Path(e)
    return None


def run_scope_guard(args, stdin=None):
    """Invoke scope-guard.py with the current env (it resolves $SCOPE_FILE / $ENGAGEMENT
    itself). Returns (exit_code, stdout, stderr). Raises ToolError if it is missing."""
    if not SCOPE_GUARD.is_file():
        raise ToolError("scope guard not found at %s — is the checkout intact?" % SCOPE_GUARD)
    proc = subprocess.run(
        [sys.executable, str(SCOPE_GUARD), *args],
        input=stdin, capture_output=True, text=True,
    )
    return proc.returncode, proc.stdout, proc.stderr


# ── corpus (htpx) ───────────────────────────────────────────────────────────────
_FM_LIST = re.compile(r"\[(.*?)\]")


def _parse_front_matter(text):
    """Minimal front-matter reader (stdlib only, like mkreport.py): the fields this
    server surfaces — id, title, section, phase, platform, detection, event_ids, pair,
    and attack.tactic / attack.techniques. Good enough for the corpus's flat shape; not
    a general YAML parser."""
    if not text.startswith("---"):
        return {}, text
    end = text.find("\n---", 3)
    if end == -1:
        return {}, text
    block = text[3:end]
    body = text[end + 4:].lstrip("\n")
    fm = {"attack": {}}
    in_attack = False
    for raw in block.splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indented = raw[0] in (" ", "\t")
        line = raw.strip()
        if ":" not in line:
            continue
        key, _, val = line.partition(":")
        key, val = key.strip(), val.strip()
        if key == "attack" and not val:
            in_attack = True
            continue
        if in_attack and indented:
            if key in ("tactic", "techniques"):
                fm["attack"][key] = _scalar(val)
            continue
        in_attack = False
        fm[key] = _scalar(val)
    return fm, body


def _scalar(val):
    """A front-matter value → str or list[str]. `[a, b]` → ['a','b']."""
    m = _FM_LIST.fullmatch(val)
    if m:
        inner = m.group(1).strip()
        return [p.strip() for p in inner.split(",") if p.strip()] if inner else []
    return val


def _load_entry(side, entry_id):
    """Read one corpus entry by id. Returns (front_matter, body) or None."""
    if not re.fullmatch(r"[A-Za-z0-9._-]+", entry_id or ""):
        return None  # ids are filename stems; never let one escape the corpus dir
    path = CORPUS / side / (entry_id + ".md")
    try:
        if not path.is_file():
            return None
        return _parse_front_matter(path.read_text(encoding="utf-8"))
    except OSError:
        return None


def _iter_entries(side):
    d = CORPUS / side
    if not d.is_dir():
        return
    for p in sorted(d.glob("*.md")):
        try:
            fm, body = _parse_front_matter(p.read_text(encoding="utf-8"))
        except OSError:
            continue
        fm.setdefault("id", p.stem)
        yield fm, body


def _techniques(fm):
    t = fm.get("attack", {}).get("techniques")
    return t if isinstance(t, list) else ([t] if t else [])


def _as_list(v):
    return v if isinstance(v, list) else ([v] if v else [])


# ── tool implementations ─────────────────────────────────────────────────────────
def tool_htpx_search(args):
    query = (args.get("query") or "").strip().lower()
    tactic = (args.get("tactic") or "").strip().upper()
    technique = (args.get("technique") or "").strip().upper()
    platform = (args.get("platform") or "").strip().lower()
    limit = max(1, min(int(args.get("limit", 40) or 40), 200))

    hits = []
    for fm, body in _iter_entries("red"):
        title = str(fm.get("title", ""))
        section = str(fm.get("section", ""))
        techs = [str(t).upper() for t in _techniques(fm)]
        plats = [str(p).lower() for p in _as_list(fm.get("platform"))]
        if tactic and str(fm.get("attack", {}).get("tactic", "")).upper() != tactic:
            continue
        if technique and not any(technique in t for t in techs):
            continue
        if platform and platform not in plats:
            continue
        if query:
            hay = " ".join([fm.get("id", ""), title, section, body]).lower()
            if query not in hay:
                continue
        hits.append({
            "id": fm.get("id", ""),
            "title": title,
            "section": section,
            "tactic": fm.get("attack", {}).get("tactic", ""),
            "techniques": techs,
            "platform": plats,
            "pair": fm.get("pair", ""),
        })
        if len(hits) >= limit:
            break

    if not hits:
        return "No red entries match. Loosen the query, or drop the tactic/technique/platform filter."
    lines = ["%d match%s:" % (len(hits), "" if len(hits) == 1 else "es"), ""]
    for h in hits:
        tech = (" [" + ", ".join(h["techniques"]) + "]") if h["techniques"] else ""
        lines.append("- %s — %s%s" % (h["id"], h["title"], tech))
    lines += ["", "Read one with htpx_get(id=…) to see the attack, its commands, and the paired detection."]
    return "\n".join(lines)


def tool_htpx_get(args):
    entry_id = (args.get("id") or "").strip()
    if not entry_id:
        raise ToolError("id is required (a red-entry id from htpx_search, e.g. kerberoast-getuserspns)")
    red = _load_entry("red", entry_id)
    if red is None:
        raise ToolError("no red corpus entry %r (ids are the filename stems htpx_search returns)" % entry_id)
    fm, body = red
    techs = _techniques(fm)
    out = [
        "# %s" % fm.get("title", entry_id),
        "id: %s" % fm.get("id", entry_id),
        "section: %s" % fm.get("section", "—"),
        "ATT&CK: %s %s" % (fm.get("attack", {}).get("tactic", "—"),
                           "[" + ", ".join(techs) + "]" if techs else ""),
        "platform: %s" % ", ".join(_as_list(fm.get("platform"))) or "—",
        "",
        body.rstrip(),
    ]
    pair_id = str(fm.get("pair", "")).strip()
    if pair_id:
        blue = _load_entry("blue", pair_id)
        out += ["", "─" * 60, ""]
        if blue is None:
            out.append("Paired detection: %s (not found in the blue corpus)" % pair_id)
        else:
            bfm, bbody = blue
            eids = _as_list(bfm.get("event_ids"))
            out += [
                "## Paired detection — %s" % bfm.get("title", pair_id),
                "id: %s" % pair_id,
                "detection: %s" % bfm.get("detection", "—"),
                "event_ids: %s" % (", ".join(str(e) for e in eids) if eids else "—"),
                "",
                bbody.rstrip(),
            ]
    else:
        out += ["", "(no paired detection recorded for this entry)"]
    return "\n".join(out)


def tool_scope_show(args):
    rc, out, err = run_scope_guard(["show"])
    if rc != 0:
        raise ToolError((err or out or "scope guard refused").strip()
                        + "\n\nNo scope is loaded. Start an engagement (mkengagement/eng) "
                        "or set $ENGAGEMENT / $SCOPE_FILE before launching this server.")
    return out.rstrip()


def tool_scope_test(args):
    targets = args.get("targets")
    if isinstance(targets, str):
        targets = targets.split()
    if not targets or not isinstance(targets, list):
        raise ToolError("targets is required: a list of IPs, CIDRs, ranges, hostnames or URLs")
    targets = [str(t) for t in targets]
    rc, out, err = run_scope_guard(["test", *targets])
    # test exits 1 when any target is OUT — that is a verdict, not a failure, so return
    # the classification either way. A scope-file error (exit 2) has no useful stdout.
    if rc == 2 or (not out.strip() and err.strip()):
        raise ToolError((err or "scope guard could not read the scope").strip())
    verdict = "every target is IN scope" if rc == 0 else "one or more targets are OUT of scope — recon would refuse them"
    return out.rstrip() + "\n\n" + verdict


def tool_engagement_status(args):
    root = engagement_root()
    if root is None:
        return ("No active engagement ($ENGAGEMENT is unset or not a directory).\n"
                "Corpus tools still work; note and recon are disabled until an engagement is active.\n"
                "Start one with mkengagement/eng (or mklab for practice), then relaunch this server "
                "from that shell so it inherits $ENGAGEMENT.")
    out = ["Active engagement: %s" % root]
    rc, show, _ = run_scope_guard(["show"])
    out += ["", show.rstrip() if rc == 0 else "scope: none loaded (scope guard would refuse every target)"]
    notes = root / "notes.md"
    if notes.is_file():
        try:
            tail = notes.read_text(encoding="utf-8", errors="replace").splitlines()[-10:]
        except OSError:
            tail = []
        if tail:
            out += ["", "Recent notes (last %d):" % len(tail), *["  " + ln for ln in tail]]
    else:
        out += ["", "No notes yet (note adds them)."]
    return "\n".join(out)


def tool_note(args):
    text = (args.get("text") or "").strip()
    if not text:
        raise ToolError("text is required: the note to append")
    root = engagement_root()
    if root is None:
        raise ToolError("no active engagement — refusing to write a note with nowhere safe to put it. "
                        "Start one (mkengagement/eng) and relaunch this server from that shell.")
    import datetime
    stamp = datetime.datetime.now().strftime("%F %T")
    f = root / "notes.md"
    try:
        with f.open("a", encoding="utf-8") as fh:
            fh.write("%s  %s\n" % (stamp, text))
    except OSError as e:
        raise ToolError("could not write note to %s (%s)" % (f, e.strerror or e))
    return ":: noted → %s" % f


def tool_recon(args):
    tool = (args.get("tool") or "").strip()
    argv = args.get("args", [])
    if tool not in RECON_TOOLS:
        raise ToolError("tool must be one of: %s (the set the scope guard vets). "
                        "For anything else, use the terminal where the operator can see it."
                        % ", ".join(RECON_TOOLS))
    if isinstance(argv, str):
        raise ToolError("args must be a list of arguments, not a single string (no shell is involved)")
    if not isinstance(argv, list) or not all(isinstance(a, str) for a in argv):
        raise ToolError("args must be a list of strings")
    try:
        timeout = int(args.get("timeout_s", RECON_TIMEOUT_DEFAULT) or RECON_TIMEOUT_DEFAULT)
    except (TypeError, ValueError):
        timeout = RECON_TIMEOUT_DEFAULT
    timeout = max(1, min(timeout, RECON_TIMEOUT_MAX))

    if engagement_root() is None:
        raise ToolError("no active engagement — recon is disabled. With no scope file nothing is "
                        "authorized, so this fails closed. Start an engagement and relaunch from it.")

    # The gate: the SAME scope guard the shell wrappers use. Exit 0 means every target in
    # argv is in scope; anything else refuses and the binary never starts.
    rc, gout, gerr = run_scope_guard(["check", "--tool", tool, "--", *argv])
    if rc != 0:
        msg = (gerr or gout or "").strip()
        return "REFUSED by scope guard — the tool was NOT run.\n\n" + (msg or
               "A target in this command is not provably in scope (scope-guard.py check exited %d)." % rc)

    binary = shutil.which(tool)
    if binary is None:
        return ("Scope guard cleared this command, but %r is not installed on this box, so "
                "there is nothing to run. Install it (bootstrap.sh --install, or apt on Kali) "
                "and try again." % tool)

    try:
        proc = subprocess.run([binary, *argv], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return "TIMEOUT after %ds — %s was running and has been killed. Narrow the scan or raise timeout_s." % (timeout, tool)
    except OSError as e:
        raise ToolError("could not run %s (%s)" % (tool, e.strerror or e))

    combined = (proc.stdout or "") + (("\n[stderr]\n" + proc.stderr) if proc.stderr.strip() else "")
    if len(combined) > RECON_OUTPUT_CAP:
        combined = combined[:RECON_OUTPUT_CAP] + "\n…[output truncated at %d chars]" % RECON_OUTPUT_CAP
    header = "scope guard: cleared · %s exited %d\n\n" % (tool, proc.returncode)
    return header + (combined.rstrip() or "(no output)")


# ── tool registry (schemas handed to the client) ─────────────────────────────────
TOOLS = [
    {
        "name": "htpx_search",
        "description": "Search the htpx red corpus (ATT&CK-tagged attack techniques). "
                       "Filter by free-text query, tactic (e.g. TA0006), technique (e.g. T1558), "
                       "or platform (windows/linux/network/cloud/…). Read-only; needs no engagement.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "free-text match over id, title, section and body"},
                "tactic": {"type": "string", "description": "ATT&CK tactic id, e.g. TA0006"},
                "technique": {"type": "string", "description": "ATT&CK technique id or prefix, e.g. T1558 or T1558.003"},
                "platform": {"type": "string", "description": "windows, linux, network, cloud, …"},
                "limit": {"type": "integer", "description": "max results (default 40, max 200)"},
            },
        },
    },
    {
        "name": "htpx_get",
        "description": "Read one htpx red entry by id (from htpx_search): the attack, its commands, "
                       "and its paired blue-team detection. Read-only; needs no engagement.",
        "inputSchema": {
            "type": "object",
            "properties": {"id": {"type": "string", "description": "red entry id, e.g. kerberoast-getuserspns"}},
            "required": ["id"],
        },
    },
    {
        "name": "scope_show",
        "description": "Show the active engagement's parsed scope (IN SCOPE / OUT SCOPE), as the "
                       "scope guard reads it. Refuses when no scope is loaded.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "scope_test",
        "description": "Classify targets against the engagement scope (IN/OUT) without running anything. "
                       "Hostnames are matched by name, never resolved. Use before recon to check a target.",
        "inputSchema": {
            "type": "object",
            "properties": {"targets": {"type": "array", "items": {"type": "string"},
                                       "description": "IPs, CIDRs, ranges, hostnames or URLs"}},
            "required": ["targets"],
        },
    },
    {
        "name": "engagement_status",
        "description": "Summarize the active engagement: its path, the loaded scope, and the most "
                       "recent notes. Says plainly when no engagement is active.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "note",
        "description": "Append a timestamped note to the active engagement's notes.md (the same file the "
                       "`note` shell helper writes). Fails closed when no engagement is active.",
        "inputSchema": {
            "type": "object",
            "properties": {"text": {"type": "string", "description": "the note to record"}},
            "required": ["text"],
        },
    },
    {
        "name": "recon",
        "description": "Run a recon tool (nmap, masscan, nxc/netexec, ffuf, feroxbuster, gobuster, nuclei, "
                       "httpx-toolkit, katana) ONLY after the scope guard clears every target in its argv. "
                       "Fails closed with no active engagement. Takes a tool name and an argv LIST — no shell, "
                       "no arbitrary commands. Refusals say so and run nothing.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "tool": {"type": "string", "enum": list(RECON_TOOLS)},
                "args": {"type": "array", "items": {"type": "string"},
                         "description": "arguments for the tool, including the target(s)"},
                "timeout_s": {"type": "integer", "description": "kill the run after this many seconds (default 300, max 1800)"},
            },
            "required": ["tool", "args"],
        },
    },
]

DISPATCH = {
    "htpx_search": tool_htpx_search,
    "htpx_get": tool_htpx_get,
    "scope_show": tool_scope_show,
    "scope_test": tool_scope_test,
    "engagement_status": tool_engagement_status,
    "note": tool_note,
    "recon": tool_recon,
}


# ── JSON-RPC / MCP stdio loop ─────────────────────────────────────────────────────
def _result(req_id, result):
    return {"jsonrpc": "2.0", "id": req_id, "result": result}


def _error(req_id, code, message):
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


def handle(msg):
    """One request → one response dict, or None for a notification (no reply)."""
    method = msg.get("method")
    req_id = msg.get("id")
    is_notification = "id" not in msg

    if method == "initialize":
        return _result(req_id, {
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
        })
    if method in ("notifications/initialized", "initialized"):
        return None
    if method == "ping":
        return _result(req_id, {})
    if method == "tools/list":
        return _result(req_id, {"tools": TOOLS})
    if method == "tools/call":
        params = msg.get("params") or {}
        name = params.get("name")
        arguments = params.get("arguments") or {}
        fn = DISPATCH.get(name)
        if fn is None:
            return _error(req_id, -32602, "unknown tool: %r" % name)
        try:
            text = fn(arguments)
            return _result(req_id, {"content": [{"type": "text", "text": text}]})
        except ToolError as e:
            # A tool-level refusal/failure: report it as tool content with isError, so the
            # agent sees WHY (fail-closed reason) rather than a transport error.
            return _result(req_id, {"content": [{"type": "text", "text": str(e)}], "isError": True})
        except Exception as e:  # noqa: BLE001 — never let one bad call kill the server
            return _result(req_id, {"content": [{"type": "text", "text": "internal error: %s" % e}], "isError": True})

    if is_notification:
        return None
    return _error(req_id, -32601, "method not found: %s" % method)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if argv and argv[0] in ("--self-test", "selftest"):
        return _self_test()
    stdin = sys.stdin
    stdout = sys.stdout
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            stdout.write(json.dumps(_error(None, -32700, "parse error")) + "\n")
            stdout.flush()
            continue
        resp = handle(msg)
        if resp is not None:
            stdout.write(json.dumps(resp) + "\n")
            stdout.flush()
    return 0


def _self_test():
    """A tiny in-process smoke test for the gate and for `python3 operator-mcp.py --self-test`.
    Proves the handshake, the tool list, and that the fail-closed tools refuse with no
    engagement. Returns 0 on success, 1 on failure; prints a line per check."""
    ok = True

    def check(label, cond):
        nonlocal ok
        print(("  ok  " if cond else "  FAIL") + " " + label)
        ok = ok and cond

    init = handle({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
    check("initialize returns serverInfo", init["result"]["serverInfo"]["name"] == SERVER_NAME)
    check("notifications/initialized is silent", handle({"jsonrpc": "2.0", "method": "notifications/initialized"}) is None)
    tl = handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
    names = {t["name"] for t in tl["result"]["tools"]}
    check("tools/list has all 7 tools", names == set(DISPATCH))

    def call(name, arguments):
        return handle({"jsonrpc": "2.0", "id": 9, "method": "tools/call",
                       "params": {"name": name, "arguments": arguments}})

    # With no engagement, the write/recon tools must fail closed; corpus tools must not.
    os.environ.pop("ENGAGEMENT", None)
    os.environ.pop("SCOPE_FILE", None)
    note = call("note", {"text": "x"})
    check("note fails closed with no engagement", note["result"].get("isError") is True)
    recon = call("recon", {"tool": "nmap", "args": ["10.0.0.1"]})
    check("recon fails closed with no engagement", recon["result"].get("isError") is True)
    badtool = call("recon", {"tool": "rm", "args": ["-rf", "/"]})
    check("recon rejects a tool off the allowlist", badtool["result"].get("isError") is True)
    unknown = call("nope", {})
    check("unknown tool → JSON-RPC error", "error" in unknown)

    if CORPUS.is_dir():
        search = call("htpx_search", {"limit": 5})
        check("htpx_search works with no engagement", search["result"].get("isError") is not True)
    else:
        print("  ..  corpus not present, skipping htpx_search")

    print("self-test:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

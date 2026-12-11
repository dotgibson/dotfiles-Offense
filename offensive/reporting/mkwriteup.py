#!/usr/bin/env python3
"""mkwriteup — turn a finished lab box's write-up into a dotfiles-web page.

The practice-box twin of mkreport. `mklab` seeds `$LABS_DIR/<box>/writeup.md` from
offensive/templates/writeup.md; you fill it in as you work the box. When the box is
retired (or is your own lab), this reads that file and writes one Markdown page for the
`writeups` content collection on the site:

    $LABS_DIR/<box>/writeup.md   →   $DOTFILES_WEB/src/content/writeups/<slug>.md

The page's frontmatter carries what the site needs to STRUCTURE it, not just render it:
the htpx ids you exercised (`- **htpx:** asreproast-getnpusers, dcsync-secretsdump`) and
the ATT&CK techniques they resolve to. The site joins those ids against its own copy of
the corpus (red↔blue pair, tactic) and the purple-loop proof state, so every write-up
shows the detections that would have caught you.

Publishing is outward-facing and the site repo is public, so validation is strict and runs
before anything is written. Each of these is an ERROR (exit 1, nothing written):

  * Status is not `retired` or `own-lab` — live-box spoilers break platform ToS
  * the template is not filled in: `{{…}}`, a `<…>` prompt, or an empty required section
  * no htpx id and no ATT&CK technique — the page has nothing to structure itself on
  * an htpx id the corpus does not have, or a blue id where a red one belongs
  * a malformed technique id
  * anything that looks like a flag or a credential artefact: a 32-hex string (HTB/PG
    flags and NT hashes look the same), an LM:NT pair, a Kerberos hash, a private key,
    an AWS key id. Write `<redacted>` instead.

`--check` validates and writes nothing. Standard library only, like mkreport.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from mkreport import (  # sibling module, resolved through the bootstrap symlink
    DEFAULT_CORPUS,
    FENCE_RE,
    META_RE,
    REDACTION_CHECKS,
    TECH_RE,
    Corpus,
    Problems,
    find_placeholder,
    split_ids,
    yaml_str,
)

OFFENSIVE = HERE.parent
WRITEUP_TEMPLATE = OFFENSIVE / "templates" / "writeup.md"

STATUSES = ["retired", "own-lab"]
CERTS = ["OSCP", "CPTS", "CRTO", "OSEP", "PNPT", "eWPT", "CARTP", "OSWE", "OSED", "CRTP"]
REQUIRED_SECTIONS = ["TL;DR", "Foothold", "Lessons / technique index"]
COMMENT_RE = re.compile(r"<!--.*?-->", re.DOTALL)
MUSTACHE_RE = re.compile(r"\{\{[A-Z_]+\}\}")
# Extra publish-only checks on top of mkreport's redaction list. A write-up is public,
# so a bare 32-hex token is refused outright: user.txt/root.txt flags and NT hashes are
# indistinguishable, and either one on a public page is a mistake.
PUBLISH_CHECKS = REDACTION_CHECKS + [
    (re.compile(r"\b[0-9a-fA-F]{32}\b"), "32-hex token (flag or NT hash)"),
    (re.compile(r"\b(?:HTB|THM|OS)\{[^}\n]*\}"), "platform flag"),
    (re.compile(r"\$krb5asrep\$\d+\$[^\s:]+:[0-9a-f]{16,}"), "Kerberos AS-REP hash"),
]
PASSWORD_HINT_RE = re.compile(r"(?i)\b(?:password|passwd|pwd)\s*[:=]\s*\S{4,}")


def slugify(box: str) -> str:
    """The same slug mklab makes, so the page name matches the lab dir."""
    s = box.lower().replace(" ", "_")
    return re.sub(r"[^a-z0-9_-]", "", s).replace("_", "-")


@dataclass
class Writeup:
    path: Path
    box: str = ""
    platform: str = ""
    meta: dict[str, str] = field(default_factory=dict)
    sections: dict[str, str] = field(default_factory=dict)
    order: list[str] = field(default_factory=list)


def strip_comments(s: str) -> str:
    return COMMENT_RE.sub("", s).strip()


def parse_writeup(path: Path) -> Writeup | None:
    """`# <box> — <platform>`, a `- **Key:** value` block, then `## Section`s. HTML
    comments are the template's prompts: they are stripped from values and bodies."""
    text = COMMENT_RE.sub(lambda m: "\n" * m.group(0).count("\n"), path.read_text(encoding="utf-8"))
    lines = text.splitlines()
    first = next((ln for ln in lines if ln.strip()), "")
    if not first.startswith("# "):
        return None
    w = Writeup(path)
    head = first[2:].strip()
    box, sep, platform = head.partition(" — ")
    w.box, w.platform = box.strip(), (platform.strip() if sep else "")
    cur, buf, in_fence = None, [], False
    for ln in lines[lines.index(first) + 1:]:
        if FENCE_RE.match(ln):
            in_fence = not in_fence
        if not in_fence and ln.startswith("## "):
            if cur is not None:
                w.sections[cur] = "\n".join(buf).strip()
            cur, buf = ln[3:].strip(), []
            w.order.append(cur)
            continue
        if cur is None:
            m = META_RE.match(ln.strip())
            if m:
                w.meta[m.group(1).strip()] = m.group(2).strip()
        else:
            buf.append(ln)
    if cur is not None:
        w.sections[cur] = "\n".join(buf).strip()
    return w


@dataclass
class Resolved:
    status: str = ""
    date: str = ""
    difficulty: str = ""
    os: str = ""
    certs: list[str] = field(default_factory=list)
    htpx: list[str] = field(default_factory=list)
    techniques: list[str] = field(default_factory=list)
    tactics: list[str] = field(default_factory=list)
    summary: str = ""


def scan_secrets(md: str, where: Path, probs: Problems) -> None:
    for n, ln in enumerate(md.splitlines(), 1):
        for rx, what in PUBLISH_CHECKS:
            if rx.search(ln):
                probs.err(where, f"line {n} of the body: looks like a {what} — write <redacted>")
        if PASSWORD_HINT_RE.search(ln) and "<redacted>" not in ln:
            probs.warn(where, f"line {n} of the body: a password value — fine for a retired "
                              "box's default creds, but check it is not one you reuse")


def resolve(w: Writeup, corpus: Corpus, probs: Problems) -> Resolved:
    r = Resolved()
    where = w.path
    if MUSTACHE_RE.search(w.box + w.platform) or not w.box:
        probs.err(where, "title is still the template's {{BOX}} — run mklab, or set `# <box> — <platform>`")

    st = w.meta.get("Status", "").strip().lower()
    if st not in STATUSES:
        probs.err(where, f"Status must be one of {', '.join(STATUSES)} (got '{st or 'unset'}') — "
                         "never publish a live box")
    r.status = st

    date = w.meta.get("Date", "").strip()
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
        probs.err(where, f"Date must be YYYY-MM-DD (got '{date or 'unset'}')")
    r.date = date

    dos = w.meta.get("Difficulty / OS", "")
    d, _, o = dos.partition("/")
    r.difficulty, r.os = d.strip(), o.strip()
    if not dos.strip():
        probs.warn(where, "Difficulty / OS is blank")

    for c in re.split(r"[,\s]+", w.meta.get("Cert tags", "")):
        if not c:
            continue
        match = [k for k in CERTS if k.lower() == c.lower()]
        if match:
            r.certs.append(match[0])
        else:
            probs.warn(where, f"unknown cert tag '{c}' (known: {' '.join(CERTS)})")

    techs: list[str] = []
    for t in split_ids(w.meta.get("ATT&CK", "")):
        if TECH_RE.match(t):
            techs.append(t)
        else:
            probs.err(where, f"malformed ATT&CK technique id '{t}'")
    tactics: list[str] = []
    for eid in split_ids(w.meta.get("htpx", "")):
        e = corpus.get(eid) if corpus else None
        if not corpus:
            probs.err(where, f"htpx entry '{eid}' named but no corpus found (use --corpus)")
            continue
        if e is None:
            probs.err(where, f"htpx entry '{eid}' is not in the corpus ({corpus.root})")
            continue
        if e.side != "red":
            probs.err(where, f"htpx entry '{eid}' is a BLUE entry — name the red attack; "
                             "the site shows its paired detection")
            continue
        r.htpx.append(eid)
        techs += e.techniques
        if e.tactic:
            tactics.append(e.tactic)
    r.techniques = list(dict.fromkeys(techs))
    r.tactics = list(dict.fromkeys(tactics))
    if not r.htpx and not r.techniques:
        probs.err(where, "no htpx id and no ATT&CK technique — set `htpx:` (preferred) or `ATT&CK:`")
    elif not r.htpx:
        probs.warn(where, "no htpx ids — the page gets technique links but no red↔blue pairs")

    for s in REQUIRED_SECTIONS:
        if not strip_comments(w.sections.get(s, "")):
            probs.err(where, f"section '## {s}' is empty")
    for s in w.order:
        if s not in REQUIRED_SECTIONS and not strip_comments(w.sections[s]):
            probs.warn(where, f"section '## {s}' is empty; it will be left off the page")

    body = "\n\n".join(w.sections[s] for s in w.order)
    # `<redacted>` is the deliberate marker this tool asks for, in or out of backticks.
    ph = find_placeholder(body.replace("`<redacted>`", "<redacted>"))
    if ph or MUSTACHE_RE.search(body):
        probs.err(where, f"unfilled template prompt in the body: {ph or MUSTACHE_RE.search(body).group(0)}")
    scan_secrets(body, where, probs)

    tldr = strip_comments(w.sections.get("TL;DR", ""))
    first_para = tldr.split("\n\n")[0].replace("\n", " ").strip()
    r.summary = re.sub(r"[*_`]", "", first_para)[:280]
    return r


def render(w: Writeup, r: Resolved) -> str:
    """One page for dotfiles-web's `writeups` collection. Frontmatter values are JSON
    scalars/lists, which are valid YAML and need no PyYAML to emit."""
    def lst(xs: list[str]) -> str:
        return "[" + ", ".join(yaml_str(x) for x in xs) + "]"
    fm = [
        "---",
        f"title: {yaml_str(w.box)}",
        f"platform: {yaml_str(w.platform or 'lab')}",
        f"date: {r.date}",
        f"status: {r.status}",
        f"difficulty: {yaml_str(r.difficulty)}",
        f"os: {yaml_str(r.os)}",
        f"certs: {lst(r.certs)}",
        f"htpx: {lst(r.htpx)}",
        f"attack: {lst(r.techniques)}",
        f"summary: {yaml_str(r.summary)}",
        "---",
        "",
        (f"<!-- Generated by mkwriteup from {w.path.name}. Edit the lab's writeup.md and "
         "re-run `writeup`, not this file. -->"),
        "",
    ]
    out = list(fm)
    for s in w.order:
        body = strip_comments(w.sections[s])
        if not body:
            continue
        out += [f"## {s}", "", body, ""]
    return "\n".join(out).rstrip() + "\n"


def default_out() -> Path | None:
    web = os.environ.get("DOTFILES_WEB")
    return Path(web).expanduser() / "src" / "content" / "writeups" if web else None


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        prog="mkwriteup",
        description="Turn a lab box's writeup.md into a dotfiles-web page, structured by its htpx tags.")
    ap.add_argument("lab", nargs="?", default=os.environ.get("ENGAGEMENT"),
                    help="lab directory, or a writeup.md (default: $ENGAGEMENT)")
    ap.add_argument("-o", "--out",
                    help="output directory (default: $DOTFILES_WEB/src/content/writeups)")
    ap.add_argument("--stdout", action="store_true", help="print the page instead of writing it")
    ap.add_argument("--corpus", help=f"htpx entries/ dir (default: {DEFAULT_CORPUS})")
    ap.add_argument("--check", action="store_true", help="validate only; write nothing")
    ap.add_argument("--force", action="store_true", help="overwrite an existing page")
    a = ap.parse_args(argv)

    if not a.lab:
        ap.error("no lab: pass a directory or set $ENGAGEMENT (mklab / labs)")
    src = Path(a.lab).expanduser().resolve()
    if src.is_dir():
        src = src / "writeup.md"
    if not src.is_file():
        print(f"mkwriteup: no write-up at {src}", file=sys.stderr)
        return 2

    w = parse_writeup(src)
    if w is None:
        print(f"mkwriteup: {src} does not start with '# <box> — <platform>'", file=sys.stderr)
        return 2
    corpus = Corpus(Path(a.corpus).expanduser() if a.corpus else DEFAULT_CORPUS)
    probs = Problems()
    r = resolve(w, corpus, probs)

    for msg in probs.warnings:
        print(f"warning: {msg}", file=sys.stderr)
    for msg in probs.errors:
        print(f"error:   {msg}", file=sys.stderr)
    if probs.errors:
        print(f"mkwriteup: {len(probs.errors)} error(s); nothing written", file=sys.stderr)
        return 1
    if a.check:
        print(f"mkwriteup: {w.box} ok — {len(r.htpx)} htpx id(s), {len(r.techniques)} technique(s)")
        return 0

    page = render(w, r)
    if a.stdout:
        sys.stdout.write(page)
        return 0
    out_dir = Path(a.out).expanduser() if a.out else default_out()
    if out_dir is None:
        print("mkwriteup: no output: pass --out DIR, --stdout, or set $DOTFILES_WEB to a "
              "dotfiles-web checkout", file=sys.stderr)
        return 2
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / f"{slugify(w.box)}.md"
    if dest.exists() and not a.force and dest.read_text(encoding="utf-8") != page:
        print(f"mkwriteup: {dest} exists and differs; re-run with --force to replace it",
              file=sys.stderr)
        return 1
    dest.write_text(page, encoding="utf-8")
    print(f"✓ {dest}")
    print("  review it, then commit it in dotfiles-web — the build checks every htpx id "
          "against the site's corpus")
    return 0


if __name__ == "__main__":
    sys.exit(main())

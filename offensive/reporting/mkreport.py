#!/usr/bin/env python3
"""mkreport — turn an engagement's findings into a finished pentest report.

Reads the tree `mkengagement` creates and the two templates it already ships:

    $ENGAGEMENT/
      scope/scope.txt          the scope sheet mkengagement seeds (CLIENT, WINDOW, ...)
      report/*.md              copies of offensive/templates/finding.md, one per finding
      report/findings/*.md     (same, if you prefer a subdirectory)
      report/summary.md        optional executive summary, free Markdown
      screenshots/             referenced from a finding as ../screenshots/<file>

and writes to $ENGAGEMENT/report/build/ (or --out):

    <name>-report.md           the assembled report, pandoc Markdown
    <name>-report.html         self-contained HTML (pandoc; images embedded)
    <name>-report.pdf          PDF (weasyprint / wkhtmltopdf / typst / LaTeX, first found)
    <name>-attack-layer.json   ATT&CK Navigator layer of every technique the findings cite

Each finding can name the htpx corpus entry it exercised (`- **htpx:** kerberoast-getuserspns`).
The report then pulls the entry's ATT&CK tactic + techniques and, through its `pair:`, the
blue-team detection that would have caught it, so every finding ships with a remediation
AND a detection the client's SOC can deploy. `- **ATT&CK:** T1558.003` works without htpx.

Validation runs before anything is written. A finding still carrying template placeholders,
an unset severity, an htpx id the corpus does not have, or a malformed technique id is an
ERROR and the build stops (exit 1) unless --draft, which builds anyway and stamps DRAFT on
every page. --check validates and writes nothing.

Standard library only (no PyYAML) so it runs on a fresh Kali box; pandoc is needed for
HTML/PDF and is the only hard external dependency.
"""

from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
# offensive/reporting/ -> offensive/ ; resolve() follows the $CONFIG/offensive/reporting
# symlink bootstrap makes, so this always lands in the real checkout.
OFFENSIVE = HERE.parent
DEFAULT_CORPUS = OFFENSIVE / "companion" / "entries"
FINDING_TEMPLATE = OFFENSIVE / "templates" / "finding.md"
CSS_FILE = HERE / "report.css"

SEVERITIES = ["Critical", "High", "Medium", "Low", "Info"]
SEV_SCORE = {"Critical": 5, "High": 4, "Medium": 3, "Low": 2, "Info": 1}
# Navigator cell colours per severity. A report is printed on white, so these are the
# conventional red→blue severity ramp rather than the fleet's dark terminal palette.
SEV_COLOR = {"Critical": "#b3122e", "High": "#e0582b", "Medium": "#e0a12b",
             "Low": "#3a7bd5", "Info": "#7a8499"}
STATUSES = ["Open", "Remediated", "Accepted risk"]

REQUIRED_SECTIONS = ["Summary", "Impact", "Evidence", "Remediation"]
OPTIONAL_SECTIONS = ["Reproduction", "References"]

# ATT&CK Enterprise tactics — stable ids, so a static map beats a network lookup.
TACTICS = {
    "TA0043": "Reconnaissance", "TA0042": "Resource Development", "TA0001": "Initial Access",
    "TA0002": "Execution", "TA0003": "Persistence", "TA0004": "Privilege Escalation",
    "TA0005": "Defense Evasion", "TA0006": "Credential Access", "TA0007": "Discovery",
    "TA0008": "Lateral Movement", "TA0009": "Collection", "TA0011": "Command and Control",
    "TA0010": "Exfiltration", "TA0040": "Impact",
}

TECH_RE = re.compile(r"^T\d{4}(?:\.\d{3})?$")
PLACEHOLDER_RE = re.compile(r"`<[^>`]+>`")
# A bare `<hostname>` in prose is the same unfinished prompt with the backticks dropped.
# Not caught: HTML tags, autolinks (`:`), e-mail autolinks (`@`), and the `<redacted>`
# marker, which is a deliberate edit rather than a forgotten one.
BARE_PLACEHOLDER_RE = re.compile(r"<(/?[A-Za-z][^<>\n:@]*)>")
CODE_SPAN_RE = re.compile(r"`[^`\n]*`")
HTML_TAGS = {"br", "b", "i", "u", "em", "strong", "sub", "sup", "kbd", "code", "pre", "p",
             "span", "div", "details", "summary", "mark", "small", "hr", "img", "a",
             "ul", "ol", "li", "table", "tr", "td", "th", "thead", "tbody", "blockquote"}
FENCE_RE = re.compile(r"^\s*(```|~~~)")
HEADING_RE = re.compile(r"^(#{1,6})(\s)")
# Things that should have been redacted before a report leaves the building.
REDACTION_CHECKS = [
    (re.compile(r"\b[0-9a-fA-F]{32}:[0-9a-fA-F]{32}\b"), "LM:NT hash pair"),
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "private key block"),
    (re.compile(r"\bAKIA[0-9A-Z]{16}\b"), "AWS access key id"),
    (re.compile(r"\$krb5tgs\$\d+\$\*[^*]+\*\$[0-9a-f]{16,}"), "Kerberos TGS hash"),
]


def technique_url(tid: str) -> str:
    return "https://attack.mitre.org/techniques/" + tid.replace(".", "/") + "/"


def tactic_url(taid: str) -> str:
    return f"https://attack.mitre.org/tactics/{taid}/"


# ── htpx corpus ──────────────────────────────────────────────────────────────

@dataclass
class Entry:
    id: str
    side: str  # red | blue
    title: str
    meta: dict
    body: str
    path: Path

    @property
    def techniques(self) -> list[str]:
        return list(self.meta.get("attack", {}).get("techniques", []))

    @property
    def tactic(self) -> str:
        return str(self.meta.get("attack", {}).get("tactic", ""))

    @property
    def pair(self) -> str:
        return str(self.meta.get("pair", ""))


def _scalar(v: str):
    v = v.strip()
    if v.startswith("[") and v.endswith("]"):
        return [x.strip().strip("'\"") for x in v[1:-1].split(",") if x.strip()]
    return v.strip("'\"")


def parse_frontmatter(text: str) -> tuple[dict, str]:
    """The corpus frontmatter is flat `key: value` with one level of nesting
    (`attack:` → tactic/techniques) and inline `[a, b]` lists. That is all htpx's own
    schema allows, so a 20-line reader is enough and keeps PyYAML off the dependency list."""
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return {}, text
    meta: dict = {}
    parent = None
    end = None
    for i, line in enumerate(lines[1:], start=1):
        if line.strip() == "---":
            end = i
            break
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        indented = line[:1] in (" ", "\t")
        key, _, val = line.strip().partition(":")
        if indented and parent is not None:
            meta[parent][key.strip()] = _scalar(val)
        elif val.strip() == "":
            parent = key.strip()
            meta[parent] = {}
        else:
            parent = None
            meta[key.strip()] = _scalar(val)
    if end is None:
        return {}, text
    return meta, "\n".join(lines[end + 1:]).strip("\n")


class Corpus:
    def __init__(self, root: Path):
        self.root = root
        self.entries: dict[str, Entry] = {}
        for side in ("red", "blue"):
            d = root / side
            if not d.is_dir():
                continue
            for p in sorted(d.glob("*.md")):
                meta, body = parse_frontmatter(p.read_text(encoding="utf-8"))
                eid = str(meta.get("id") or p.stem)
                self.entries[eid] = Entry(eid, side, str(meta.get("title", eid)), meta, body, p)

    def __bool__(self) -> bool:
        return bool(self.entries)

    def get(self, eid: str) -> Entry | None:
        return self.entries.get(eid)


# ── scope sheet ──────────────────────────────────────────────────────────────

SCOPE_KEY_RE = re.compile(r"^([A-Z][A-Z ]*[A-Z])\s*:\s?(.*)$")


def parse_scope(path: Path) -> dict[str, str]:
    """scope.txt is `KEY : value   # hint` with multi-line values for IN/OUT SCOPE.
    Hints after `#` are mkengagement's prompts, never client data, so they are dropped."""
    out: dict[str, list[str]] = {}
    cur = None
    if not path.is_file():
        return {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = re.sub(r"\s+#.*$", "", raw).rstrip()
        if line.lstrip().startswith("#"):
            continue
        m = SCOPE_KEY_RE.match(line)
        if m:
            cur = m.group(1).strip()
            out[cur] = [m.group(2).strip()] if m.group(2).strip() else []
        elif cur and line.strip():
            out[cur].append(line.strip())
    return {k: "\n".join(v).strip() for k, v in out.items()}


# ── findings ─────────────────────────────────────────────────────────────────

@dataclass
class Finding:
    path: Path
    title: str = ""
    meta: dict[str, str] = field(default_factory=dict)
    sections: dict[str, str] = field(default_factory=dict)
    severity: str = ""
    status: str = ""
    techniques: list[str] = field(default_factory=list)
    tactics: list[str] = field(default_factory=list)
    htpx: list[Entry] = field(default_factory=list)
    detections: list[Entry] = field(default_factory=list)
    ref: str = ""  # F-01 …


META_RE = re.compile(r"^-\s+\*\*(.+?):\*\*\s*(.*)$")


def parse_finding(path: Path) -> Finding | None:
    text = path.read_text(encoding="utf-8")
    f = Finding(path)
    lines = text.splitlines()
    first = next((ln for ln in lines if ln.strip()), "")
    if not first.startswith("# Finding:"):
        return None
    f.title = first[len("# Finding:"):].strip().strip("`").strip()
    cur = None
    buf: list[str] = []
    in_fence = False
    for ln in lines[lines.index(first) + 1:]:
        if FENCE_RE.match(ln):
            in_fence = not in_fence
        if not in_fence and ln.startswith("## "):
            if cur is not None:
                f.sections[cur] = "\n".join(buf).strip()
            cur, buf = ln[3:].strip(), []
            continue
        if cur is None:
            m = META_RE.match(ln.strip())
            if m:
                f.meta[m.group(1).strip()] = m.group(2).strip()
        else:
            buf.append(ln)
    if cur is not None:
        f.sections[cur] = "\n".join(buf).strip()
    return f


def template_sections() -> dict[str, str]:
    """The template IS the spec for 'unfilled': a section whose body still equals the
    template's is a section nobody wrote."""
    if not FINDING_TEMPLATE.is_file():
        return {}
    t = parse_finding(FINDING_TEMPLATE)
    return t.sections if t else {}


def find_placeholder(md: str) -> str | None:
    """The first unfilled `<…>` prompt in `md`, ignoring fenced code (where `<target>`
    is often a literal the reader is meant to substitute) and ordinary code spans."""
    in_fence = False
    for ln in md.splitlines():
        if FENCE_RE.match(ln):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = PLACEHOLDER_RE.search(ln)
        if m:
            return m.group(0)
        for m in BARE_PLACEHOLDER_RE.finditer(CODE_SPAN_RE.sub("", ln)):
            word = m.group(1).strip().lstrip("/").split()[0].lower()
            if word not in HTML_TAGS and word != "redacted":
                return m.group(0)
    return None


def _norm(s: str) -> str:
    return re.sub(r"\s+", " ", s).strip()


def split_ids(v: str) -> list[str]:
    if "`<" in v or v.strip().startswith("<"):
        return []  # still the template's `<…>` prompt — nothing set
    return [x for x in re.split(r"[,\s]+", v.replace("`", "")) if x]


@dataclass
class Problems:
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)

    def err(self, where: Path, msg: str):
        self.errors.append(f"{where}: {msg}")

    def warn(self, where: Path, msg: str):
        self.warnings.append(f"{where}: {msg}")


def resolve_finding(f: Finding, corpus: Corpus, tmpl: dict[str, str], probs: Problems):
    where = f.path
    if not f.title or f.title.startswith("<"):
        probs.err(where, "title is still the template placeholder")

    sev = f.meta.get("Severity", "")
    match = [s for s in SEVERITIES if sev.strip().lower().startswith(s.lower())]
    if "/" in sev or len(match) != 1:
        probs.err(where, f"severity not set (got {sev!r}; want one of {', '.join(SEVERITIES)})")
        f.severity = "Info"
    else:
        f.severity = match[0]

    st = f.meta.get("Status", "")
    smatch = [s for s in STATUSES if st.strip().lower() == s.lower()]
    if "/" in st or not smatch:
        probs.warn(where, f"status not set (got {st!r}); reporting as Open")
        f.status = "Open"
    else:
        f.status = smatch[0]

    if not f.meta.get("Affected asset(s)", "").strip():
        probs.err(where, "no affected asset(s)")

    for name in REQUIRED_SECTIONS:
        body = f.sections.get(name, "")
        if not body.strip():
            probs.err(where, f"section '{name}' is empty")
        elif name in tmpl and _norm(body) == _norm(tmpl[name]):
            probs.err(where, f"section '{name}' is still the template text")
    for name in OPTIONAL_SECTIONS:
        body = f.sections.get(name, "")
        if body and name in tmpl and _norm(body) == _norm(tmpl[name]):
            f.sections[name] = ""  # untouched optional section: drop, don't print "1. 2."
    # Every section that will be RENDERED — required, optional or one the tester added.
    for name, body in f.sections.items():
        if body.strip() and not (name in tmpl and _norm(body) == _norm(tmpl[name])):
            ph = find_placeholder(body)
            if ph:
                probs.err(where, f"section '{name}' still has a placeholder: {ph}")

    for pat, label in REDACTION_CHECKS:
        for name, body in f.sections.items():
            if pat.search(body):
                probs.warn(where, f"'{name}' looks like it contains an unredacted {label}")

    # htpx entries → techniques, tactic, paired detection
    for eid in split_ids(f.meta.get("htpx", "")):
        e = corpus.get(eid)
        if e is None:
            if corpus:
                probs.err(where, f"htpx entry '{eid}' is not in the corpus ({corpus.root})")
            else:
                probs.err(where, f"htpx entry '{eid}' named but no corpus found (use --corpus)")
            continue
        if e.side == "blue":
            f.detections.append(e)
        else:
            f.htpx.append(e)
            det = corpus.get(e.pair) if e.pair else None
            if det is not None:
                f.detections.append(det)
            else:
                probs.warn(where, f"htpx entry '{eid}' has no paired detection")
        for t in e.techniques:
            if t not in f.techniques:
                f.techniques.append(t)
        if e.tactic and e.tactic not in f.tactics:
            f.tactics.append(e.tactic)

    explicit = split_ids(f.meta.get("ATT&CK", ""))
    for t in explicit:
        if not TECH_RE.match(t):
            probs.err(where, f"ATT&CK id '{t}' is not a technique id (T1234 or T1234.001)")
            continue
        if t not in f.techniques:
            f.techniques.append(t)
    if not f.techniques:
        probs.warn(where, "no ATT&CK technique (set `ATT&CK:` or `htpx:`)")


def collect_findings(eng: Path) -> list[Path]:
    rep = eng / "report"
    paths = sorted(rep.glob("*.md")) + sorted((rep / "findings").glob("*.md"))
    return [p for p in paths if p.name != "summary.md"]


# ── rendering ────────────────────────────────────────────────────────────────

def demote(md: str, by: int) -> str:
    """Push a finding's own headings below the report's, skipping fenced code so a
    `# comment` in a shell block is not turned into a heading."""
    out, in_fence = [], False
    for ln in md.splitlines():
        if FENCE_RE.match(ln):
            in_fence = not in_fence
        elif not in_fence:
            m = HEADING_RE.match(ln)
            if m:
                ln = "#" * min(6, len(m.group(1)) + by) + ln[len(m.group(1)):]
        out.append(ln)
    return "\n".join(out)


LINK_RE = re.compile(r"(!?\[[^\]\n]*\]\()([^)\s]+)((?:\s+\"[^\"]*\")?\))")


def rebase_links(md: str, src_dir: Path, out_dir: Path, missing: list[str]) -> str:
    """A finding links `../screenshots/x.png` relative to ITSELF; the assembled report
    lives in report/build/. Re-point every local link and image at the same file from
    the output directory, so the Markdown deliverable, pandoc and the PDF all find it."""
    def fix(m: re.Match) -> str:
        target = m.group(2)
        if re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*:", target) or target.startswith(("#", "/", "<")):
            return m.group(0)
        path, frag = (target.split("#", 1) + [""])[:2]
        real = (src_dir / path).resolve()
        if not real.exists():
            missing.append(str(real))
        new = os.path.relpath(real, out_dir) + (f"#{frag}" if frag else "")
        return m.group(1) + new + m.group(3)
    out, in_fence = [], False
    for ln in md.splitlines():
        if FENCE_RE.match(ln):
            in_fence = not in_fence
        elif not in_fence:
            ln = LINK_RE.sub(fix, ln)
        out.append(ln)
    return "\n".join(out)


def md_cell(s: str) -> str:
    return s.replace("|", "\\|").replace("\n", " ").strip()


def tech_links(ts: list[str]) -> str:
    return ", ".join(f"[{t}]({technique_url(t)})" for t in ts) or "—"


def sev_badge(sev: str) -> str:
    return f"[{sev}]{{.sev .sev-{sev.lower()}}}"


def yaml_str(s: str) -> str:
    return json.dumps(s, ensure_ascii=False)  # JSON strings are valid YAML scalars


def render_markdown(eng: Path, scope: dict, findings: list[Finding], summary: str,
                    author: str, draft: bool, date: str, out_dir: Path,
                    had_errors: bool = False, missing: list[str] | None = None) -> str:
    missing = [] if missing is None else missing
    name = scope.get("ENGAGEMENT") or eng.name
    client = scope.get("CLIENT") or name
    out: list[str] = []
    out += ["---",
            f"title: {yaml_str('Penetration Test Report')}",
            f"subtitle: {yaml_str(client)}",
            f"date: {yaml_str(date)}"]
    if author:
        out.append(f"author: {yaml_str(author)}")
    out += ["lang: en", "toc-title: Contents", "---", ""]
    if draft:
        why = " — built with validation errors" if had_errors else ""
        out += ["::: draft", f"**DRAFT**{why}. Not for delivery.", ":::", ""]
    out += ["::: confidential",
            f"**Confidential.** Prepared for {client}. Contains security-sensitive "
            "information; distribute only to the people named in the rules of engagement.",
            ":::", ""]

    # 1. Executive summary
    counts = {s: sum(1 for f in findings if f.severity == s) for s in SEVERITIES}
    out += ["# Executive summary", ""]
    if summary.strip():
        out += [demote(rebase_links(summary.strip(), eng / "report", out_dir, missing), 1), ""]
    else:
        worst = next((s for s in SEVERITIES if counts[s]), None)
        lead = (f"The assessment identified **{len(findings)}** finding"
                f"{'s' if len(findings) != 1 else ''}")
        lead += f", the most severe rated **{worst}**." if worst else "."
        out += [lead, ""]
    out += ["| Severity | Count |", "|---|---:|"]
    out += [f"| {sev_badge(s)} | {counts[s]} |" for s in SEVERITIES]
    out += [""]

    # 2. Engagement overview (from scope.txt)
    out += ["# Engagement overview", ""]
    rows = [("Client", scope.get("CLIENT")), ("Engagement", name),
            ("Authorization", scope.get("AUTH REF")), ("Testing window", scope.get("WINDOW")),
            ("Constraints", scope.get("CONSTRAINTS"))]
    out += ["| | |", "|---|---|"]
    out += [f"| **{k}** | {md_cell(v)} |" for k, v in rows if v]
    out += [""]
    for key, label in (("IN SCOPE", "In scope"), ("OUT SCOPE", "Out of scope")):
        if scope.get(key):
            out += [f"**{label}:**", ""]
            out += [f"- `{ln}`" for ln in scope[key].splitlines() if ln.strip()]
            out += [""]

    # 3. Findings summary
    out += ["# Findings summary", ""]
    if findings:
        out += ["| Ref | Finding | Severity | Affected | Status | ATT&CK |",
                "|---|---|---|---|---|---|"]
        for f in findings:
            out.append(f"| [{f.ref}](#{f.ref.lower()}) | {md_cell(f.title)} | {sev_badge(f.severity)} "
                       f"| {md_cell(f.meta.get('Affected asset(s)', ''))} | {f.status} "
                       f"| {tech_links(f.techniques)} |")
    else:
        out.append("No findings were recorded.")
    out += [""]

    # 4. ATT&CK coverage
    by_tech: dict[str, list[Finding]] = {}
    for f in findings:
        for t in f.techniques:
            by_tech.setdefault(t, []).append(f)
    if by_tech:
        out += ["# MITRE ATT&CK coverage", "",
                "Techniques exercised during the engagement, mapped to the findings that "
                "demonstrate them. The accompanying `*-attack-layer.json` loads into the "
                "[ATT&CK Navigator](https://mitre-attack.github.io/attack-navigator/).", "",
                "| Technique | Findings |", "|---|---|"]
        for t in sorted(by_tech):
            refs = ", ".join(f"[{f.ref}](#{f.ref.lower()})" for f in by_tech[t])
            out.append(f"| [{t}]({technique_url(t)}) | {refs} |")
        out += [""]

    # 5. Detailed findings
    out += ["# Detailed findings", ""]
    for f in findings:
        out += [f"## {f.ref}: {f.title} {{#{f.ref.lower()}}}", ""]
        out += ["| | |", "|---|---|",
                f"| **Severity** | {sev_badge(f.severity)} |",
                f"| **Affected asset(s)** | {md_cell(f.meta.get('Affected asset(s)', ''))} |",
                f"| **Status** | {f.status} |"]
        if f.tactics:
            out.append("| **ATT&CK tactic** | " + ", ".join(
                f"[{TACTICS.get(t, t)} ({t})]({tactic_url(t)})" for t in f.tactics) + " |")
        out.append(f"| **ATT&CK technique** | {tech_links(f.techniques)} |")
        if f.htpx:
            out.append("| **htpx entry** | " + ", ".join(f"`{e.id}`" for e in f.htpx) + " |")
        out += [""]
        for name in REQUIRED_SECTIONS[:3] + ["Reproduction", "Remediation", "References"]:
            body = f.sections.get(name, "").strip()
            if body:
                body = rebase_links(body, f.path.parent, out_dir, missing)
                out += [f"### {name}", "", demote(body, 2), ""]
        # Any extra section the tester added keeps its place after the standard ones.
        for name, body in f.sections.items():
            if name not in REQUIRED_SECTIONS + OPTIONAL_SECTIONS and body.strip():
                body = rebase_links(body.strip(), f.path.parent, out_dir, missing)
                out += [f"### {name}", "", demote(body, 2), ""]
        if f.detections:
            out += ["### Detection guidance", "",
                    "From the htpx red↔blue corpus: how a defender sees this technique.", ""]
            for d in f.detections:
                ev = d.meta.get("event_ids") or []
                bits = [f"`{d.meta.get('detection', 'detection')}`"]
                if ev:
                    bits.append("event IDs " + ", ".join(str(x) for x in ev))
                out += [f"#### {d.title}", "", f"*{' · '.join(bits)}* — htpx `{d.id}`", "",
                        demote(d.body, 4), ""]
    return "\n".join(out).rstrip() + "\n"


def navigator_layer(name: str, findings: list[Finding]) -> dict:
    techs: dict[str, dict] = {}
    for f in findings:
        for t in f.techniques:
            cur = techs.get(t)
            if cur is None or SEV_SCORE[f.severity] > cur["score"]:
                techs[t] = {"techniqueID": t, "score": SEV_SCORE[f.severity],
                            "color": SEV_COLOR[f.severity], "comment": "", "enabled": True}
        for t in f.techniques:
            c = techs[t]["comment"]
            techs[t]["comment"] = (c + "; " if c else "") + f"{f.ref} {f.title} ({f.severity})"
    return {
        "name": f"{name} — findings",
        "versions": {"layer": "4.5", "navigator": "5.1.0"},
        "domain": "enterprise-attack",
        "description": "Techniques exercised by the engagement's findings; score = worst severity "
                       "(5 Critical … 1 Info).",
        "sorting": 3,
        "hideDisabled": False,
        "techniques": sorted(techs.values(), key=lambda x: x["techniqueID"]),
        "gradient": {"colors": [SEV_COLOR["Info"], SEV_COLOR["Critical"]], "minValue": 1, "maxValue": 5},
        "legendItems": [{"label": s, "color": SEV_COLOR[s]} for s in SEVERITIES],
    }


# ── output ───────────────────────────────────────────────────────────────────

def pandoc_html(md_path: Path, html_path: Path, resource_path: list[Path]) -> None:
    cmd = ["pandoc", str(md_path), "--from", "markdown", "--to", "html5", "--standalone",
           "--toc", "--toc-depth=2", "--embed-resources",
           "--resource-path", os.pathsep.join(str(p) for p in resource_path),
           "-o", str(html_path)]
    if CSS_FILE.is_file():
        cmd += ["--css", str(CSS_FILE)]
    subprocess.run(cmd, check=True)


def build_pdf(md_path: Path, html_path: Path, pdf_path: Path, resource_path: list[Path]) -> str | None:
    """HTML-first engines reuse the report's CSS, so the PDF looks like the HTML; the
    LaTeX/typst fallbacks get pandoc's default look. Returns the engine used, or None."""
    if shutil.which("weasyprint"):
        subprocess.run(["weasyprint", "-q", str(html_path), str(pdf_path)], check=True)
        return "weasyprint"
    if shutil.which("wkhtmltopdf"):
        subprocess.run(["wkhtmltopdf", "--quiet", "--enable-local-file-access",
                        str(html_path), str(pdf_path)], check=True)
        return "wkhtmltopdf"
    for eng in ("typst", "xelatex", "lualatex", "pdflatex"):
        if shutil.which(eng):
            subprocess.run(["pandoc", str(md_path), "--toc", f"--pdf-engine={eng}",
                            "--resource-path", os.pathsep.join(str(p) for p in resource_path),
                            "-o", str(pdf_path)], check=True)
            return eng
    return None


def committable(paths: list[Path]) -> list[Path]:
    """The output files git could commit: inside a work tree and either not ignored or
    already tracked. Checked per real filename — a `build/*` rule with a `!*.md`
    exception ignores the directory's other files and still publishes the report."""
    if not paths or not shutil.which("git"):
        return []
    probe = paths[0].parent
    while not probe.exists():
        probe = probe.parent
    inside = subprocess.run(["git", "-C", str(probe), "rev-parse", "--is-inside-work-tree"],
                            capture_output=True, text=True)
    if inside.returncode != 0 or inside.stdout.strip() != "true":
        return []
    bad = []
    for p in paths:
        tracked = subprocess.run(["git", "-C", str(probe), "ls-files", "--error-unmatch", str(p)],
                                 capture_output=True).returncode == 0
        ignored = subprocess.run(["git", "-C", str(probe), "check-ignore", "-q", "--no-index",
                                  str(p)], capture_output=True).returncode == 0
        if tracked or not ignored:
            bad.append(p)
    return bad


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        prog="mkreport",
        description="Build a pentest report (Markdown/HTML/PDF + ATT&CK layer) from an "
                    "engagement's findings.")
    ap.add_argument("engagement", nargs="?", default=os.environ.get("ENGAGEMENT"),
                    help="engagement directory (default: $ENGAGEMENT)")
    ap.add_argument("-o", "--out", help="output directory (default: <engagement>/report/build)")
    ap.add_argument("-f", "--format", default="md,html,pdf,layer",
                    help="comma list of md,html,pdf,layer (default: all; pdf is skipped with a "
                         "note when no engine is installed unless asked for alone)")
    ap.add_argument("--corpus", help=f"htpx entries/ dir (default: {DEFAULT_CORPUS})")
    ap.add_argument("--author", default=os.environ.get("REPORT_AUTHOR", ""),
                    help="author line (default: $REPORT_AUTHOR)")
    ap.add_argument("--date", default=_dt.date.today().isoformat(), help="report date")
    ap.add_argument("--check", action="store_true", help="validate only; write nothing")
    ap.add_argument("--draft", action="store_true",
                    help="stamp every page DRAFT; also builds despite validation errors")
    a = ap.parse_args(argv)

    if not a.engagement:
        ap.error("no engagement: pass a directory or set $ENGAGEMENT (mkengagement / eng)")
    eng = Path(a.engagement).expanduser().resolve()
    if not eng.is_dir():
        print(f"mkreport: not a directory: {eng}", file=sys.stderr)
        return 2
    formats = {x.strip() for x in a.format.split(",") if x.strip()}
    bad = formats - {"md", "html", "pdf", "layer"}
    if bad:
        ap.error(f"unknown format(s): {', '.join(sorted(bad))}")

    corpus_root = Path(a.corpus).expanduser() if a.corpus else DEFAULT_CORPUS
    corpus = Corpus(corpus_root)
    scope = parse_scope(eng / "scope" / "scope.txt")
    tmpl = template_sections()
    probs = Problems()

    if not scope:
        probs.warn(eng / "scope" / "scope.txt", "missing or empty; report has no engagement overview")
    elif not scope.get("CLIENT"):
        probs.warn(eng / "scope" / "scope.txt", "CLIENT is blank; using the engagement name")

    findings: list[Finding] = []
    for p in collect_findings(eng):
        f = parse_finding(p)
        if f is None:
            probs.warn(p, "not a finding (first line is not '# Finding: …'); skipped")
            continue
        resolve_finding(f, corpus, tmpl, probs)
        findings.append(f)
    if not findings:
        probs.warn(eng / "report", "no findings found (copy offensive/templates/finding.md here)")

    findings.sort(key=lambda f: (-SEV_SCORE[f.severity], f.path.name))
    for i, f in enumerate(findings, 1):
        f.ref = f"F-{i:02d}"

    for w in probs.warnings:
        print(f"warning: {w}", file=sys.stderr)
    for e in probs.errors:
        print(f"error:   {e}", file=sys.stderr)
    if a.check:
        print(f"mkreport: {len(findings)} finding(s), {len(probs.errors)} error(s), "
              f"{len(probs.warnings)} warning(s)")
        return 1 if probs.errors else 0
    if probs.errors and not a.draft:
        print(f"mkreport: {len(probs.errors)} error(s) — fix them, or --draft to build anyway",
              file=sys.stderr)
        return 1

    out = Path(a.out).expanduser().resolve() if a.out else eng / "report" / "build"
    name = scope.get("ENGAGEMENT") or eng.name
    safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", name)
    stem = safe + "-report"
    targets = {"md": out / f"{stem}.md", "html": out / f"{stem}.html",
               "pdf": out / f"{stem}.pdf", "layer": out / f"{safe}-attack-layer.json"}
    risky = committable([targets[f] for f in sorted(formats)]) if not a.out else []
    if risky:
        # The role layer's one hard rule (see _eng_writeroot in offensive.zsh): engagement
        # data never lands where git can commit it. Each real output file is checked — an
        # ignored build dir is fine (the example's is), a tracked or un-ignored file is a
        # `git add -A` away from publishing the client's report.
        print("mkreport: refusing to write report files git could commit:\n"
              + "".join(f"  {p}\n" for p in risky)
              + "  pass --out DIR, or git-ignore (and untrack) them if the repo is private "
              "and meant to hold them", file=sys.stderr)
        return 2
    out.mkdir(parents=True, exist_ok=True)
    summary_p = eng / "report" / "summary.md"
    summary = summary_p.read_text(encoding="utf-8") if summary_p.is_file() else ""
    missing: list[str] = []
    md = render_markdown(eng, scope, findings, summary, a.author, a.draft, a.date, out,
                         had_errors=bool(probs.errors), missing=missing)
    for m in sorted(set(missing)):
        print(f"warning: linked file not found: {m}", file=sys.stderr)

    # Pandoc needs the Markdown on disk even when only HTML/PDF was asked for.
    keep_md = "md" in formats
    # Intermediates (Markdown for pandoc, HTML for the PDF engine) go to a temp dir when
    # that format was not asked for, so a PDF-only rebuild never clobbers or deletes an
    # HTML deliverable from an earlier full build.
    tmpdir = tempfile.TemporaryDirectory()
    scratch = Path(tmpdir.name)
    md_path = targets["md"] if keep_md else scratch / f"{stem}.md"
    md_path.write_text(md, encoding="utf-8")
    written = [md_path] if keep_md else []
    # Links were rebased to be relative to `out`, so that is where pandoc resolves them.
    resource_path = [out]

    try:
        html_path = targets["html"] if "html" in formats else scratch / f"{stem}.html"
        need_html = "html" in formats or "pdf" in formats
        if need_html:
            if not shutil.which("pandoc"):
                print("mkreport: pandoc not found — install it (apt install pandoc) for HTML/PDF",
                      file=sys.stderr)
                return 2
            pandoc_html(md_path, html_path, resource_path)
            if "html" in formats:
                written.append(html_path)
        if "pdf" in formats:
            pdf_path = targets["pdf"]
            used = build_pdf(md_path, html_path, pdf_path, resource_path)
            if used:
                written.append(pdf_path)
            elif formats == {"pdf"}:
                print("mkreport: no PDF engine (weasyprint, wkhtmltopdf, typst or LaTeX)",
                      file=sys.stderr)
                return 2
            else:
                print("note: no PDF engine found (apt install weasyprint); skipped PDF",
                      file=sys.stderr)
        if "layer" in formats:
            lp = targets["layer"]
            lp.write_text(json.dumps(navigator_layer(name, findings), indent=2) + "\n",
                          encoding="utf-8")
            written.append(lp)
    except subprocess.CalledProcessError as exc:
        print(f"mkreport: {exc.cmd[0]} failed (exit {exc.returncode})", file=sys.stderr)
        return 2
    finally:
        tmpdir.cleanup()

    sev = ", ".join(f"{sum(1 for f in findings if f.severity == s)} {s}" for s in SEVERITIES)
    print(f"✓ {len(findings)} finding(s) ({sev})" + ("  [DRAFT]" if a.draft else ""))
    for p in written:
        print(f"  → {p}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""scripts/attack-check.py — verify the corpus's ATT&CK tags against a MITRE release.

htpx tags every entry with one tactic and one or more techniques. MITRE ships two
Enterprise releases a year (April and October), and each one can revoke a
technique into another, deprecate one outright, rename one, or move it between
tactics. This script holds the corpus to one STIX bundle and says exactly what a
release changed for the IDs htpx actually uses.

`attack.lock` records the release the tags were last verified against. CI is
offline and never downloads a bundle; it only asserts that README's "currently
**vNN (Month YYYY)**" line agrees with that lock. The network half runs in
`.github/workflows/attack-release.yml`, weekly, and opens a PR when MITRE ships.

Usage:
  scripts/attack-check.py --latest
      Print the newest Enterprise ATT&CK version from attack-stix-data's index.
  scripts/attack-check.py --check-readme
      Offline: README's version line must name attack.lock's major + month.
  scripts/attack-check.py [--version X.Y | --bundle FILE] [--since X.Y | --since-bundle FILE]
                          [--fix] [--bump] [--report FILE]
      Verify every entry against release X.Y (default: attack.lock's). With --since,
      also diff the techniques the corpus uses between the two releases and list the
      techniques new in X.Y. --fix retags revoked IDs to their MITRE replacement (a
      mechanical, one-to-one move, applied to both halves of a pair so ci.yml's tag
      agreement still holds). --bump writes X.Y into attack.lock and README.

Exit status: 0 clean; 1 findings that need a human (unknown/deprecated IDs, a
revoked ID with no single replacement, an entry none of whose techniques sit under
its tactic); 2 usage or download error. Stdlib only — no pip install on the runner.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import pathlib
import re
import sys
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOCK = ROOT / "attack.lock"
README = ROOT / "README.md"
INDEX_URL = "https://raw.githubusercontent.com/mitre-attack/attack-stix-data/master/index.json"
BUNDLE_URL = ("https://raw.githubusercontent.com/mitre-attack/attack-stix-data/master/"
              "enterprise-attack/enterprise-attack-{v}.json")
# README's version line. Kept loose on whitespace because the sentence wraps.
README_RE = re.compile(r"currently(\s+)\*\*v(\d+)(\s+)\((\w+)(\s+)(\d{4})\)\*\*")
TECH_RE = re.compile(r"T\d{4}(?:\.\d{3})?")


def die(msg: str) -> None:
    print(f"attack-check: {msg}", file=sys.stderr)
    sys.exit(2)


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "htpx-attack-check"})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            return r.read()
    except OSError as e:
        die(f"download failed: {url}: {e}")
    raise AssertionError  # unreachable


def latest() -> tuple[str, str]:
    """(version, ISO release date) of the newest Enterprise collection."""
    idx = json.loads(fetch(INDEX_URL))
    for c in idx["collections"]:
        if c["name"] == "Enterprise ATT&CK":
            v = c["versions"][0]
            return v["version"], v["modified"][:10]
    die("no Enterprise ATT&CK collection in index.json")
    raise AssertionError


def release_date(version: str) -> str:
    """The date the MAJOR shipped (vNN.0), which is what MITRE announces and README
    quotes. A dot release (20.1) is a fix-up a few weeks later; its own `modified`
    date would make README say November for an October release."""
    idx = json.loads(fetch(INDEX_URL))
    major = version.split(".")[0]
    for c in idx["collections"]:
        if c["name"] == "Enterprise ATT&CK":
            dates = {v["version"]: v["modified"][:10] for v in c["versions"]}
            for want in (f"{major}.0", f"{major}", version):
                if want in dates:
                    return dates[want]
    die(f"version {version} not in attack-stix-data's index")
    raise AssertionError


def read_lock() -> dict[str, str]:
    out: dict[str, str] = {}
    for line in LOCK.read_text().splitlines():
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


class Bundle:
    """The parts of an Enterprise STIX bundle this script reads, keyed by ATT&CK ID."""

    def __init__(self, raw: bytes, label: str):
        self.label = label
        objs = json.loads(raw)["objects"]
        by_stix = {o["id"]: o for o in objs}
        self.tech: dict[str, dict] = {}
        self.tactic: dict[str, dict] = {}
        shortname: dict[str, str] = {}
        for o in objs:
            ext = next((r["external_id"] for r in o.get("external_references", [])
                        if r.get("source_name") == "mitre-attack" and "external_id" in r), None)
            if not ext:
                continue
            if o["type"] == "attack-pattern":
                self.tech[ext] = o
            elif o["type"] == "x-mitre-tactic":
                self.tactic[ext] = o
                shortname[o["x_mitre_shortname"]] = ext
        self.revoked_by: dict[str, str] = {}
        for o in objs:
            if o["type"] == "relationship" and o.get("relationship_type") == "revoked-by":
                tgt = by_stix.get(o["target_ref"], {})
                tid = next((r["external_id"] for r in tgt.get("external_references", [])
                            if r.get("source_name") == "mitre-attack"), None)
                src = next((k for k, v in self.tech.items() if v["id"] == o["source_ref"]), None)
                if src and tid:
                    self.revoked_by[src] = tid
        self.phases = {k: sorted(shortname.get(p["phase_name"], "?")
                                 for p in v.get("kill_chain_phases", []))
                       for k, v in self.tech.items()}

    def live(self, tid: str) -> bool:
        o = self.tech.get(tid)
        return bool(o) and not o.get("revoked") and not o.get("x_mitre_deprecated")

    def name(self, tid: str) -> str:
        return self.tech[tid]["name"] if tid in self.tech else "?"


def load_bundle(version: str | None, path: str | None, label: str) -> Bundle:
    if path:
        return Bundle(pathlib.Path(path).read_bytes(), label)
    return Bundle(fetch(BUNDLE_URL.format(v=version)), label)


def frontmatter(text: str) -> str:
    parts = text.split("---", 2)
    return parts[1] if len(parts) == 3 else ""


def entries():
    for f in sorted((ROOT / "entries").glob("*/*.md")):
        fm = frontmatter(f.read_text())
        tac = re.search(r"^\s+tactic:\s*(\S+)", fm, re.MULTILINE)
        techs = re.search(r"^\s+techniques:\s*\[(.*?)\]", fm, re.MULTILINE)
        yield f, (tac.group(1) if tac else ""), TECH_RE.findall(techs.group(1) if techs else "")


def retag(path: pathlib.Path, old: str, new: str) -> None:
    """Swap one technique ID inside the frontmatter `techniques:` list only."""
    text = path.read_text()
    head, sep, body = text.partition("\n---\n") if text.startswith("---\n") else (text, "", "")

    def sub(m: re.Match) -> str:
        ids = [new if t == old else t for t in TECH_RE.findall(m.group(2))]
        seen: list[str] = []
        for t in ids:  # a revoked ID can land on one the entry already carries
            if t not in seen:
                seen.append(t)
        return f"{m.group(1)}[{', '.join(seen)}]"

    head = re.sub(r"(^\s+techniques:\s*)\[(.*?)\]", sub, head, count=1, flags=re.MULTILINE)
    path.write_text(head + sep + body)


def bump(version: str) -> None:
    date = release_date(version)
    d = dt.date.fromisoformat(date)
    lock = LOCK.read_text()
    lock = re.sub(r"^attack_version=.*$", f"attack_version={version}", lock, flags=re.MULTILINE)
    lock = re.sub(r"^attack_released=.*$", f"attack_released={date}", lock, flags=re.MULTILINE)
    LOCK.write_text(lock)
    text = README.read_text()
    major = version.split(".")[0]
    new, n = README_RE.subn(  # keep the original whitespace, so a wrapped line stays wrapped
        lambda m: f"currently{m.group(1)}**v{major}{m.group(3)}({d:%B}{m.group(5)}{d:%Y})**",
        text, count=1)
    if n != 1:
        die("README.md has no 'currently **vNN (Month YYYY)**' line to bump")
    README.write_text(new)


def check_readme() -> int:
    lock = read_lock()
    m = README_RE.search(README.read_text())
    if not m:
        print("README VERSION MISSING: no 'currently **vNN (Month YYYY)**' line in README.md")
        return 1
    d = dt.date.fromisoformat(lock["attack_released"])
    want = (lock["attack_version"].split(".")[0], f"{d:%B}", f"{d:%Y}")
    if (m.group(2), m.group(4), m.group(6)) != want:
        print(f"README VERSION STALE: README says v{m.group(2)} ({m.group(4)} {m.group(6)}), "
              f"attack.lock says {lock['attack_version']} ({want[1]} {want[2]})")
        return 1
    print(f"README ATT&CK version agrees with attack.lock ({lock['attack_version']})")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--latest", action="store_true")
    ap.add_argument("--check-readme", action="store_true")
    ap.add_argument("--version")
    ap.add_argument("--bundle")
    ap.add_argument("--since")
    ap.add_argument("--since-bundle")
    ap.add_argument("--fix", action="store_true")
    ap.add_argument("--bump", action="store_true")
    ap.add_argument("--report")
    a = ap.parse_args()

    if a.latest:
        v, d = latest()
        print(f"{v} {d}")
        return 0
    if a.check_readme:
        return check_readme()

    version = a.version or read_lock()["attack_version"]
    cur = load_bundle(version, a.bundle, f"v{version}")
    old = (load_bundle(a.since, a.since_bundle, f"v{a.since or '?'}")
           if a.since or a.since_bundle else None)

    judgment: list[str] = []   # needs a human
    fixed: list[str] = []      # mechanical retags applied (or proposed without --fix)
    notes: list[str] = []      # informational
    used: dict[str, list[str]] = {}
    retags: dict[str, str] = {}

    for f, tac, techs in entries():
        rel = f.relative_to(ROOT).as_posix()
        t_obj = cur.tactic.get(tac)
        if not t_obj or t_obj.get("revoked") or t_obj.get("x_mitre_deprecated"):
            judgment.append(f"`{rel}`: tactic `{tac}` is unknown or retired in {cur.label}")
        for t in techs:
            used.setdefault(t, []).append(rel)
            o = cur.tech.get(t)
            if not o:
                judgment.append(f"`{rel}`: `{t}` does not exist in {cur.label}")
            elif o.get("revoked"):
                rep = cur.revoked_by.get(t)
                if rep and cur.live(rep):
                    retags[t] = rep
                    fixed.append(f"`{rel}`: `{t}` was revoked into `{rep}` ({cur.name(rep)})")
                    if a.fix:
                        retag(f, t, rep)
                else:
                    judgment.append(f"`{rel}`: `{t}` is revoked with no single live replacement")
            elif o.get("x_mitre_deprecated"):
                judgment.append(f"`{rel}`: `{t}` ({o['name']}) is deprecated in {cur.label} — "
                                "pick a replacement by hand")
        # One tactic per entry, possibly several techniques: at least ONE must sit under it
        # (k8s-privileged-pod pairs T1610, Execution, with T1611 under TA0004 — fine).
        live = [t for t in techs if cur.live(retags.get(t, t))]
        if live and tac in cur.tactic and not any(tac in cur.phases[retags.get(t, t)] for t in live):
            judgment.append(f"`{rel}`: none of {', '.join(live)} is listed under `{tac}` in "
                            f"{cur.label} (they sit under "
                            f"{', '.join(sorted({p for t in live for p in cur.phases[retags.get(t, t)]}))})")

    if old:
        for t in sorted(used):
            if t not in old.tech or t not in cur.tech:
                continue
            x, y = old.tech[t], cur.tech[t]
            if x["name"] != y["name"]:
                notes.append(f"`{t}` renamed: {x['name']} → {y['name']} "
                             f"(prose that quotes the name may need a touch)")
            if old.phases[t] != cur.phases[t]:
                notes.append(f"`{t}` tactics moved: {', '.join(old.phases[t])} → "
                             f"{', '.join(cur.phases[t])}")
            if x.get("x_mitre_version") != y.get("x_mitre_version") and not y.get("revoked"):
                notes.append(f"`{t}` ({y['name']}) content updated "
                             f"{x.get('x_mitre_version')} → {y.get('x_mitre_version')}")
        new = sorted(k for k in set(cur.tech) - set(old.tech) if cur.live(k))
    else:
        new = []

    lines = [f"## ATT&CK check — Enterprise {cur.label}"
             + (f" (diffed against {old.label})" if old else ""), ""]
    lines.append(f"{len(used)} distinct technique IDs across "
                 f"{sum(1 for _ in entries())} entries.")
    lines.append("")
    for title, items in (("Needs a human", judgment),
                         ("Revoked → retagged" if a.fix else "Revoked (run with --fix)", fixed),
                         ("Changes to techniques the corpus uses", notes)):
        lines.append(f"### {title}")
        lines.append("")
        lines += [f"- {i}" for i in items] or ["- none"]
        lines.append("")
    if old:
        lines.append(f"### New in {cur.label} — coverage candidates, not obligations")
        lines.append("")
        lines += [f"- `{k}` {cur.name(k)} ({', '.join(cur.phases[k])}; "
                  f"{', '.join(cur.tech[k].get('x_mitre_platforms', []))})" for k in new] or ["- none"]
        lines.append("")
    report = "\n".join(lines)
    print(report)
    if a.report:
        pathlib.Path(a.report).write_text(report + "\n")

    if a.bump:
        bump(version)
    return 1 if judgment else 0


if __name__ == "__main__":
    sys.exit(main())

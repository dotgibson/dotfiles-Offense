#!/usr/bin/env bash
# test/check-report.sh
# ──────────────────────────────────────────────────────────────────────────────
# REPORT PIPELINE — does `mkreport` still turn findings into a correct report?
#
# offensive/reporting/mkreport.py reads three things this repo does not freeze in one
# place: the finding template (offensive/templates/finding.md), the scope sheet
# mkengagement seeds, and the VENDORED htpx corpus (offensive/companion/entries). Any of
# the three can move under it — a companion-sync renames an entry, someone rewords a
# template field — and the first person to notice would be a tester building a client
# deliverable at midnight. So this builds the fictional example engagement in
# offensive/reporting/example/ on every run and asserts on what comes out.
#
# What it checks:
#   1. the example validates clean (`--check` exits 0, no errors)
#   2. findings are ordered by severity and numbered F-01…
#   3. each htpx id resolves: ATT&CK technique links, tactic, and the PAIRED blue
#      detection's title — read from the corpus here, not hard-coded, so a sync that
#      retitles an entry does not red this gate for the wrong reason
#   4. the ATT&CK Navigator layer is valid JSON with worst-severity scores
#   5. the validation gate bites: a raw template, an unknown htpx id and a malformed
#      technique id each fail the build; --draft builds anyway and says DRAFT
#   6. the template still carries every field mkreport reads (template ↔ parser drift)
#   7. fenced `# comments` are not demoted into headings
#   8. HTML (and PDF, when an engine is present) is produced and self-contained
#
# pandoc / PDF-engine checks SKIP when the tool is absent so this runs on any box;
# checks.yml installs pandoc + weasyprint, so CI runs them all.
#
# Usage: test/check-report.sh        exit 0 = all pass, 1 = a failure
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MK="$ROOT/offensive/reporting/mkreport.py"
EX="$ROOT/offensive/reporting/example"
CORPUS="$ROOT/offensive/companion/entries"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0 skip=0
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; pass=$((pass + 1)); }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; fail=$((fail + 1)); }
skp()  { printf '  \033[33m–\033[0m %s (skipped: %s)\n' "$1" "$2"; skip=$((skip + 1)); }
has()  { grep -qF -- "$2" "$1"; }
mk()   { python3 "$MK" "$@"; }

echo ":: mkreport"
command -v python3 >/dev/null || { echo "python3 not found"; exit 1; }

# 1 ── the example validates clean
if out="$(mk "$EX" --check 2>&1)"; then
  if grep -q '^error:' <<<"$out"; then bad "example --check printed errors"; else ok "example validates clean"; fi
else
  bad "example --check failed:"; printf '%s\n' "$out" | sed 's/^/      /'
fi

# 2-4 ── build Markdown + layer and read them
mk "$EX" --out "$TMP/out" --format md,layer --date 2026-12-05 >/dev/null
MD="$(ls "$TMP"/out/*-report.md)"
LAYER="$(ls "$TMP"/out/*-attack-layer.json)"

if has "$MD" "## F-01: Certificate template allows any user to impersonate a Domain Admin (ESC1)" &&
   has "$MD" "## F-05: Domain users and groups enumerable without strong logging"; then
  ok "ordered by severity (Critical first, Low last)"
else bad "severity ordering / F-nn numbering"; fi

has "$MD" "(https://attack.mitre.org/techniques/T1558/003/)" &&
  ok "sub-technique links to /T1558/003/" || bad "T1558.003 link missing or malformed"
has "$MD" "[Credential Access (TA0006)](https://attack.mitre.org/tactics/TA0006/)" &&
  ok "tactic resolved from the htpx entry" || bad "tactic not resolved"
has "$MD" "[T1087.002](https://attack.mitre.org/techniques/T1087/002/)" &&
  ok "explicit ATT&CK field works without htpx" || bad "explicit ATT&CK ids missing"

# Every htpx id the example names must resolve to its paired detection's CURRENT title.
while IFS= read -r eid; do
  red="$CORPUS/red/$eid.md"
  [[ -f "$red" ]] || { bad "example names htpx '$eid', not in the corpus"; continue; }
  pair="$(sed -n 's/^pair:[[:space:]]*//p' "$red" | head -1)"
  title="$(sed -n 's/^title:[[:space:]]*//p' "$CORPUS/blue/$pair.md" | head -1)"
  if has "$MD" "#### $title" && has "$MD" "htpx \`$pair\`"; then
    ok "htpx $eid → detection $pair"
  else bad "detection for $eid ($pair: $title) not in report"; fi
done < <(sed -n 's/^- \*\*htpx:\*\*[[:space:]]*\([a-z0-9-]\{1,\}\).*/\1/p' "$EX"/report/*.md)

if python3 - "$LAYER" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
t = {x["techniqueID"]: x for x in d["techniques"]}
assert d["domain"] == "enterprise-attack"
assert t["T1649"]["score"] == 5, t["T1649"]
assert t["T1087.002"]["score"] == 2
assert "F-01" in t["T1649"]["comment"]
assert len(t) == 6, sorted(t)
PY
then ok "Navigator layer: valid, 6 techniques, worst-severity scores"; else bad "Navigator layer"; fi

# 5 ── the gate bites
neg() { # name, sed-expr-or-cmd, expected-substring
  local d="$TMP/neg-$1"; rm -rf "$d"; cp -r "$EX" "$d"; eval "$2"
  local o rc=0; o="$(mk "$d" --check 2>&1)" || rc=$?
  if [[ $rc -eq 1 ]] && grep -qF -- "$3" <<<"$o"; then ok "rejects: $1"
  else bad "did not reject $1 (rc=$rc)"; printf '%s\n' "$o" | sed 's/^/      /'; fi
}
neg raw-template "cp '$ROOT/offensive/templates/finding.md' \"\$d/report/99-new.md\"" "still the template text"
neg unknown-htpx "sed -i 's/^- \*\*htpx:\*\* kerberoast-getuserspns/- **htpx:** no-such-entry/' \"\$d/report/01-kerberoast-svc-sql.md\"" "not in the corpus"
neg bad-technique "sed -i 's/^- \*\*ATT&CK:\*\* T1087.002/- **ATT\&CK:** T10872/' \"\$d/report/05-anonymous-ldap.md\"" "is not a technique id"
neg bare-placeholder "sed -i 's/^Any domain user can request/Confirmed on <hostname>. Any domain user can request/' \"\$d/report/01-kerberoast-svc-sql.md\"" "placeholder: <hostname>"
neg optional-placeholder "sed -i 's/^2. Run .impacket-GetUserSPNs. with/2. Connect to \`<dc-host>\` and run impacket-GetUserSPNs with/' \"\$d/report/01-kerberoast-svc-sql.md\"" "'Reproduction' still has a placeholder"
neg unset-severity "sed -i 's/^- \*\*Severity:\*\* High/- **Severity:** Critical \/ High/' \"\$d/report/03-smb-signing-relay.md\"" "severity not set"

d="$TMP/neg-raw-template"
if mk "$d" --draft --out "$TMP/draft" --format md >/dev/null 2>&1 && has "$TMP"/draft/*-report.md "**DRAFT**"; then
  ok "--draft builds anyway and stamps DRAFT"
else bad "--draft"; fi
if ! mk "$d" --out "$TMP/nodraft" --format md >/dev/null 2>&1 && [[ ! -e "$TMP/nodraft" ]]; then
  ok "errors stop the build before anything is written"
else bad "build with errors wrote output"; fi

# --draft on a CLEAN tree still stamps DRAFT (the flag, not the error count, decides).
mk "$EX" --draft --out "$TMP/cleandraft" --format md >/dev/null 2>&1
if has "$TMP"/cleandraft/*-report.md "**DRAFT**. Not for delivery." &&
   ! has "$TMP"/cleandraft/*-report.md "validation errors"; then
  ok "--draft stamps a clean report too"
else bad "--draft ignored on a clean tree"; fi

# Screenshot links are relative to the FINDING; the report lives in report/build/.
d="$TMP/shot"; cp -r "$EX" "$d"; mkdir -p "$d/screenshots"
python3 -c 'import base64,sys; open(sys.argv[1],"wb").write(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))' "$d/screenshots/proof.png"
printf '\n![proof](../screenshots/proof.png)\n' >>"$d/report/02-adcs-esc1.md"
mk "$d" --out "$d/report/build" --format md,html >/dev/null 2>&1 || true
if has "$d"/report/build/*-report.md "![proof](../../screenshots/proof.png)"; then
  ok "screenshot link rebased onto the output directory"
else bad "screenshot link not rebased"; fi
if command -v pandoc >/dev/null; then
  has "$d"/report/build/*-report.html 'src="data:image/png' && ok "screenshot embedded in HTML" ||
    bad "screenshot missing from HTML"
fi

# A PDF-only rebuild must not delete the HTML a previous build delivered.
if command -v pandoc >/dev/null && { command -v weasyprint >/dev/null || command -v wkhtmltopdf >/dev/null; }; then
  mk "$EX" --out "$TMP/keep" --format html >/dev/null 2>&1
  mk "$EX" --out "$TMP/keep" --format pdf >/dev/null 2>&1
  [[ -f "$(ls "$TMP"/keep/*-report.html 2>/dev/null)" ]] && ok "PDF-only rebuild keeps existing HTML" ||
    bad "PDF-only rebuild deleted the HTML"
fi

# The engagement-data rule: no default build into an un-ignored path in a git work tree.
g="$TMP/repo"; mkdir -p "$g"; cp -r "$EX" "$g/eng"; git -C "$g" init -q
rc=0; o="$(mk "$g/eng" --format md 2>&1)" || rc=$?
if [[ $rc -eq 2 ]] && grep -qF "refusing to write" <<<"$o" && [[ ! -e "$g/eng/report/build" ]]; then
  ok "refuses to build into a git work tree"
else bad "built into a git work tree (rc=$rc)"; fi
printf 'eng/report/build/\n' >"$g/.gitignore"
mk "$g/eng" --format md >/dev/null 2>&1 && [[ -d "$g/eng/report/build" ]] &&
  ok "…unless that path is git-ignored" || bad "ignored build dir still refused"
rm -rf "$g/eng/report/build"
printf 'eng/report/build/*\n!eng/report/build/*.md\n' >"$g/.gitignore"
rc=0; mk "$g/eng" --format md,layer >/dev/null 2>&1 || rc=$?
[[ $rc -eq 2 && ! -e "$g/eng/report/build" ]] && ok "checks each output file, not the directory" ||
  bad "un-ignored report file inside an ignored dir was written (rc=$rc)"

# 6 ── template ↔ parser drift
before=$fail
for f in 'Severity' 'Affected asset(s)' 'Status' 'ATT&CK' 'htpx'; do
  grep -qF -- "- **$f:**" "$ROOT/offensive/templates/finding.md" || bad "finding.md lost the '$f' field"
done
for s in Summary Impact Evidence Reproduction Remediation References; do
  grep -qx "## $s" "$ROOT/offensive/templates/finding.md" || bad "finding.md lost the '## $s' section"
done
[[ $fail -eq $before ]] && ok "finding.md still carries every field and section mkreport reads"

# 7 ── fenced comments stay comments
d="$TMP/fence"; cp -r "$EX" "$d"
# shellcheck disable=SC2016  # literal backticks: a Markdown fence, not a command
printf '\n## Notes\n\n```sh\n# not a heading\necho hi\n```\n' >>"$d/report/04-password-spray.md"
mk "$d" --out "$TMP/fence-out" --format md >/dev/null
if grep -qx '# not a heading' "$TMP"/fence-out/*-report.md && has "$TMP"/fence-out/*-report.md "### Notes"; then
  ok "fenced '# comment' untouched; extra section kept"
else bad "fenced comment demoted or extra section lost"; fi

# 8 ── HTML / PDF
if command -v pandoc >/dev/null; then
  mk "$EX" --out "$TMP/html" --format html >/dev/null 2>&1
  H="$(ls "$TMP"/html/*-report.html 2>/dev/null || true)"
  if [[ -n "$H" ]] && has "$H" 'sev-critical' && has "$H" 'id="f-01"' && ! grep -q '<link rel="stylesheet"' "$H"; then
    ok "HTML self-contained, styled, anchors present"
  else bad "HTML output"; fi
  if command -v weasyprint >/dev/null || command -v wkhtmltopdf >/dev/null; then
    mk "$EX" --out "$TMP/pdf" --format pdf >/dev/null 2>&1
    P="$(ls "$TMP"/pdf/*-report.pdf 2>/dev/null || true)"
    [[ -n "$P" ]] && head -c 5 "$P" | grep -q '%PDF-' && ok "PDF built" || bad "PDF output"
  else skp "PDF" "no weasyprint/wkhtmltopdf"; fi
else
  skp "HTML/PDF" "no pandoc"
fi

echo
printf 'mkreport: %d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skip"
[[ $fail -eq 0 ]]

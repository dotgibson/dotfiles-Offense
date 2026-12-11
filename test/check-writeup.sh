#!/usr/bin/env bash
# shellcheck disable=SC2016  # backticks are literal Markdown here, never expansions
# test/check-writeup.sh
# ──────────────────────────────────────────────────────────────────────────────
# WRITE-UP PIPELINE — does `mkwriteup` still turn a lab write-up into a site page, and
# does its publish gate still bite?
#
# mkwriteup reads the writeup template mklab seeds, the VENDORED htpx corpus, and emits
# a page whose frontmatter dotfiles-web's `writeups` collection schema expects. Any of the
# three can drift: a companion-sync renames an entry, a template field is reworded, a
# frontmatter key is renamed on one side only. The page is PUBLIC, so the refusals matter
# as much as the output: this builds the fictional example-lab/ and then feeds it a raw
# template, a live box, a flag, a hash, a blue id and an unknown id, and wants each refused.
#
# Usage: test/check-writeup.sh        exit 0 = all pass, 1 = a failure
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MK="$ROOT/offensive/reporting/mkwriteup.py"
EX="$ROOT/offensive/reporting/example-lab/writeup.md"
TMPL="$ROOT/offensive/templates/writeup.md"
CORPUS="$ROOT/offensive/companion/entries"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; fail=$((fail + 1)); }
mk()  { python3 "$MK" "$@"; }

echo ":: mkwriteup"
command -v python3 >/dev/null || { echo "python3 not found"; exit 1; }

# 1 ── the example validates and renders
if mk "$EX" --check >/dev/null 2>&1; then ok "example validates clean"; else bad "example --check failed"; mk "$EX" --check || true; fi
mk "$EX" --out "$TMP/out" >/dev/null
PAGE="$TMP/out/sandpiper.md"
[[ -f "$PAGE" ]] && ok "page written as <slug>.md" || bad "no sandpiper.md in --out"

# 2 ── frontmatter carries the keys the site's schema requires
missing=""
for key in title platform date status difficulty os certs htpx attack summary; do
  grep -q "^$key: " "$PAGE" || missing="$missing $key"
done
[[ -z "$missing" ]] && ok "frontmatter has every key the writeups collection reads" || bad "frontmatter missing:$missing"

# 3 ── htpx ids resolve, and their techniques are read from the corpus (not hard-coded)
for id in ldap-recon asreproast-getnpusers dcsync-secretsdump; do
  f="$CORPUS/red/$id.md"
  [[ -f "$f" ]] || { bad "corpus lost red entry '$id' (the example cites it)"; continue; }
  for t in $(sed -n 's/^ *techniques: *\[\(.*\)\]/\1/p' "$f" | tr ',' ' '); do
    grep -q "^attack: .*\"$t\"" "$PAGE" || bad "technique $t of $id not in attack:"
  done
done
ok "htpx ids resolve to their corpus techniques"

# 4 ── comments, empty sections and the redaction marker behave
grep -q '<!-- the AD path' "$PAGE" && bad "template comment leaked into the page" || ok "HTML comments stripped"
grep -q '^## Loot & proof' "$PAGE" && bad "empty section rendered" || ok "empty optional section left off"
grep -qF '`<redacted>`' "$PAGE" && ok "<redacted> marker accepted" || bad "<redacted> marker lost"

# 5 ── the gate bites
refuse() {  # refuse <label> <file> <expected stderr fragment>
  local out
  if out="$(mk "$2" --check 2>&1)"; then bad "$1: accepted"; return; fi
  grep -qF -- "$3" <<<"$out" && ok "$1: refused" || { bad "$1: refused for the wrong reason"; printf '%s\n' "$out" | sed 's/^/      /'; }
}
sed -e 's/{{BOX}}/Raw/' -e 's/{{PLATFORM}}/htb/' -e 's/{{DATE}}/2026-12-11/' -e 's/{{TARGET}}/10.0.0.1/' "$TMPL" > "$TMP/raw.md"
refuse "raw template"       "$TMP/raw.md"   "section '## TL;DR' is empty"
sed 's/^- \*\*Status:\*\* own-lab/- **Status:** active/' "$EX" > "$TMP/live.md"
refuse "live box"           "$TMP/live.md"  "never publish a live box"
sed 's/The hash is `<redacted>`/The flag is 0123456789abcdef0123456789abcdef/' "$EX" > "$TMP/flag.md"
refuse "32-hex flag"        "$TMP/flag.md"  "32-hex token"
sed 's/The hash is `<redacted>`/HTB{not_a_real_flag}/' "$EX" > "$TMP/htbflag.md"
refuse "platform flag"      "$TMP/htbflag.md" "platform flag"
BLUE="$(sed -n 's/^pair: *//p' "$CORPUS/red/asreproast-getnpusers.md")"  # read, not hard-coded
sed "s/^- \*\*htpx:\*\* .*/- **htpx:** $BLUE/" "$EX" > "$TMP/blue.md"
refuse "blue htpx id"       "$TMP/blue.md"  "is a BLUE entry"
sed 's/^- \*\*htpx:\*\* .*/- **htpx:** no-such-entry/' "$EX" > "$TMP/unknown.md"
refuse "unknown htpx id"    "$TMP/unknown.md" "is not in the corpus"
sed 's/^- \*\*ATT&CK:\*\* .*/- **ATT\&CK:** T99/' "$EX" > "$TMP/badtech.md"
refuse "malformed technique" "$TMP/badtech.md" "malformed ATT&CK technique id"

# 6 ── an existing, different page is not clobbered without --force
printf 'hand edit\n' >> "$PAGE"
if mk "$EX" --out "$TMP/out" >/dev/null 2>&1; then bad "overwrote a changed page without --force"; else ok "changed page kept without --force"; fi
mk "$EX" --out "$TMP/out" --force >/dev/null 2>&1 && ok "--force replaces it" || bad "--force failed"

# 7 ── template ↔ parser drift: every field mkwriteup reads is still in the template
for field in Date Status "Difficulty / OS" "Cert tags" "ATT&CK" htpx; do
  grep -qF -- "- **$field:**" "$TMPL" || bad "template lost the '$field' field mkwriteup reads"
done
for sec in "TL;DR" Foothold "Lessons / technique index"; do
  grep -qxF -- "## $sec" "$TMPL" || bad "template lost required section '## $sec'"
done
ok "template still carries every field and required section"

echo
echo "mkwriteup: $pass passed, $fail failed"
[[ $fail -eq 0 ]]

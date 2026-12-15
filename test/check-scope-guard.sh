#!/usr/bin/env bash
# test/check-scope-guard.sh
# ──────────────────────────────────────────────────────────────────────────────
# SCOPE GUARD — does an out-of-scope target really stop the tool from running?
#
# Two layers, both offline (no real scanner, no network, no DNS):
#
#   1. test/test_scope_guard.py — the decision logic: scope parsing, IP/CIDR/range/
#      hostname/wildcard matching, per-tool argv handling, fail-closed paths, logging.
#   2. the SHELL wrappers, end to end: stub `nmap`/`nxc`/`nuclei`/`ffuf` binaries on
#      PATH record whether they were executed, and offensive/scopeguard/scope-guard.zsh
#      is sourced into a real zsh. A refused run must leave the stub UNRUN — the unit
#      tests can prove the verdict, only this proves the verdict stops the binary.
#
#   --unit / --shell   run one layer only
# ──────────────────────────────────────────────────────────────────────────────
# The case lines are zsh source, single-quoted ON PURPOSE so zsh (not bash) expands them.
# shellcheck disable=SC2016
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
want="${1:-all}"
fail=0

if [[ "$want" == all || "$want" == --unit ]]; then
  echo ":: scope guard — unit tests"
  unit_rc=0
  unit_out="$(python3 "$ROOT/test/test_scope_guard.py" 2>&1)" || unit_rc=$?
  if ((unit_rc)); then printf '%s\n' "$unit_out" >&2; fail=1; else printf '%s\n' "$unit_out" | tail -n 3; fi
fi

if [[ "$want" == all || "$want" == --shell ]]; then
  echo ":: scope guard — shell wrappers (zsh)"
  if ! command -v zsh >/dev/null 2>&1; then
    echo "!! zsh not installed — the wrappers are zsh; cannot test them" >&2
    exit 1
  fi
  sandbox="$(mktemp -d)"
  trap 'rm -rf "$sandbox"' EXIT
  mkdir -p "$sandbox/bin" "$sandbox/eng/scope"
  for t in nmap nxc nuclei ffuf; do
    # Each stub records its argv and any stdin it was given, so a test can tell
    # "ran" from "refused" and confirm piped targets reached the tool intact.
    cat >"$sandbox/bin/$t" <<EOF
#!/usr/bin/env bash
{ printf '%s' "$t"; printf ' %s' "\$@"; printf '\n'; } >>"$sandbox/ran"
[ -t 0 ] || cat >>"$sandbox/stdin.$t"
EOF
    chmod +x "$sandbox/bin/$t"
  done
  cat >"$sandbox/eng/scope/scope.txt" <<'EOF'
IN SCOPE   : 10.10.0.0/16 app.acme.example
OUT SCOPE  : 10.10.5.0/24
EOF

  # Each case: <expect ran|refused> <zsh command line> [stderr substring]. Runs in a
  # FRESH zsh so one case's state cannot leak into the next.
  # stdin is /dev/null so a stub's `cat` never waits on the caller's terminal or pipe.
  run_case() {
    local expect="$1" line="$2" why="${3:-}" out rc=0
    rm -f "$sandbox/ran"
    out="$(cd "$sandbox" && PATH="$sandbox/bin:$PATH" ENGAGEMENT="$sandbox/eng" \
      DOTFILES_OFFENSE="$ROOT" zsh -f -c "source '$ROOT/offensive/scopeguard/scope-guard.zsh'; $line" 2>&1 </dev/null)" || rc=$?
    local ran=refused
    [[ -s "$sandbox/ran" ]] && ran=ran
    if [[ "$ran" == "$expect" && "$out" == *"$why"* ]]; then
      printf '  ok    %-8s %s\n' "$expect" "$line"
    else
      printf '  FAIL  expected %s, got %s (rc=%s): %s\n%s\n' "$expect" "$ran" "$rc" "$line" "$out" >&2
      fail=1
    fi
  }

  run_case ran     'nmap -sV 10.10.1.5'
  run_case refused 'nmap -sV 10.10.5.5'
  run_case refused 'nmap 10.99.0.1' 'not in IN SCOPE'
  run_case ran     'nmap 10.10.0.0/16 --exclude 10.10.5.0/24'
  run_case ran     'nxc smb 10.10.1.5 -u admin -p "Pass.word"'
  run_case refused 'nxc smb 10.10.5.5 -u admin -p x'
  # ldap roast flags take an OUTPUT FILE, not a target — an in-scope run must not be
  # refused just because asrep.txt / spns.txt follow the flag (the Forest papercut).
  run_case ran     'nxc ldap 10.10.1.5 -u users.txt -p "" --asreproast asrep.txt'
  run_case ran     'nxc ldap 10.10.1.5 -u user -p x --kerberoasting spns.txt'
  # …and the output file must not let an out-of-scope DC through (still fail-closed).
  run_case refused 'nxc ldap 10.10.5.5 -u users.txt -p "" --asreproast asrep.txt'
  run_case ran     'ffuf -u http://app.acme.example/FUZZ -w /dev/null'
  run_case refused 'ffuf -u http://www.other.example/FUZZ -w /dev/null'
  run_case ran     'print "app.acme.example" | nuclei -t cves/'
  run_case refused 'print "app.acme.example\nevil.example" | nuclei -t cves/'
  # The wrappers must not fail OPEN when their own machinery is missing.
  run_case refused 'SCOPE_GUARD_PY=/nonexistent nmap 10.10.1.5' 'guard script not found'
  run_case refused 'unset ENGAGEMENT; nmap 10.10.1.5' 'no active engagement'
  run_case refused 'PATH="$PWD/bin" nmap 10.10.1.5' 'python3 is missing'
  # An alias of the same name must not shadow the guard.
  run_case refused 'alias nmap="nmap -T4"; source "$DOTFILES_OFFENSE/offensive/scopeguard/scope-guard.zsh"; nmap 10.99.0.1'
  # `command` is the documented bypass — prove it is the ONLY one we expect.
  run_case ran     'command nmap 10.99.0.1'

  # The role layer itself must load the guard — a wrapper file nobody sources guards nothing.
  wired="$(cd "$sandbox" && HOME="$sandbox" ENGAGEMENTS_DIR="$sandbox/e" \
    zsh -f -i -c "source '$ROOT/offensive/offensive.zsh'; whence -w nmap nxc ffuf nuclei scope" </dev/null 2>/dev/null || true)"
  if [[ "$(grep -c ': function$' <<<"$wired")" == 5 ]]; then
    echo "  ok    offensive.zsh wires the wrappers and \`scope\`"
  else
    echo "  FAIL  offensive.zsh did not define the guard wrappers:" >&2; echo "$wired" >&2; fail=1
  fi

  # A checkout missing the guard must still refuse, not fall through to the binary.
  broken="$sandbox/broken"; mkdir -p "$broken/offensive" && cp "$ROOT/offensive/offensive.zsh" "$broken/offensive/"
  rm -f "$sandbox/ran"
  out="$(cd "$sandbox" && PATH="$sandbox/bin:$PATH" HOME="$sandbox" ENGAGEMENTS_DIR="$sandbox/e" \
    zsh -f -i -c "source '$broken/offensive/offensive.zsh'; nmap 10.10.1.5" </dev/null 2>&1 || true)"
  if [[ ! -s "$sandbox/ran" && "$out" == *"guard is missing"* ]]; then
    echo "  ok    a checkout missing the guard refuses instead of running unguarded"
  else
    echo "  FAIL  missing guard did not refuse:" >&2; echo "$out" >&2; fail=1
  fi

  # Piped targets must reach the tool byte-for-byte after being checked.
  rm -f "$sandbox/stdin.nuclei"
  (cd "$sandbox" && PATH="$sandbox/bin:$PATH" ENGAGEMENT="$sandbox/eng" DOTFILES_OFFENSE="$ROOT" \
    zsh -f -c "source '$ROOT/offensive/scopeguard/scope-guard.zsh'; printf 'app.acme.example\n10.10.1.5\n' | nuclei -t x") >/dev/null 2>&1
  if [[ "$(cat "$sandbox/stdin.nuclei" 2>/dev/null)" == $'app.acme.example\n10.10.1.5' ]]; then
    echo "  ok    piped targets replayed intact into the tool"
  else
    echo "  FAIL  piped targets did not reach the tool intact" >&2; fail=1
  fi

  # Refusals land in the engagement's log, without the argv's secrets.
  if grep -q 'REFUSE.*nxc.*10.10.5.5' "$sandbox/eng/scope/scope-guard.log" \
     && ! grep -q 'Pass.word' "$sandbox/eng/scope/scope-guard.log"; then
    echo "  ok    refusals logged to \$ENGAGEMENT/scope/scope-guard.log (no argv secrets)"
  else
    echo "  FAIL  scope-guard.log missing a refusal, or it leaked argv" >&2; fail=1
  fi
fi

if ((fail)); then
  echo "✗ scope guard checks failed" >&2
  exit 1
fi
echo "✓ scope guard holds"

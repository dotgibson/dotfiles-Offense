#!/usr/bin/env bash
# test/check-image.sh
# ──────────────────────────────────────────────────────────────────────────────
# ATTACK BOX IMAGE — does the built image actually give an operator the layer?
#
# A green `docker build` proves the bootstraps exited 0. It does not prove the login shell
# loads the offensive stage, that the scope guard still fails closed inside the image,
# that mkreport can reach a PDF engine, or that the build-time CA was taken back out.
# This runs the image and asserts on each of those.
#
#   test/check-image.sh <image> [slim|full]     (flavor defaults to the image's $ATTACKBOX)
#
# Offline once the image is local: every check runs with --network none.
# Engine: $ATTACKBOX_ENGINE, else docker, else podman.
# ──────────────────────────────────────────────────────────────────────────────
# The zsh snippets below are single-quoted ON PURPOSE: zsh inside the container expands them.
# shellcheck disable=SC2016
set -euo pipefail

img="${1:?usage: test/check-image.sh <image> [slim|full]}"
engine="${ATTACKBOX_ENGINE:-$(command -v docker || command -v podman || true)}"
[[ -n "$engine" ]] || {
  echo "!! neither docker nor podman found" >&2
  exit 1
}

pass=0 fail=0
ok() {
  printf '  ✓ %s\n' "$1"
  pass=$((pass + 1))
}
bad() {
  printf '  ✗ %s\n' "$1" >&2
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/      /' >&2
  fail=$((fail + 1))
}

# run <cmd…> — inside the image, as the image's default user, no network, no tmux autostart.
run() {
  "$engine" run --rm --network none -e ATTACKBOX_QUIET=1 -e DOTFILES_NO_AUTOTMUX=1 \
    --entrypoint /usr/local/bin/attackbox-entry "$img" "$@"
}
# zrun '<zsh>' — the same, in a LOGIN + INTERACTIVE zsh, which is what an operator gets.
zrun() { run zsh -lic "$1"; }

# check <description> <expected-substring|""> <cmd…> — exit 0 required; output must
# contain the substring when one is given.
check() {
  local what="$1" want="$2" out rc=0
  shift 2
  out="$("$@" 2>&1)" || rc=$?
  if ((rc)); then
    bad "$what (exit $rc)" "$out"
  elif [[ -n "$want" && "$out" != *"$want"* ]]; then
    bad "$what (missing: $want)" "$out"
  else
    ok "$what"
  fi
}

flavor="${2:-$("$engine" run --rm --entrypoint /bin/sh "$img" -c 'printf %s "$ATTACKBOX"')}"
echo ":: attack box image — $img ($flavor)"

# ── identity ───────────────────────────────────────────────────────────────────
check "runs as the unprivileged operator, not root" "op" run id -un
check "operator has passwordless sudo" "" run sudo -n true
check "login shell is zsh" "/usr/bin/zsh" run sh -c 'getent passwd "$(id -un)" | cut -d: -f7'
check "release stamp present" "(" run cat /etc/attackbox-release

# ── the shell the layers promise ────────────────────────────────────────────────
check "interactive zsh starts with no errors on stderr" "READY" \
  sh -c "out=\$(\"$engine\" run --rm --network none -e DOTFILES_NO_AUTOTMUX=1 -e ATTACKBOX_QUIET=1 '$img' zsh -lic 'print READY' 2>&1 >/dev/null); [ -z \"\$out\" ] && echo READY || { echo \"\$out\"; exit 1; }"
check "offensive stage linked at band 85" "85-offensive.zsh" \
  run sh -c 'ls "${XDG_CONFIG_HOME:-$HOME/.config}/zsh/"'
check "role-layer commands defined" "mkreport" \
  zrun 'for f in htp ipp xdev evade htpx scope mkengagement eng note lhost ttyup hethttp mkreport; do
          (( $+functions[$f] || $+aliases[$f] || $+commands[$f] )) || { print -u2 "missing: $f"; exit 1; }
        done; print mkreport'
check "field references linked into ~" "" \
  run sh -c 'for r in hacktheplanet exploitdev evasion ippsec companion; do [ -e "$HOME/$r" ] || { echo "missing ~/$r"; exit 1; }; done'
check "~/engagements exists and is writable" "" run sh -c 'touch "$HOME/engagements/.w" && rm "$HOME/engagements/.w"'

check "every pinned zsh plugin is installed (deferred ones too)" "PLUGINS_OK" \
  zrun '(( ${#ZPLUGIN_PINS} )) || exit 1; local k; for k in ${(k)ZPLUGIN_PINS}; do
          [[ -d $ZPLUGINDIR/${k#*/} ]] || { print -u2 "missing: $k"; exit 1; }; done; print PLUGINS_OK'
check "user bin dirs on PATH without a login shell (attackbox -- <cmd>)" "" \
  run sh -c 'case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "PATH=$PATH"; exit 1 ;; esac'
check "no engagement data or keys copied into the image" "" \
  run sh -c 'hits=$(find /opt/dotgibson -not -path "*/reporting/example/*" \( -name "*.ovpn" -o -name "*.key" \
    -o -name "*.pem" -o -name ".env" -o -name "*.kdbx" -o -name "*.pcap" -o -name loot -o -name creds \) 2>/dev/null)
    [ -z "$hits" ] || { echo "$hits"; exit 1; }'
check "nvim plugins pre-restored (works offline)" "" \
  run sh -c '! command -v nvim >/dev/null || [ -n "$(ls -A "$HOME/.local/share/nvim/lazy" 2>/dev/null)" ]'

# ── the role layer's own gates, run INSIDE the image ────────────────────────────
# These are the repo's existing tests; running them here proves the image carries every
# runtime they need (python3, zsh, pandoc, a PDF engine), not just the files.
check "scope guard gate (unit + shell wrappers)" "" run /opt/dotgibson/dotfiles-Offense/test/check-scope-guard.sh
check "report pipeline gate (HTML + PDF)" "" run /opt/dotgibson/dotfiles-Offense/test/check-report.sh
check "a PDF engine is on PATH for mkreport" "" run sh -c 'command -v weasyprint || command -v wkhtmltopdf || command -v typst'

# The live wrapper against the REAL nmap in the image: an out-of-scope target must be
# refused before nmap runs. --network none means a fail-open would also fail to scan,
# so assert on the guard's own refusal and exit code, not on "no packets".
check "scope guard refuses an out-of-scope nmap target (fails closed)" "REFUSED_OK" \
  zrun 'mkdir -p /tmp/eng/scope && print "IN SCOPE   : 10.10.0.0/16" > /tmp/eng/scope/scope.txt
        export ENGAGEMENT=/tmp/eng
        if nmap -sn 8.8.8.8 >/tmp/out 2>&1; then cat /tmp/out; exit 1; fi
        grep -qi "scope" /tmp/out && print REFUSED_OK || { cat /tmp/out; exit 1; }'
check "scope guard refuses when no engagement is active" "REFUSED_OK" \
  zrun 'unset ENGAGEMENT SCOPE_FILE; if nmap -sn 10.10.0.1 >/tmp/out 2>&1; then cat /tmp/out; exit 1; fi; print REFUSED_OK'

# ── workstation kit ─────────────────────────────────────────────────────────────
# nvim is in the list only on Kali: dotfiles-Debian installs it `# only:kali`, and this
# script also runs against the Ubuntu stand-in base used to test the plumbing.
kit=(openvpn wg nmap ncat socat proxychains4 dig pandoc python3 pipx tmux fzf rg git)
[[ "$("$engine" run --rm --entrypoint /bin/sh "$img" -c '. /etc/os-release; echo $ID')" == kali ]] && kit+=(nvim)
for b in "${kit[@]}"; do
  check "slim tool: $b" "" run sh -c "command -v $b"
done

# ── the build CA must not ship ──────────────────────────────────────────────────
check "no build-time CA left in the trust store" "" \
  run sh -c '! ls /usr/local/share/ca-certificates/attackbox-build 2>/dev/null | grep -q . && [ ! -e /etc/apt/apt.conf.d/99attackbox-build-ca ]'

# ── full: the tools the role layer calls by bare name (install/tools.lst) ─────────
if [[ "$flavor" == full ]]; then
  # The subset offensive.zsh and its aliases invoke. A miss here is a broken helper, not
  # a missing nice-to-have; the full roster is bootstrap.sh's probe, printed below.
  for b in nxc responder evil-winrm certipy-ad impacket-secretsdump bloodhound-ce-python \
    nuclei httpx-toolkit katana ffuf feroxbuster gobuster msfconsole searchsploit \
    hashcat john roadrecon roadtx; do
    check "full tool: $b" "" zrun "whence -p $b"
  done
  # ROADtools comes from pipx into ~/.local/bin, the one place a non-login run could miss.
  check "full: pipx tools reachable without a login shell" "" run sh -c 'command -v roadrecon && command -v roadtx'

  echo ":: bootstrap probe (informational)"
  run /opt/dotgibson/dotfiles-Offense/bootstrap.sh --dry-run 2>&1 | grep -E 'missing|present|✓|⚠' | tail -n 20 || true
fi

echo ":: $pass passed, $fail failed"
((fail == 0))

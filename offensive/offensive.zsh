# dotfiles-Offense/offensive/offensive.zsh
# ──────────────────────────────────────────────────────────────────────────────
# The OFFENSIVE role layer. Linked as ~/.config/zsh/85-offensive.zsh, so the loader
# picks it up in the role band (85-94) — after your OS-native layer, before host-local:
#   tools → aliases → functions → fzf → bindings → plugins → op → os → OFFENSIVE → local
#
# This is a ROLE layer: it stacks on whatever OS-native layer the box already runs
# (dotfiles-Debian covers Kali). It owns no package manager, no clipboard, no paths.
#
# Same discipline as Core: every alias/function touching an optional tool is
# GUARDED by a HAVE_* flag, so this file is inert on a box where the tool isn't
# installed instead of erroring on shell start. Nothing here is target-specific
# — it's tool ergonomics + engagement scaffolding only.
#
# ⚠ SCOPE: every tool below is for AUTHORIZED engagements with written ROE only.
#   `mkengagement` seeds a scope.txt FIRST for exactly this reason.
#
# Engagement DATA never lives in this repo — it lives in $ENGAGEMENTS_DIR
# (default ~/engagements), which the repo .gitignore also blocks as a backstop.
# ──────────────────────────────────────────────────────────────────────────────

# Interactive shells only — scripts get raw POSIX (mirrors Core's 00-tools.zsh).
[[ $- == *i* ]] || return 0

_have() { command -v "$1" >/dev/null 2>&1; }

# ── Detection: HAVE_* flags for the offensive stack ───────────────────────────
# Network / AD
_have nxc          && HAVE_NXC=1            # NetExec — CrackMapExec's successor
_have nmap         && HAVE_NMAP=1
_have responder    && HAVE_RESPONDER=1
_have evil-winrm   && HAVE_EVILWINRM=1
_have certipy-ad   && HAVE_CERTIPY=1        # AD CS abuse (ESC1–ESC17: ESC13/15/16 in v5.0, ESC17 in v5.1.0)
# Impacket ships ~60 scripts; probe one canonical entrypoint.
_have impacket-secretsdump && HAVE_IMPACKET=1
# BloodHound CE collectors (python collector is the cross-platform one). The CE binary is
# `bloodhound-ce-python`; the LEGACY (≤4.3.1) collector installs as `bloodhound-python` and
# its zips don't ingest into CE. Two packages, two paths, no compatibility symlink — so probe
# the CE name, never the legacy one.
_have bloodhound-ce-python && HAVE_BHPY=1
# Web / recon (ProjectDiscovery + classics)
_have nuclei       && HAVE_NUCLEI=1
# Kali packages ProjectDiscovery's httpx as `httpx-toolkit` so it can't collide with
# python3-httpx's `/usr/bin/httpx` — probe the real binary, not the shared name.
_have httpx-toolkit && HAVE_HTTPX=1
_have katana       && HAVE_KATANA=1
_have bbot         && HAVE_BBOT=1
_have ffuf         && HAVE_FFUF=1
_have feroxbuster  && HAVE_FEROX=1
_have gobuster     && HAVE_GOBUSTER=1
_have amass        && HAVE_AMASS=1
# C2 / emulation
_have sliver-client && HAVE_SLIVER=1
_have sliver-server && HAVE_SLIVERSRV=1     # c2up sliver — the headless team server
_have adaptixserver && HAVE_ADAPTIX=1       # c2up adaptix — AdaptixC2 team server
_have msfconsole    && HAVE_MSF=1
# VPN — lab/engagement connectivity (HTB/PG push an OpenVPN profile). WireGuard's
# wg-quick is the other backend, but the lab helpers drive openvpn, so that's the probe.
_have openvpn      && HAVE_OPENVPN=1
# No HAVE_CALDERA probe — but NOT because the binary is missing: the kali package does
# install /usr/bin/caldera, so `_have caldera` would fire fine. The reason is
# install/tools.lst's actual membership rule: a tool earns a probe only when THIS file
# probes or invokes it by bare name, and nothing here does. (The old note claimed Caldera
# ships no `caldera` binary and pointed at an UPSTREAM/docker manifest entry; both were
# wrong, and the manifest now carries it as a plain apt line.)
# Cracking
_have hashcat      && HAVE_HASHCAT=1
_have john         && HAVE_JOHN=1
# Binary / file inspection
_have hexyl        && HAVE_HEXYL=1          # hex viewer — own command, no alias (shadows
                                            # nothing classic), and nothing below guards on
                                            # HAVE_HEXYL either: the PROBE is the point. It
                                            # is what earns hexyl a line in
                                            # install/tools.lst ("a command this file probes
                                            # with HAVE_* or invokes by bare name"), so
                                            # bootstrap reports on a box that lacks it.
                                            # Core reached the same shape from the other
                                            # side: its unaliased tools carry no flag at all
                                            # since dotfiles-core#694 — just a `_have` into
                                            # the _CORE_PROBED ledger. Don't compare to a
                                            # named Core flag here; there is no longer one
                                            # to name.
                                            # Kali-only by decision: dotfiles-core#395.

# Delivery / plumbing deps that aren't offensive tools but that helpers here need.
# python3 backs hethttp's `python3 -m http.server` — the one dependency in this file
# that was invoked with no HAVE_* guard at all.
_have python3      && HAVE_PYTHON3=1

# ── This checkout ─────────────────────────────────────────────────────────────
# `${0:A}` resolves the symlink ~/.config/zsh/85-offensive.zsh back to
# <repo>/offensive/offensive.zsh, so :h:h is the repo root — correct wherever it is
# cloned, unlike a hardcoded ~/dotfiles-Offense.
#
# The alias is `offsync`, NOT `dotsync`: dotsync belongs to the OS-native layer (band
# 80 sets it to that repo). This file loads at band 85, so reusing the name would
# silently shadow it and a `dotsync` after installing this layer would stop going where
# it went yesterday. Two checkouts, two verbs.
DOTFILES_OFFENSE="${${0:A}:h:h}"
[[ -d "$DOTFILES_OFFENSE" ]] || DOTFILES_OFFENSE="$HOME/dotfiles-Offense"   # last-resort fallback
export DOTFILES_OFFENSE
alias offsync='cd "$DOTFILES_OFFENSE"'

# ── Engagement workspace root (OUTSIDE the repo — keep it that way) ───────────
: "${ENGAGEMENTS_DIR:=$HOME/engagements}"
# Practice-box workspaces (HTB/PG/CTF, cert prep) live in their OWN root so client
# engagement data and lab notes never share a tree — a lab is authorized against ONE
# target under a platform's terms, an engagement against a client's ROE, and conflating
# the two is how a stray `note` lands practice chatter in client loot (or worse). Both
# feed the same $ENGAGEMENT machinery (scope guard, note, nmapsweep, mkreport); the split
# is where they're stored, not how they're driven. ~/labs is also .gitignored by the repo.
: "${LABS_DIR:=$HOME/labs}"
: "${SECLISTS_DIR:=/usr/share/seclists}"          # Kali default install path
: "${WORDLISTS_DIR:=/usr/share/wordlists}"
# VPN profile dir the lab launcher reads (HTB/PG .ovpn). Shared default with the
# attackbox launcher's ATTACKBOX_VPN so the same folder works bare-metal and in a box.
: "${ATTACKBOX_VPN:=${XDG_CONFIG_HOME:-$HOME/.config}/attackbox/vpn}"
export ENGAGEMENTS_DIR LABS_DIR SECLISTS_DIR WORDLISTS_DIR ATTACKBOX_VPN

# _eng_writeroot — resolve the directory an engagement-data helper may write to,
# or REFUSE. Prints the root on stdout; on refusal explains why on stderr and
# returns 1.
#
# Why this exists: note/logshell/bhce all used to fall back to `$PWD` with no
# check, so running `note "creds: svc_sql / …"` from inside a checkout wrote
# client data into a file in that repo. .gitignore cannot save you there — the
# file may already be tracked — so the fallback itself is the bug.
#
# The rule: $ENGAGEMENT (set by mkengagement/eng) always wins. With it unset, a
# $PWD inside ANY git work tree is refused; outside one, $PWD is still fine — a
# scratch dir is a legitimate place to work. If you genuinely mean to write into
# a repo, say so out loud: ENGAGEMENT="$PWD" note "…".
#
# No `git` on the box means no work tree to protect, so a failing probe falling
# through to the $PWD branch is correct — no HAVE_GIT guard needed (and `_have`
# is unfunction'd at the end of this file anyway).
_eng_writeroot() {
  emulate -L zsh
  if [[ -n "${ENGAGEMENT:-}" ]]; then
    [[ -d "$ENGAGEMENT" ]] || {
      print -ru2 -- "\$ENGAGEMENT is set but not a directory: $ENGAGEMENT"
      return 1
    }
    print -r -- "$ENGAGEMENT"
    return 0
  fi
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    print -ru2 -- "refusing to write engagement data inside a git repo ($(git rev-parse --show-toplevel 2>/dev/null))."
    print -ru2 -- "  run \`mkengagement <name>\` or \`eng\` first, or override: ENGAGEMENT=\"\$PWD\" <cmd>"
    return 1
  fi
  print -r -- "$PWD"
}

# ── Scope guard ───────────────────────────────────────────────────────────────
# scope.txt used to be written FIRST and then never read. This makes it a gate:
# nmap/masscan/nxc/ffuf/feroxbuster/gobuster/nuclei/httpx-toolkit/katana become
# functions that refuse any target outside $ENGAGEMENT/scope/scope.txt — fail
# closed, logged to scope/scope-guard.log. `scope` shows/tests the scope;
# `command nmap …` is the visible bypass. See offensive/scopeguard/.
if [[ -r "$DOTFILES_OFFENSE/offensive/scopeguard/scope-guard.zsh" ]]; then
  source "$DOTFILES_OFFENSE/offensive/scopeguard/scope-guard.zsh"
else
  # Fail closed even here: a missing guard must not leave the scanners callable
  # unchecked. Each one refuses until the checkout is repaired; `command <tool>`
  # remains the same visible bypass it always is.
  print -ru2 -- "offensive: scope guard not found under $DOTFILES_OFFENSE — scanners will REFUSE"
  () {
    local t
    local -a tools=(${SCOPE_GUARD_TOOLS[@]})   # unquoted: an unset array must yield ()
    (( ${#tools} )) || tools=(nmap masscan nxc netexec ffuf feroxbuster gobuster nuclei httpx-toolkit katana)
    for t in "${tools[@]}"; do
      (( ${+aliases[$t]} )) && unalias "$t"
      functions[$t]="print -ru2 -- 'scope-guard: REFUSED $t — the guard is missing from this checkout (offensive/scopeguard/)'; return 1"
    done
  }
fi

# ── Tool ergonomics (guarded) ─────────────────────────────────────────────────
[[ -n ${HAVE_NXC:-}    ]] && alias smb='nxc smb' && alias ldap='nxc ldap' && alias winrm='nxc winrm'
[[ -n ${HAVE_MSF:-}    ]] && alias msf='msfconsole -q'
[[ -n ${HAVE_SLIVER:-} ]] && alias sliver='sliver-client'

# ── C2 quick-start: c2up / c2down ─────────────────────────────────────────────
# Stand up (or tear down) a C2 team server IN THE ACTIVE ENGAGEMENT, logged, with a
# PID file, so the server and its artifacts live with the engagement and never in a
# repo. Listener profiles are seeded from the repo's templates/c2/ into the engagement
# on first use — fill the <SLOTS>, then load them in the client. See ~/c2 for the
# altitude (listener/profile choices, OPSEC) and the paired detections.
#
# NOT scope-guarded: a listener binds YOUR interface and takes no target. Authorized
# engagements with written ROE only. Needs an active engagement ($ENGAGEMENT, from
# mkengagement/eng/mklab) — the server's data must land there, not in $PWD.
#
#   c2up [sliver|adaptix]        # default: whichever team server is installed
#   c2down [sliver|adaptix|all]  # default: all this engagement started
_c2_seed() {   # _c2_seed <template-file> <dest-dir> — copy a profile if not already there
  emulate -L zsh
  local src="$DOTFILES_OFFENSE/offensive/templates/c2/$1" dst="$2/$1"
  [[ -f "$dst" ]] && return 0
  [[ -f "$src" ]] || return 0
  cp "$src" "$dst" && print -ru2 -- ":: seeded profile → $dst  (fill the <SLOTS>)"
}
_c2_start() { # _c2_start <fw> <dir> <log-prefix> <cmd...> — background, PID-file, idempotent
  emulate -L zsh
  local fw="$1" dir="$2"; shift 2
  local pid="$dir/teamserver.pid"
  if [[ -f "$pid" ]] && kill -0 "$(<"$pid")" 2>/dev/null; then
    echo ":: $fw team server already up (pid $(<"$pid"))"; return 0
  fi
  local log="$dir/teamserver-$(date +%Y%m%d-%H%M%S).log"
  local host; host=$(lhost 2>/dev/null) || host='<no tun/LAN IP — set the callback by hand>'
  echo ":: $fw team server → $log   (callback host: $host)"
  "$@" >"$log" 2>&1 &!
  echo $! >"$pid"
}
c2up() {
  emulate -L zsh
  local root; root=$(_eng_writeroot) || return 1
  local fw="${1:-}"
  if [[ -z "$fw" ]]; then
    if [[ -n ${HAVE_SLIVERSRV:-} ]]; then fw=sliver
    elif [[ -n ${HAVE_ADAPTIX:-} ]]; then fw=adaptix
    fi
  fi
  case "$fw" in
    sliver)
      [[ -n ${HAVE_SLIVERSRV:-} ]] || { echo "sliver-server not installed (apt: sliver)" >&2; return 1; }
      local d="$root/c2/sliver"; mkdir -p "$d"
      _c2_seed sliver-listeners.sliver "$d"
      _c2_start sliver "$d" sliver-server daemon
      echo ":: connect with  sliver   then load the listeners in $d/sliver-listeners.sliver"
      ;;
    adaptix)
      [[ -n ${HAVE_ADAPTIX:-} ]] || { echo "adaptixserver not installed (build from github.com/Adaptix-Framework/AdaptixC2)" >&2; return 1; }
      local d="$root/c2/adaptix"; mkdir -p "$d"
      _c2_seed adaptix-profile.json "$d"
      _c2_seed adaptix-listener-http.json "$d"
      _c2_seed adaptix-listener-smb.json "$d"
      _c2_start adaptix "$d" adaptixserver -profile "$d/adaptix-profile.json"
      echo ":: connect with the AdaptixClient; load the HTTP/SMB listener profiles in $d"
      ;;
    *)
      echo "usage: c2up [sliver|adaptix]   (no C2 team server found on PATH)" >&2; return 1 ;;
  esac
}
c2down() {
  emulate -L zsh
  local root; root=$(_eng_writeroot) || return 1
  local want="${1:-all}" fw stopped=0
  for fw in sliver adaptix; do
    [[ "$want" == all || "$want" == "$fw" ]] || continue
    local pid="$root/c2/$fw/teamserver.pid"
    [[ -f "$pid" ]] || continue
    local p; p=$(<"$pid")
    if kill -0 "$p" 2>/dev/null; then
      kill "$p" 2>/dev/null && echo ":: stopped $fw team server (pid $p)" && stopped=1
    fi
    rm -f "$pid"
  done
  (( stopped )) || echo ":: no running C2 team server for '$want' in this engagement"
}

# Quick stand-up of a delivery web server in the CURRENT dir. Binds ALL interfaces
# (0.0.0.0) on purpose — a target has to reach it over your VPN/tun — so it advertises the
# REACHABLE callback URL (via lhost) instead of a bare `:8000` you'd have to resolve by hand.
# Optional port arg (default 8000).
hethttp() {
  emulate -L zsh
  local port="${1:-8000}" addr
  # Validate the port before advertising a URL (mirrors Core's `serve`): a bad value
  # should fail in the tool's voice on stderr, not print "serving …" then let
  # http.server crash. `<->` is zsh's non-negative-integer glob.
  if [[ "$port" != <-> ]] || ((port < 1 || port > 65535)); then
    echo "usage: hethttp [port]   (port must be 1-65535; default 8000)" >&2
    return 1
  fi
  [[ -n ${HAVE_PYTHON3:-} ]] || { echo "hethttp needs python3 (http.server)" >&2; return 1; }
  # Serving $PWD on 0.0.0.0 is the whole point, which makes WHERE you run it the
  # entire security boundary. Inside a git work tree that is almost always a mistake
  # — publishing a source checkout (this repo included, .git and all) to every
  # interface. Refuse, the same way the engagement-data helpers do.
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    print -ru2 -- "refusing to serve a git repo on 0.0.0.0 ($(git rev-parse --show-toplevel 2>/dev/null))."
    print -ru2 -- "  cd to a delivery dir first (e.g. \$ENGAGEMENT/web), or override: HETHTTP_FORCE=1 hethttp"
    [[ -n "${HETHTTP_FORCE:-}" ]] || return 1
    print -ru2 -- "  HETHTTP_FORCE set — serving anyway."
  fi
  addr=$(lhost 2>/dev/null)
  if [[ -n "$addr" ]]; then
    echo "serving $(pwd) on http://${addr}:${port}/  (bound 0.0.0.0 — reachable on every interface)"
  else
    echo "serving $(pwd) on 0.0.0.0:${port}  (no tun/LAN IP found; reachable on every interface)"
  fi
  python3 -m http.server "$port"
}
# SecLists fast-path: jump to the wordlist tree with your fzf preview stack.
[[ -d "$SECLISTS_DIR" ]] && alias seclists='cd "$SECLISTS_DIR"'
# ── the vim-folded field references (htp / xdev / evade / ipp / ad / c2 / cloud) ──
# _ref_open <path> [-w] — open one of the seven references. READ-ONLY BY DEFAULT.
#
# Each ~/<name> is a symlink to a file TRACKED in this public repo, so an errant
# `:w` commits whatever is in the buffer — and hacktheplanet's own "target fill"
# recipe used to say to :%s the real client IP/hostname/domain straight into it.
# That is one keystroke from publishing engagement data, and .gitignore cannot
# help with an already-tracked file. Opening -R makes editing a deliberate act:
#
#   htp        read-only (the daily path)
#   htp -w     open for writing — for fixing a command or adding a section
#
# $EDITOR is word-split with (z) so a multi-word value (`code --wait`) resolves to
# its real binary rather than being treated as one long filename.
_ref_open() {
  emulate -L zsh
  local f="$1"; shift
  local -a ed=("${(z)${EDITOR:-nvim}}")
  if [[ "${1:-}" == (-w|--write) ]]; then
    "${ed[@]}" "$f"
    return
  fi
  case "${ed[1]:t}" in
    # nvim gets the handbook view (offensive/nvim/handbook.lua): F2 section, F3 all
    # sections, F4 hide/show the prose. vim keeps the file's own marker modeline.
    nvim)
      if [[ -r "$DOTFILES_OFFENSE/offensive/nvim/handbook.lua" ]]; then
        "${ed[@]}" -R -c "luafile $DOTFILES_OFFENSE/offensive/nvim/handbook.lua" "$f"
      else
        "${ed[@]}" -R "$f"
      fi
      ;;
    vim | vi | view) "${ed[@]}" -R "$f" ;;
    *)
      print -ru2 -- "note: \$EDITOR (${ed[*]}) has no known read-only flag — $f is TRACKED, do not save target data into it"
      "${ed[@]}" "$f"
      ;;
  esac
}
# The CTF/HTB command cheatsheet (folds by service — `za` toggles a fold).
[[ -f "$HOME/hacktheplanet" ]] && htp()   { _ref_open "$HOME/hacktheplanet" "$@" }
# Companion field references (same fold UX): exploit-dev and defense-evasion.
[[ -f "$HOME/exploitdev" ]]    && xdev()  { _ref_open "$HOME/exploitdev" "$@" }
[[ -f "$HOME/evasion" ]]       && evade() { _ref_open "$HOME/evasion" "$@" }
# The IppSec method — workflow habits + signature moves (the altitude above the
# command refs: the recon loop, shell stabilization, the scripted pseudo-shell).
[[ -f "$HOME/ippsec" ]]        && ipp()   { _ref_open "$HOME/ippsec" "$@" }
# Active Directory & Entra ID attack paths — the on-prem-to-cloud altitude (ADCS ESCs,
# Kerberos/delegation, ACL abuse, NTLM relay, trusts, Entra token/PRT abuse). Same fold UX.
[[ -f "$HOME/ad" ]]            && ad()    { _ref_open "$HOME/ad" "$@" }
# The C2 quick-start pack — Sliver + AdaptixC2 listener profiles + OPSEC altitude
# for the c2up/c2down helpers above. Same fold UX; cross-links the paired htpx C2 entries.
[[ -f "$HOME/c2" ]]            && c2()    { _ref_open "$HOME/c2" "$@" }
# Cloud attack paths — AWS IAM privesc + Pacu, Azure/Entra tokens + AzureHound, the ARM
# resource plane, and the cloud-detection truths. Same fold UX; cross-links the htpx cloud pairs.
[[ -f "$HOME/cloud" ]]         && cloud() { _ref_open "$HOME/cloud" "$@" }
# The structured companion (the experimental sibling of the flat refs above):
# fuzzy-pick an attack, preview it beside its paired blue detection, fill the
# {{slots}} from $RHOST/$LHOST/... and copy. A function so args pass through and
# $0 stays the real script path (htpx re-execs itself for the fzf preview).
[[ -x "$HOME/companion/htpx" ]] && htpx() { "$HOME/companion/htpx" "$@"; }

# The deliverable: turn $ENGAGEMENT/report/*.md (copies of templates/finding.md) into
# a report — Markdown, self-contained HTML, PDF and an ATT&CK Navigator layer — under
# report/build/. A finding's `htpx:` field pulls its ATT&CK ids and paired detection
# from the companion. `mkreport --check` validates without writing; see
# offensive/reporting/README.md. Reads the active engagement unless given a path.
[[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/offensive/reporting/mkreport.py" ]] &&
  mkreport() { python3 "${XDG_CONFIG_HOME:-$HOME/.config}/offensive/reporting/mkreport.py" "$@"; }

# The practice-box twin: turn a finished lab's writeup.md into a dotfiles-web page under
# $DOTFILES_WEB/src/content/writeups/, structured by its `htpx:` ids. Refuses a box whose
# Status is not retired/own-lab, an unfilled template, or anything that looks like a flag
# or hash. Usage: writeup [box|dir] [--check|--stdout|--force]  (default: the active lab).
# $DOTFILES_WEB falls back to ~/code/dotgibson/dotfiles-web when that checkout exists.
if [[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/offensive/reporting/mkwriteup.py" ]]; then
  writeup() {
    emulate -L zsh
    local src="${ENGAGEMENT:-}" slug
    if [[ -n "${1:-}" && "$1" != -* ]]; then
      slug=$(echo "$1" | tr '[:upper:] ' '[:lower:]_' | tr -cd '[:alnum:]_-')
      if [[ -d "$1" || -f "$1" ]]; then src="$1"; else src="$LABS_DIR/$slug"; fi
      shift
    fi
    [[ -n "$src" ]] || { echo "writeup: no lab — pass a box name or run mklab/labs first" >&2; return 1; }
    local web="${DOTFILES_WEB:-}"
    [[ -z "$web" && -d "$HOME/code/dotgibson/dotfiles-web" ]] && web="$HOME/code/dotgibson/dotfiles-web"
    DOTFILES_WEB="$web" python3 "${XDG_CONFIG_HOME:-$HOME/.config}/offensive/reporting/mkwriteup.py" "$src" "$@"
  }
fi

# ── nmap: a sane default sweep that writes all-formats output into the cwd ────
# Usage: nmapsweep <target/CIDR>   → ./nmap/<target>.{nmap,gnmap,xml}
# Intentionally conservative defaults; tune per engagement & ROE.
# Output stays CWD-relative (that's the documented contract, and mkengagement/eng/cde
# already leave you in the engagement root) — _eng_writeroot is called purely as a
# GATE here, so a sweep can't drop scanner output into a checkout.
nmapsweep() {
  emulate -L zsh
  [[ -z "$1" ]] && { echo "Usage: nmapsweep <target|CIDR>" >&2; return 1; }
  [[ -n ${HAVE_NMAP:-} ]] || { echo "nmap not installed" >&2; return 1; }
  _eng_writeroot >/dev/null || return 1
  local out="nmap"; mkdir -p "$out"
  local stamp; stamp=$(echo "$1" | tr '/:' '__')
  nmap -sCV -T4 -oA "$out/$stamp" "$1"
}

# ── NetExec → BloodHound CE collection wrapper ────────────────────────────────
# Thin convenience around the documented one-liner; drops the zip into the
# current engagement's loot/ dir so it's ready to drag into BloodHound CE.
# NOTE: nxc writes its --bloodhound zip to ~/.nxc/logs/ regardless of cwd, so the
# wrapper RELOCATES this run's zip into loot/ after the fact and prints where it
# really landed — a plain `cd loot` does not redirect it.
#
# Usage: bhce <dc-ip> <user> <pass|:NThash|op://vault/item/field> [domain]
#
# CREDENTIAL HANDLING. A password on argv is visible to every process on the box via
# `ps`, and zsh writes the whole line to $HISTFILE. Three ways out, best first:
#
#   1. op://…  — pass a 1Password secret reference and it is resolved HERE, in this
#      shell, via Core's `opsecret` (core/zsh/50-op.zsh). Nothing sensitive is ever
#      typed, stored in history, or visible in argv. bootstrap.sh installs `op`.
#        bhce 10.10.10.5 svc_sql op://Engagements/ACME-DA/password
#   2. `-`     — read the secret from a prompt with echo off.
#   3. literal — still supported, but prefix the command with a SPACE so
#      HIST_IGNORE_SPACE keeps it out of history. It remains visible in `ps`.
bhce() {
  emulate -L zsh
  [[ -n ${HAVE_NXC:-} ]] || { echo "NetExec (nxc) not installed" >&2; return 1; }
  if [[ $# -lt 3 ]]; then
    echo "Usage: bhce <dc-ip> <user> <pass|:NThash|op://path|-> [domain]" >&2
    echo "  collects All methods via LDAP and zips for BloodHound CE ingest" >&2
    echo "  op:// resolves via 1Password; '-' prompts (echo off) — both keep it off argv" >&2
    return 1
  fi
  local dc="$1" user="$2" secret="$3" dom="${4:-}"

  # Resolve the secret BEFORE it reaches the nxc argv.
  case "$secret" in
    op://*)
      (( $+functions[opsecret] )) || {
        echo "bhce: op:// given but opsecret is unavailable (is the 1Password CLI installed?)" >&2
        return 1
      }
      # Strip the scheme: opsecret re-adds it (`op read "op://$1"`).
      secret="$(opsecret "${secret#op://}")" || {
        echo "bhce: could not read that 1Password secret reference" >&2
        return 1
      }
      [[ -n "$secret" ]] || { echo "bhce: 1Password returned an empty secret" >&2; return 1; }
      ;;
    -)
      printf 'password (or :NThash) for %s: ' "$user" >&2
      read -rs secret; printf '\n' >&2
      [[ -n "$secret" ]] || { echo "bhce: no secret entered" >&2; return 1; }
      ;;
  esac

  local root; root=$(_eng_writeroot) || return 1
  local loot="$root/loot/bloodhound"; mkdir -p "$loot"
  local creds=(-u "$user" -p "$secret")
  # `:hash` form → pass-the-hash via -H instead of -p
  [[ "$secret" == :* ]] && creds=(-u "$user" -H "${secret#:}")
  local dflag=(); [[ -n "$dom" ]] && dflag=(-d "$dom")
  # nxc writes the zip to ~/.nxc/logs/, not cwd — snapshot that dir, then move the
  # new zip(s) into loot/ so the "→ loot" promise is actually true.
  local nxclog="${HOME}/.nxc/logs"
  local -a pre post new
  pre=( "$nxclog"/*_bloodhound.zip(N) )
  echo ":: nxc ldap $dc --bloodhound --collection All"
  ( cd "$loot" && nxc ldap "$dc" "${creds[@]}" "${dflag[@]}" \
      --bloodhound --collection All --dns-server "$dc" )
  local rc=$?
  post=( "$nxclog"/*_bloodhound.zip(N) )
  new=( ${post:|pre} )
  if (( ${#new} )); then
    mv -- "${new[@]}" "$loot"/ 2>/dev/null
    echo ":: collected → $loot  (${(j:, :)new:t})"
  elif [[ -n "$(print -rn -- "$loot"/*_bloodhound.zip(N))" ]]; then
    echo ":: collected → $loot"
  else
    echo "bhce: nxc produced no bloodhound zip — check the output above (nxc logs: $nxclog)" >&2
  fi
  return $rc
}

# ── Engagement scaffolding ────────────────────────────────────────────────────
# mkengagement <name> — create a dated, structured engagement workspace and cd
# into it. Sets $ENGAGEMENT for the session so other helpers (bhce) target it.
# Layout follows a recon→loot→report flow; scope.txt is created FIRST and opened
# so the rules of engagement are written down before any tool runs.
mkengagement() {
  emulate -L zsh
  [[ -z "$1" ]] && { echo "Usage: mkengagement <client-or-codename>" >&2; return 1; }
  local name slug root
  slug=$(echo "$1" | tr '[:upper:] ' '[:lower:]_' | tr -cd '[:alnum:]_-')
  name="$(date +%Y%m%d)-${slug}"
  root="$ENGAGEMENTS_DIR/$name"
  if [[ -d "$root" ]]; then
    echo "Engagement already exists: $root"; cd "$root" || return 1; export ENGAGEMENT="$root"; return 0
  fi
  mkdir -p "$root"/{scope,recon,scans,loot/{creds,bloodhound,hashes},web,screenshots,exploit,report}
  cat > "$root/scope/scope.txt" <<EOF
ENGAGEMENT : $name
CREATED    : $(date -Iseconds)
CLIENT     :
AUTH REF   :          # contract / ROE / authorization-letter reference
WINDOW     :          # permitted start–end (date + time + TZ)
HOSTNAME   :          # the main target's name, if one: fills <hostname> in the workbench copy
DOMAIN     :          # the AD domain, if one: fills <domain> (neither is a scope entry)

IN SCOPE   :          # hosts / CIDRs / domains / apps explicitly authorized
                      # one or more per line, comma/space separated:
                      # 10.10.0.0/16  10.20.0.5-10.20.0.40  app.acme.example  *.corp.acme.example

OUT SCOPE  :          # explicitly off-limits — DO NOT TOUCH (wins over IN SCOPE)

CONSTRAINTS:          # no-DoS, business hours only, data-handling, etc.
EMERGENCY  :          # client contact + your team lead, for "stop" calls
EOF
  : > "$root/notes.md"
  cd "$root" || return 1
  export ENGAGEMENT="$root"
  echo "✓ engagement at $root  (\$ENGAGEMENT set)"
  echo "  → fill in scope/scope.txt BEFORE you run anything."
  ${EDITOR:-nvim} "$root/scope/scope.txt"
}

# eng — fzf-jump between existing engagements (mirrors Core's fzf widget style)
eng() {
  emulate -L zsh
  [[ -d "$ENGAGEMENTS_DIR" ]] || { echo "no $ENGAGEMENTS_DIR yet — run mkengagement" >&2; return 1; }
  local sel prev
  # fzf bakes the preview string into a subshell, so the pager binary must be RESOLVED
  # here — Debian/Kali ship bat as `batcat`, and a literal `bat` silently fell through to
  # the `|| ls -la` branch on every box, so this picker never showed the scope sheet it
  # exists to show. 00-tools.zsh (Core, loaded before this file) sets $BAT_BIN to the real
  # name; branch the WHOLE command because a `cat` fallback would choke on --color=always.
  # Same trap Core documents in 35-fzf.zsh, and the one CLAUDE.md warns about.
  if [[ -n ${BAT_BIN:-} ]]; then
    prev="$BAT_BIN --color=always {}/scope/scope.txt 2>/dev/null || ls -la {}"
  else
    prev="cat {}/scope/scope.txt 2>/dev/null || ls -la {}"
  fi
  sel=$(find "$ENGAGEMENTS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null \
        | sort -r \
        | fzf --prompt="Engagement ❯ " \
              --preview="$prev")
  [[ -z "$sel" ]] && return 0
  cd "$sel" || return 1
  export ENGAGEMENT="$sel"
}

# workbench [handbook] — lay out this tmux window for working the active box: your shell
# on the left, the handbook top right (the box's own filled copy of it; htp unless you
# name another — ad, ipp, xdev, evade, c2, cloud), the box's notes.md bottom right (the
# file `note` appends to).
# Same thing as prefix + W. Needs a lab/engagement: run mklab, labs or eng first.
workbench() {
  emulate -L zsh
  [[ -n "${TMUX:-}" ]] || { echo "workbench: run it inside tmux" >&2; return 1; }
  local s="${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux-workbench.sh"
  [[ -x "$s" ]] || s="$DOTFILES_OFFENSE/offensive/tmux/tmux-workbench.sh"
  "$s" "${1:-htp}" "${ENGAGEMENT:-$PWD}"
}

# ── Lab-in-a-box: practice-box workspaces (HTB / PG / CTF, cert prep) ──────────
# The daily-driver twin of mkengagement, for the no-client case. A practice box is
# authorized against ONE target under a platform's terms, so the workspace SEEDS that
# target into scope.txt — the scope guard then passes for it immediately, with no hand
# edit, while still failing closed for anything else. Everything downstream ($ENGAGEMENT,
# note, nmapsweep, bhce, mkreport) just works, because a lab sets $ENGAGEMENT the same
# way an engagement does; only the storage root differs ($LABS_DIR, not $ENGAGEMENTS_DIR).
#
# Usage: mklab <box> [target-ip|host] [platform]
#   mklab Forest 10.10.10.161 htb        → ~/labs/forest, scope seeded to 10.10.10.161
#   mklab support                        → ~/labs/support, scope EMPTY (fill before scanning)
mklab() {
  emulate -L zsh
  [[ -z "$1" ]] && { echo "Usage: mklab <box> [target-ip|host] [platform]" >&2; return 1; }
  local box slug root target platform tmpl
  box="$1"; target="${2:-}"; platform="${3:-lab}"
  slug=$(echo "$box" | tr '[:upper:] ' '[:lower:]_' | tr -cd '[:alnum:]_-')
  [[ -n "$slug" ]] || { echo "mklab: '$box' has no usable name characters" >&2; return 1; }
  root="$LABS_DIR/$slug"
  if [[ -d "$root" ]]; then
    echo "lab already exists: $root"; cd "$root" || return 1; export ENGAGEMENT="$root"; return 0
  fi
  mkdir -p "$root"/{scope,recon,loot/{creds,hashes},web,exploit} || return 1
  # scope.txt in the grammar scope-guard.py parses: the target (if given) goes straight
  # on the IN SCOPE line so the guard proves it without an edit. No target → empty IN
  # SCOPE, which the guard REFUSES — correct, you haven't said what you're allowed to hit.
  cat > "$root/scope/scope.txt" <<EOF
LAB        : $box
PLATFORM   : $platform
CREATED    : $(date -Iseconds)
AUTH REF   : practice target under the $platform platform's terms of service
HOSTNAME   :
DOMAIN     :

IN SCOPE   : ${target}
OUT SCOPE  :
CONSTRAINTS: practice box — treat the platform's ToS as the ROE
EOF
  # Seed a cert-tagged write-up scaffold from the template (the shell twin of mkreport's
  # finding.md): the half-written page you fill as you go, and the input `writeup`
  # turns into a dotfiles-web page once the box is retired. Fall back to the in-repo copy if the role-layer link isn't wired.
  tmpl="${XDG_CONFIG_HOME:-$HOME/.config}/offensive/templates/writeup.md"
  [[ -r "$tmpl" ]] || tmpl="$DOTFILES_OFFENSE/offensive/templates/writeup.md"
  if [[ -r "$tmpl" ]]; then
    sed -e "s|{{BOX}}|$box|g" -e "s|{{PLATFORM}}|$platform|g" -e "s|{{TARGET}}|${target:-TBD}|g" \
        -e "s|{{DATE}}|$(date +%F)|g" "$tmpl" > "$root/writeup.md"
  else
    : > "$root/writeup.md"
  fi
  : > "$root/notes.md"
  cd "$root" || return 1
  export ENGAGEMENT="$root"
  echo "✓ lab at $root  (\$ENGAGEMENT set)"
  if [[ -n "$target" ]]; then
    echo "  → target $target is in scope; scan away. notes.md / writeup.md are ready."
  else
    echo "  → scope/scope.txt has an EMPTY IN SCOPE — add the target before any scanner runs."
  fi
}

# labs — fzf-jump between practice boxes (the lab twin of `eng`). Preview the scope card.
labs() {
  emulate -L zsh
  [[ -d "$LABS_DIR" ]] || { echo "no $LABS_DIR yet — run mklab <box>" >&2; return 1; }
  local sel prev
  # Same batcat-vs-bat trap eng() documents: resolve the pager binary, don't bake `bat`.
  if [[ -n ${BAT_BIN:-} ]]; then
    prev="$BAT_BIN --color=always {}/scope/scope.txt 2>/dev/null || ls -la {}"
  else
    prev="cat {}/scope/scope.txt 2>/dev/null || ls -la {}"
  fi
  sel=$(find "$LABS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null \
        | sort \
        | fzf --prompt="Lab ❯ " --preview="$prev")
  [[ -z "$sel" ]] && return 0
  cd "$sel" || return 1
  export ENGAGEMENT="$sel"
}

# vpnup [profile] — bring up a lab/engagement OpenVPN tunnel and report your attack IP.
# Reads $ATTACKBOX_VPN (the same folder the attack box mounts). With no arg it uses the
# only *.ovpn there, or fzf-picks when there are several; an arg matches a profile name
# or a literal path. Runs openvpn as root (tun needs it), waits for tun0, prints `lhost`.
# Pair with vpndown. State (pid/log) lives in XDG state, never in engagement data.
vpnup() {
  emulate -L zsh
  [[ -n ${HAVE_OPENVPN:-} ]] || { echo "vpnup needs openvpn" >&2; return 1; }
  local prof="${1:-}" statedir pid log i ip
  statedir="${XDG_STATE_HOME:-$HOME/.local/state}/attackbox"; mkdir -p "$statedir"
  pid="$statedir/vpn.pid"; log="$statedir/vpn.log"
  if [[ -f "$pid" ]] && kill -0 "$(cat "$pid" 2>/dev/null)" 2>/dev/null; then
    echo "vpnup: a tunnel is already up (pid $(cat "$pid")) — vpndown first, or check \`lhost\`" >&2
    return 1
  fi
  if [[ -z "$prof" ]]; then
    local -a ovpns=("$ATTACKBOX_VPN"/*.ovpn(N))
    if (( ${#ovpns} == 0 )); then
      echo "vpnup: no *.ovpn in $ATTACKBOX_VPN — drop your HTB/PG profile there, or pass a path" >&2
      return 1
    elif (( ${#ovpns} == 1 )); then
      prof="${ovpns[1]}"
    elif command -v fzf >/dev/null 2>&1; then
      prof=$(printf '%s\n' "${ovpns[@]}" | fzf --prompt="VPN profile ❯ ") || return 1
      [[ -n "$prof" ]] || return 0
    else
      echo "vpnup: several profiles in $ATTACKBOX_VPN — name one: vpnup <profile>" >&2
      printf '  %s\n' "${ovpns[@]:t:r}" >&2
      return 1
    fi
  elif [[ ! -r "$prof" ]]; then
    # Not a readable path — treat it as a profile NAME under $ATTACKBOX_VPN.
    local -a m=("$ATTACKBOX_VPN"/"$prof"*.ovpn(N))
    (( ${#m} )) || { echo "vpnup: no profile matching '$prof' in $ATTACKBOX_VPN" >&2; return 1; }
    prof="${m[1]}"
  fi
  echo ":: openvpn ${prof:t}  (sudo; log → $log)"
  sudo openvpn --config "$prof" --daemon --log "$log" --writepid "$pid" || {
    echo "vpnup: openvpn failed to start — see $log" >&2; return 1; }
  # Wait for the tun to come up rather than returning before the route exists.
  for i in {1..20}; do
    ip=$(lhost 2>/dev/null) && [[ -n "$ip" ]] && { echo "✓ tunnel up — your attack IP is $ip (\`lhost\`)"; return 0; }
    sleep 1
  done
  echo "vpnup: tunnel started but no tun/VPN IP yet after 20s — check $log (\`lhost\` once it's up)" >&2
}

# vpndown — tear down the tunnel vpnup started (by its pidfile).
vpndown() {
  emulate -L zsh
  local statedir pid
  statedir="${XDG_STATE_HOME:-$HOME/.local/state}/attackbox"
  pid="$statedir/vpn.pid"
  [[ -f "$pid" ]] || { echo "vpndown: no tunnel recorded (no $pid)" >&2; return 1; }
  local p; p=$(cat "$pid" 2>/dev/null)
  if [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null; then
    sudo kill "$p" && echo "✓ tunnel down (pid $p)"
  else
    echo "vpndown: recorded pid $p is not running — clearing stale pidfile" >&2
  fi
  rm -f "$pid"
}

# labbox [args…] — stand up (or rejoin) the attack box aimed at the LAB tree, with the
# VPN wired, under its own container name so a lab box and a client engagement box can
# run side by side. Thin wrapper over the `attackbox` host launcher (it owns the engine,
# the mounts, the tmux join) — labbox only points it at $LABS_DIR, adds --vpn unless you
# chose a network mode yourself, and renames the container. Needs `attackbox` on PATH
# (install it from the image — see image/attackbox). `_have` is gone by now, so probe live.
labbox() {
  emulate -L zsh
  command -v attackbox >/dev/null 2>&1 || {
    echo "labbox needs the \`attackbox\` launcher on PATH — install it from the image (image/attackbox header)" >&2
    return 1
  }
  # Only add --vpn when the caller hasn't picked a networking mode: attackbox refuses
  # --vpn together with --host-net, so forcing it would break an explicit --host-net.
  local a net=0
  for a in "$@"; do [[ "$a" == (--vpn|--host-net) ]] && net=1; done
  local -a pre=(); (( net )) || pre=(--vpn)
  ATTACKBOX_DATA="$LABS_DIR" ATTACKBOX_NAME="${LABBOX_NAME:-lab}" attackbox "${pre[@]}" "$@"
}

# logshell — record a full terminal session into the engagement's notes for the
# audit trail (typescript + timing). Stop with Ctrl-D / `exit`.
logshell() {
  emulate -L zsh
  local root; root=$(_eng_writeroot) || return 1
  local dir="$root/notes"; mkdir -p "$dir"
  local f="$dir/session-$(date +%Y%m%d-%H%M%S).log"
  echo ":: recording shell → $f  (exit/Ctrl-D to stop)"
  script -q "$f"
}

# ── IppSec-method ergonomics (see ~/ippsec / `ipp`) ───────────────────────────
# These turn the file's habits into one-keystroke moves: the recon loop only
# pays off if stabilizing a shell and jotting a note are frictionless.

# cde — cd back to the active engagement tree ($ENGAGEMENT, set by mkengagement/eng).
cde() {
  emulate -L zsh
  [[ -n "${ENGAGEMENT:-}" && -d "$ENGAGEMENT" ]] || {
    echo "no active engagement — run mkengagement/eng first" >&2; return 1; }
  cd "$ENGAGEMENT"
}

# note — append a timestamped line to the engagement's notes.md. Note discipline
# is IppSec's force-multiplier: capture every state change, cred, and host the
# instant it happens, so the report (and your re-entry) writes itself.
# Usage: note "got www-data via Gobox SSTI"   |   note   (opens notes.md in $EDITOR)
note() {
  emulate -L zsh
  local root; root=$(_eng_writeroot) || return 1
  local f="$root/notes.md"; mkdir -p "$(dirname "$f")"
  if [[ $# -eq 0 ]]; then ${EDITOR:-nvim} "$f"; return; fi
  printf '%s  %s\n' "$(date '+%F %T')" "$*" >> "$f"
  echo ":: noted → $f"
}

# lhost — print YOUR attacker IP (the <your-ip> that fills reverse shells / file
# servers). Prefers the VPN tun (HTB/engagement) and falls back to the primary
# global iface. Pass an iface name to force one: lhost eth0
lhost() {
  emulate -L zsh
  local iface="${1:-}" ip=""
  if [[ -z "$iface" ]]; then
    for iface in tun0 tun1 tap0 wg0; do
      ip=$(ip -4 -brief addr show "$iface" 2>/dev/null | awk '{print $3}' | cut -d/ -f1)
      [[ -n "$ip" ]] && break
    done
    # Fallback: the default-route SOURCE IP (Core's idiom in 30-functions.zsh) — picks
    # the routable LAN address, not the first global iface (which may be a docker bridge).
    [[ -z "$ip" ]] && ip=$(ip route get 1.1.1.1 2>/dev/null \
                            | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1);exit}}')
  else
    ip=$(ip -4 -brief addr show "$iface" 2>/dev/null | awk '{print $3}' | cut -d/ -f1)
  fi
  [[ -z "$ip" ]] && { echo "no IPv4 found (try: lhost <iface>)" >&2; return 1; }
  echo "$ip"
}

# ttyup — print the IppSec TTY-upgrade sequence with YOUR local rows/cols already
# filled in, so stabilizing a dumb shell is copy-paste. Run it on the ATTACKER
# side (it reads your terminal size), then paste the steps in order.
ttyup() {
  emulate -L zsh
  local rows cols; rows=$(tput lines 2>/dev/null) cols=$(tput cols 2>/dev/null)
  cat <<EOF
# ── stabilize a dumb shell (run these in order) ───────────────────────────────
# 1) on the TARGET:
python3 -c 'import pty;pty.spawn("/bin/bash")'   # or: script -qc /bin/bash /dev/null
# 2) background it:  Ctrl-Z
# 3) on YOUR box:
stty raw -echo; fg
# 4) press Enter, then on the TARGET:
export TERM=xterm
stty rows ${rows:-50} cols ${cols:-200}
# (prompt wrecked after the shell dies?  ->  stty sane   or   reset)
EOF
}

# rocks — open an ippsec.rocks search for a technique/keyword. The index is a
# tool: "I don't know how to attack X" is a search, not a wall.
# Usage: rocks forward shell    |    rocks kerberoast
rocks() {
  emulate -L zsh
  [[ $# -eq 0 ]] && { echo "Usage: rocks <keyword…>   (searches ippsec.rocks)" >&2; return 1; }
  # Percent-encode the WHOLE query — the term lands in the URL fragment, so a bare
  # '#', '?', '&' or '%' would otherwise break it. Only unreserved chars pass through.
  local s="$*" q="" c i
  for (( i = 1; i <= ${#s}; i++ )); do
    c="${s[i]}"
    case "$c" in
      [a-zA-Z0-9._~-]) q+="$c" ;;
      *) q+=$(printf '%%%02X' "'$c") ;;
    esac
  done
  local url="https://ippsec.rocks/?#$q"
  if command -v xdg-open >/dev/null 2>&1; then xdg-open "$url" >/dev/null 2>&1
  elif command -v wslview >/dev/null 2>&1; then wslview "$url"
  elif command -v explorer.exe >/dev/null 2>&1; then explorer.exe "$url" 2>/dev/null
  else echo "$url"; fi
}

# ── redup — MANUAL offensive-tool refresh (opt-in; NEVER automatic) ───────────
# apt owns the packaged tools (`up` / `sudo apt upgrade`); THIS refreshes the fast-movers
# that carry their OWN updater and rot between apt syncs — nuclei's TEMPLATES (they move
# daily) plus its engine ONLY where that build has `-update`: Kali patches the engine
# self-updater out because apt owns the binary, so there redup refreshes templates alone
# and neither runs nor tallies the engine step. Then katana's crawler engine — same reason,
# but katana needs a SECOND probe, because Kali does not patch its updater out and apt can
# own a binary whose `-update` is still live; see its own note below — and searchsploit's
# exploit-DB,
# plus any go-installed fast-movers registered in go_fast_movers below — an empty array
# today, see the note there. Run it DELIBERATELY on your attacker box — NEVER on a
# client/engagement host mid-op, where updating a tool under a working chain is exactly
# how you break it. On Kali the searchsploit step makes that warning stronger than it
# sounds: `searchsploit -u` there is an APT TRANSACTION, not a data-dir refresh, so redup
# can move package state on the box it runs on.
# Each step is guarded by tool presence (command -v, not _have — that's unfunctioned at
# load). It only ever runs each tool's own updater; it installs nothing new and touches
# no engagement data.
redup() {
  emulate -L zsh
  if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then
    print -- "redup — manually refresh the fast-moving offensive tools (opt-in, attacker box only,"
    print -- "        never mid-engagement): nuclei templates always, its engine only where that"
    print -- "        build carries -update (Kali's packaged nuclei does not — apt owns it),"
    print -- "        katana on the same terms PLUS a writable-binary check (its updater is"
    print -- "        not patched out, so the flag alone does not prove apt is hands-off),"
    print -- "        and searchsploit's exploit-DB."
    print -- "        apt-packaged tools update via 'up'."
    return 0
  fi
  print -P "%F{yellow}⚠ redup: manual offensive-tool refresh — attacker box only, never mid-engagement.%f"
  local updated=0 failed=0

  # nuclei — templates always, engine where the build supports it. Count a step only when
  # its updater EXITS 0; a failure prints a hint and is tallied, so the summary can't read
  # green on a silent failure.
  #
  # TEMPLATES are UNCONDITIONAL — `-ut/-update-templates` exists in every build and is the
  # daily-moving half. The ENGINE step is PROBED, because Kali PATCHES `-update` OUT of its
  # packaged nuclei: apt owns that binary, so self-updating it is not nuclei's job there.
  # Kali's `-h` UPDATE section carries only `-ut/-update-templates`, `-ud/-update-template-dir`
  # and `-duc/-disable-update-check`. The old unconditional `nuclei -update` therefore failed
  # on EVERY Kali run and tallied a failure for a step that was never available — the summary
  # read "1 failed" on a completely healthy box, which is the exact miscount the comment above
  # exists to prevent. A non-Kali Debian gets nuclei from `go install` (bootstrap.sh) and THAT
  # build does carry `-update`, so the flag is probed rather than assumed.
  #
  # THE PROBE MATCHES A WHOLE TOKEN, not a substring. A bare `grep -- -update` matches
  # `-update-templates`, `-update-template-dir` AND `-disable-update-check` — three hits on the
  # very Kali help that proves the flag is absent — and would conclude it exists. So: preceded
  # by start-of-line, whitespace, or the `,` goflags puts between the short and long form;
  # followed by whitespace, `,` or end-of-line. `-update-templates` fails on the trailing side
  # (next char is `-`), `-disable-update-check` on the leading side (preceding char is `e`).
  # An upstream build renders the pair as `-up, -update`, so both alternatives fire there.
  # `-h` exits 0 and prints to stdout on Kali; 2>&1 is kept so a build that banners to
  # stderr still probes.
  if command -v nuclei >/dev/null 2>&1; then
    print -P "%F{cyan}» nuclei — templates (+ engine where the build supports it)%f"
    if nuclei -h 2>&1 | grep -qE '(^|[[:space:],])-(up|update)([[:space:],]|$)'; then
      if nuclei -update -silent 2>/dev/null || nuclei -update 2>/dev/null; then
        ((updated++))
      else
        print -P "  %F{red}✗ nuclei engine update failed%f"; ((failed++))
      fi
    else
      print -- "  – engine self-update not in this build (apt owns it) — templates only"
    fi
    if nuclei -update-templates -silent 2>/dev/null || nuclei -update-templates 2>/dev/null; then
      ((updated++))
    else
      print -P "  %F{red}✗ nuclei template update failed%f"; ((failed++))
    fi
  else
    print -- "  – nuclei not installed — skipping"
  fi

  # searchsploit — exploit-DB refresh (only counted on success).
  #
  # EXIT 6 IS SUCCESS, NOT FAILURE. `searchsploit -u` returns 6 after ANY successful
  # update — its own header documents it ("Exit code '6' means updated packages (APT,
  # brew or Git)") and its update path ends in a bare `exit 6` on every route. A plain
  # `if searchsploit -u` therefore treats a completely successful refresh as a failure
  # and tallies it, which is the SAME miscount as the nuclei engine step above: the
  # summary reads red on a healthy box. So the status is captured and 0 and 6 both count.
  # Anything else is a real failure and is still reported.
  #
  # WHAT `-u` ACTUALLY DOES depends on how exploitdb was installed, and on Kali it is NOT
  # the git pull this comment used to describe. The script probes
  # `apt-cache search "^exploitdb$"` FIRST and, on a hit, runs
  # `sudo apt update && sudo apt -y install exploitdb`; it reaches its `git pull` branch
  # only when apt AND brew both miss. So on a Kali deb install this step moves APT STATE —
  # a stronger reason for the never-mid-engagement warning above, not a weaker one.
  #
  # The writability probe below is kept, but note what it is FOR: it matters on a
  # user-local or /opt git checkout (and on non-Kali), where a root-owned tree makes a
  # bare `searchsploit -u` fail on permissions. On the deb route it is inert — searchsploit
  # calls `sudo` itself inside its apt path, so the escalation here is redundant rather
  # than wrong. Escalate only when the tree really isn't writable, so a checkout you own
  # still updates without a password prompt.
  if command -v searchsploit >/dev/null 2>&1; then
    print -P "%F{cyan}» searchsploit — exploit-DB refresh%f"
    local -a ss_cmd=(searchsploit -u)
    local ss_db ss_rc
    for ss_db in /usr/share/exploitdb /opt/exploitdb; do
      if [[ -d "$ss_db" && ! -w "$ss_db" ]] && command -v sudo >/dev/null 2>&1; then
        print -- "  ($ss_db is not writable — using sudo)"
        ss_cmd=(sudo searchsploit -u)
        break
      fi
    done
    "${ss_cmd[@]}"
    ss_rc=$?
    if (( ss_rc == 0 || ss_rc == 6 )); then
      ((updated++))
    else
      print -P "  %F{red}✗ searchsploit -u failed (exit $ss_rc)%f"; ((failed++))
    fi
  else
    print -- "  – searchsploit not installed — skipping"
  fi

  # katana — a fast mover (six releases in nine months) that ships its own `-update`. That
  # self-updater is why it lives HERE and not in go_fast_movers below; the reasoning is on
  # that list. It is no longer "go-only": apt carries it as of 2026-08-31, which is exactly
  # why the guard below grew a second question rather than staying a flag probe.
  #
  # THE FLAG IS PROBED, not assumed — the same guard and the SAME regex as the nuclei engine
  # step above. This is no longer preventive: katana 1.7.0-0kali1 MIGRATED to kali-rolling on
  # 2026-08-31, so on a current Kali box apt owns /usr/bin/katana today (the manifest entry in
  # install/offensive-packages.txt is a plain apt line now, not an UPSTREAM pointer). apt
  # owning a binary is exactly when Kali patches the self-updater out — it already did so to
  # nuclei's `-update` — and an unconditional step here would tally a red failure on EVERY run
  # of a completely healthy box. That is the miscount the nuclei comment above exists to
  # prevent; there is no reason to learn it a second time from the same function.
  #
  # THE WHOLE-TOKEN MATCH EARNS ITS KEEP HERE TOO. katana's help carries `-duc,
  # -disable-update-check`, which a bare `grep -- -update` matches — concluding the flag
  # exists on precisely the patched build the probe is meant to catch. The leading
  # `(^|[[:space:],])` is what kills that hit (the preceding char is `e`). `2>&1` is kept
  # because goflags routes `-h` through stderr on some builds.
  #
  # THE FLAG PROBE IS NOT ENOUGH ON ITS OWN, and katana is where that breaks (#299). The
  # nuclei step above can stop at the flag because Kali PATCHES nuclei's self-updater out
  # (`Disable-update.patch`), so an apt-owned nuclei fails the probe and skips. Kali's
  # katana carries no such patch: apt can own the binary while `-update` is still present
  # and advertised. The probe passes, the update then tries to replace a dpkg-owned
  # /usr/bin/katana as a normal user, gologger.Fatal()s, and this step prints
  # `✗ katana update failed` on EVERY run of a completely healthy box — the exact miscount
  # the nuclei comment above exists to prevent, arriving through the branch that comment
  # does not cover. So the second question is: can this process actually write the binary?
  #
  # AND THE ANSWER TO "not writable" IS TO SKIP, NOT TO SUDO — the one place this does NOT
  # mirror searchsploit's `-w` probe above, which escalates. Escalating here would overwrite
  # a dpkg-owned file that the next `apt upgrade` reverts, leaving redup and apt fighting
  # over /usr/bin/katana. Not writable means apt owns it, and apt-owned tools are `up`'s
  # job, not this list's — the same ownership rule already applied to ffuf/gobuster/
  # azurehound/kubectl/wpscan/nikto below. So it is a neutral skip line, not a red tally:
  # nothing was refreshed, and nothing failed either.
  #
  # BOTH the file and its directory are tested because katana's updater may write in place
  # or write-then-rename, and a rename needs the DIRECTORY bit. Testing both means this
  # guard does not depend on knowing which one ProjectDiscovery's updateutils uses today.
  if command -v katana >/dev/null 2>&1; then
    print -P "%F{cyan}» katana — crawler engine (where the build supports it)%f"
    local kt_bin; kt_bin=${commands[katana]}
    if ! katana -h 2>&1 | grep -qE '(^|[[:space:],])-(up|update)([[:space:],]|$)'; then
      print -- "  – self-update not in this build (apt owns it) — nothing to refresh"
    elif [[ ! -w "$kt_bin" || ! -w "${kt_bin:h}" ]]; then
      print -- "  – $kt_bin is not writable (apt owns it) — leave it to \`up\`"
    elif katana -update -silent 2>/dev/null || katana -update 2>/dev/null; then
      ((updated++))
    else
      print -P "  %F{red}✗ katana update failed%f"; ((failed++))
    fi
  else
    print -- "  – katana not installed — skipping"
  fi

  # go-installed, apt-ABSENT fast-movers (see install/offensive-packages.txt UPSTREAM
  # notes). REINSTALL-ONLY: each tool is guarded by its OWN binary, so redup never installs
  # something new — it only re-fetches @latest for a tool you already have. Curated to the
  # go-ONLY tools; apt-packaged ones (gobuster/ffuf) are `up`'s job, not this list's. `go`
  # must be present.
  #
  # That is a claim about OWNERSHIP, not about currency, and the old wording ("update via
  # `up`") blurred the two. apt owns those binaries, so `up` is the only correct route and
  # they stay out of here — but it does NOT follow that apt keeps them CURRENT.
  #
  # THE STANDING COUNTER-EXAMPLE IS httpx-toolkit (#299). It used to be ffuf — "kali sits on
  # 2.1.0 (imported Jan 2024) while upstream resumed and is on 2.2.x" — and that example DIED:
  # kali imported ffuf 2.2.1-1 on 2026-09-02 and is now at upstream head, as is gobuster. An
  # example that resolves itself stops teaching, so it is replaced rather than deleted:
  # httpx-toolkit has sat at 1.9.0-0kali2 since 2026-05-18 while upstream cut 1.10.0 and
  # 1.11.0, and Kali does NOT patch its self-updater out. That gap is still apt's to close,
  # not redup's; `go install`-ing over a packaged binary just leaves two of them and no
  # clarity about which one is on PATH.
  #
  # The list is EMPTY by design: kerbrute (the former sole entry) is upstream-frozen (last
  # release v1.0.3, Dec 2019), so `go install …/kerbrute@latest` every run just re-fetched
  # an unchanging commit — a no-op that padded the "refreshed" tally. Dropped; kerbrute is a
  # manual UPSTREAM install (release binary / `go install`, never apt-packaged — see its note
  # in install/offensive-packages.txt), so redup dropping it changes nothing about how you get
  # or keep it. Keep this machinery for the next genuinely fast-moving go-only tool: add a
  # `bin=module@latest` pair to go_fast_movers.
  #
  # katana was the obvious candidate for that slot and was deliberately NOT put in it:
  # upstream's documented install is `CGO_ENABLED=1 go install`, while the loop below runs a
  # bare `go install` — an entry here would build katana differently from the documented
  # build. It carries its own `-update`, so it took the self-updater route above instead.
  #
  # `gh` was the second candidate — go-only, apt-ABSENT (2.46.0-3 was REMOVED from
  # kali-rolling 2025-12-10 and has not returned), and genuinely fast-moving, which is the
  # exact profile this machinery was kept for. It was rejected anyway, on a different ground
  # from katana's: upstream supports the release binary and GitHub's own apt repo, NOT
  # `go install`, and a bare `go install` build reports an unset/dev version string. The
  # binary would then lie about itself to every `gh --version` — and to every issue this
  # layer's operator files from it. The loop is also reinstall-only, so it would fire only on
  # a box that already has gh; and the routes that install gh correctly are the same routes
  # that keep it current. An entry here would replace a correct build with a worse one that
  # cannot report its own version. See the `# gh → UPSTREAM` pointer under Cloud / SaaS /
  # CI-CD in install/offensive-packages.txt for the install route that IS right.
  #
  # `pipx` is the THIRD candidate, and it fails on a WIDER line than katana or gh — it is not
  # a go tool at all, so it could never join the loop below; it is recorded here because this
  # ledger is redup's coverage rationale, not just its go roster. redup's real blind spot is
  # pipx, not go: roadrecon/roadtx (the one thing `--install` REALLY installs on every route)
  # and bbot (an UPSTREAM pipx pointer with a HAVE_BBOT probe) are apt-UNOWNED, so `up` cannot
  # touch them and redup does not either. The tempting fix — a `pipx upgrade` step — is where
  # it dies: `pipx upgrade` is NOT the tool's own updater (roadtx/bbot ship none; pipx does),
  # so adopting it would widen redup's contract from "run each tool's own updater" to "drive a
  # package manager" — the exact ownership line every skip above (apt's binaries → `up`) exists
  # to respect. Cadence is only moderate (roadtx: 3 releases in 10 months), so the miss is
  # small. Deferred, not adopted — Entra is the moving surface the manifest already flags.
  #
  # Three candidates evaluated, three rejected. The list stays empty by REASON, not by neglect.
  local pair bin mod
  local -a go_fast_movers=()
  # Gate on the LIST, not on `go`. With the list empty (today), the old code still
  # reached the else-branch and printed "– go not installed — skipping go tools" on
  # every go-less box — a warning about nothing, for a step with nothing to do.
  if ((${#go_fast_movers[@]} == 0)); then
    :  # nothing curated right now; the machinery below is kept for the next one
  elif command -v go >/dev/null 2>&1; then
    for pair in "${go_fast_movers[@]}"; do
      bin="${pair%%=*}"; mod="${pair#*=}"
      if ! command -v "$bin" >/dev/null 2>&1; then
        print -- "  – $bin not installed — skipping (redup re-fetches, it never installs new)"
        continue
      fi
      print -P "%F{cyan}» go: $bin — go install $mod%f"
      if go install "$mod" 2>/dev/null; then
        ((updated++))
      else
        print -P "  %F{red}✗ go install $mod failed (module path / network?)%f"; ((failed++))
      fi
    done
  else
    print -- "  – go not installed — skipping ${#go_fast_movers[@]} go tool(s)"
  fi

  print
  if ((failed)); then
    print -P "%F{yellow}redup: ${updated} refreshed, ${failed} failed.%f Re-run, or update the failed tool by hand."
  elif ((updated)); then
    print -P "%F{green}✓ redup: ${updated} tool step(s) refreshed.%f Restart any long-running tool that caches state."
  else
    print -- "redup: nothing to update (none of the fast-movers are installed)."
  fi
}

unfunction _have 2>/dev/null

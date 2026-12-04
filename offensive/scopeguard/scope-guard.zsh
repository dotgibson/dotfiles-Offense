# dotfiles-Offense/offensive/scopeguard/scope-guard.zsh
# ──────────────────────────────────────────────────────────────────────────────
# The shell half of the scope guard. Sourced by offensive/offensive.zsh (band 85).
#
# Every tool in $SCOPE_GUARD_TOOLS becomes a function that asks scope-guard.py
# whether its targets are inside $ENGAGEMENT/scope/scope.txt, and only then runs the
# real binary via `command`. The helpers that already call these tools (nmapsweep,
# bhce, the smb/ldap/winrm aliases) go through the guard for free, because a function
# wins over $PATH.
#
# FAIL CLOSED: no python3, a missing guard script, no engagement, an unreadable or
# empty scope, an unrecognized target — every one of those refuses and the tool never
# starts. Refusals (and allows) are logged to $ENGAGEMENT/scope/scope-guard.log with
# the targets and the reason, never the argv: nxc's argv carries passwords and hashes.
#
# Bypass is deliberate and visible: `command nmap …` runs the binary directly. That is
# a shell builtin and cannot be blocked; the guard catches the slip, not the intent.
#
#   scope              print the active scope (same as `scope show`)
#   scope test <t>…    IN/OUT verdict per target, nothing runs
#   scope targets      in-scope IP space minus OUT SCOPE, one CIDR per line
#                      (scope targets > scans/targets.txt && nmap -iL scans/targets.txt)
#   scope edit         open the scope file in $EDITOR
#   scope log          the decision log
# ──────────────────────────────────────────────────────────────────────────────

: "${SCOPE_GUARD_PY:=${DOTFILES_OFFENSE:-${${(%):-%x}:A:h:h:h}}/offensive/scopeguard/scope-guard.py}"
typeset -ga SCOPE_GUARD_TOOLS
(( ${#SCOPE_GUARD_TOOLS} )) || SCOPE_GUARD_TOOLS=(
  nmap masscan nxc netexec ffuf feroxbuster gobuster nuclei httpx-toolkit katana
)
# Tools that read their TARGETS from stdin when piped (subfinder | nuclei). Their
# stdin is buffered, checked line by line, then replayed into the tool — so a piped
# target list cannot slip past the guard.
typeset -ga _SCOPE_GUARD_STDIN_TOOLS=(nuclei httpx-toolkit katana feroxbuster)

# _scope_guard_check <tool> [--stdin-targets] -- <argv…> — 0 means every target is
# in scope; anything else is a refusal that has already been explained on stderr.
_scope_guard_check() {
  emulate -L zsh
  if ! command -v python3 >/dev/null 2>&1; then
    print -ru2 -- "scope-guard: REFUSED $1 — python3 is missing, so the scope cannot be checked"
    return 1
  fi
  if [[ ! -r "$SCOPE_GUARD_PY" ]]; then
    print -ru2 -- "scope-guard: REFUSED $1 — guard script not found at $SCOPE_GUARD_PY"
    return 1
  fi
  local tool="$1"; shift
  python3 "$SCOPE_GUARD_PY" check --tool "$tool" "$@"
}

# _scope_guard_run <tool> <argv…> — the body of every wrapper.
_scope_guard_run() {
  emulate -L zsh
  local tool="$1"; shift
  if (( ${_SCOPE_GUARD_STDIN_TOOLS[(Ie)$tool]} )) && [[ ! -t 0 ]]; then
    # Buffer stdin once: the check reads it, the tool gets the identical bytes. The
    # trailing-x trick keeps a final newline that $(…) would otherwise strip.
    local buf
    buf="$(cat; print -n x)"; buf="${buf%x}"
    print -rn -- "$buf" | _scope_guard_check "$tool" --stdin-targets -- "$@" || return 1
    print -rn -- "$buf" | command "$tool" "$@"
  else
    _scope_guard_check "$tool" -- "$@" </dev/null || return 1
    command "$tool" "$@"
  fi
}

() {
  local t
  for t in "${SCOPE_GUARD_TOOLS[@]}"; do
    # Drop an alias of the same name first, or it would expand before the function.
    (( ${+aliases[$t]} )) && unalias "$t"
    functions[$t]="_scope_guard_run ${(q)t} \"\$@\""
  done
}

scope() {
  emulate -L zsh
  local sub="${1:-show}"; (( $# )) && shift
  local file="${SCOPE_FILE:-${ENGAGEMENT:+$ENGAGEMENT/scope/scope.txt}}"
  case "$sub" in
    show | test | targets)
      python3 "$SCOPE_GUARD_PY" "$sub" "$@" ;;
    edit)
      [[ -n "$file" ]] || { print -ru2 -- "no active engagement — run mkengagement/eng first"; return 1; }
      ${=EDITOR:-nvim} "$file" ;;
    log)
      local log="${SCOPE_GUARD_LOG:-${file:+${file:h}/scope-guard.log}}"
      [[ -n "$log" && -r "$log" ]] || { print -ru2 -- "no scope-guard log yet${log:+ ($log)}"; return 1; }
      ${PAGER:-less} "$log" ;;
    -h | --help | help)
      print -r -- "usage: scope [show|test <target>…|targets|edit|log]"
      print -r -- "guarded tools: ${SCOPE_GUARD_TOOLS[*]}   (bypass: command <tool> …)" ;;
    *)
      print -ru2 -- "scope: unknown subcommand '$sub' (try: scope help)"; return 1 ;;
  esac
}

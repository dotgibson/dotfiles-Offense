#!/usr/bin/env bash
# tmux-workbench.sh — lay out the current tmux window for working a box:
#
#   (right column: nvim's gutter + exactly 80 text columns — see RIGHT WIDTH below)
#   ┌──────────────────────┬───────────────┐
#   │                      │  handbook     │   YOUR copy of the reference, filled with
#   │  your shell          │  (filled)     │   this box's IP/host/domain, F2/F3/F4 folds
#   │  (run commands)      ├───────────────┤
#   │                      │  notes.md     │   the box's notes — the same file
#   │                      │  (nvim)       │   `note "…"` appends to
#   └──────────────────────┴───────────────┘
#
# Usage:  tmux-workbench.sh [handbook] [start-dir]
#         tmux-workbench.sh --fill <handbook> <start-dir>   (print the filled copy's path)
#   handbook   htp (default) | ad | ipp | xdev | evade | c2 | cloud
#   start-dir  where to look for the box (default: $ENGAGEMENT, else the pane's cwd)
#
# THE FILLED COPY. ~/hacktheplanet and friends are tracked in a public repo and open
# read-only, so a real IP must never be typed into them. The workbench instead copies
# the reference into the box as <root>/<file>.filled — the name the references' own
# Setup recipe uses — and replaces the fill tokens it can know:
#   <ip_address>  the IN SCOPE line of scope/scope.txt, when it is a single IPv4
#                 (also <dc-ip>, <target-ip>, <ip>: the other references' spellings)
#   <hostname>    a HOSTNAME : line in scope.txt (mklab writes it, blank)
#   <domain>      a DOMAIN : line in scope.txt (same)
#   <your-ip>     your VPN address (tun0/tun1/tap0/wg0), the one `lhost` prints (+ <LHOST>)
# Tokens it cannot know (<user>, <password>, …) stay as they are. Running it again
# fills only tokens still unfilled, so a HOSTNAME you add later lands without touching
# anything you wrote in the copy. The copy opens EDITABLE: it is yours, not the repo's.
# `--fill` is how the in-editor jumps (:ad, :ipp, …) get a filled copy too.
#
# Called by the `workbench` shell helper (offensive/offensive.zsh) and by prefix + W
# (offensive/offensive.conf). Linked to $CONFIG/tmux/tmux-workbench.sh by bootstrap.sh.
#
# WHICH BOX. A key binding cannot see a shell's exported $ENGAGEMENT (`labs` and
# `mklab` export it into the shell only), so the box is found the way a person would:
# walk up from the start dir to the first directory holding scope/scope.txt — the file
# every mkengagement/mklab tree has. No box found = refuse, with what to run instead,
# rather than guessing where engagement notes should land.
#
# WHICH WINDOW. A single-pane window is split in place, so the shell you are in becomes
# the left pane. A window that already has splits is left alone and the layout opens in
# a NEW window instead — never rearranging panes you set up by hand.
set -euo pipefail

die() {
	tmux display-message "workbench: $*" 2>/dev/null || true
	echo "workbench: $*" >&2
	exit 1
}

fill_only=0
if [[ "${1:-}" == "--fill" ]]; then
	fill_only=1
	shift
else
	[[ -n "${TMUX:-}" ]] || die "not inside tmux — start tmux (or open a terminal) first"
fi

book="${1:-htp}"
start="${2:-${ENGAGEMENT:-$PWD}}"

case "$book" in
htp | hacktheplanet) ref="$HOME/hacktheplanet" ;;
ad | activedirectory) ref="$HOME/ad" ;;
ipp | ippsec) ref="$HOME/ippsec" ;;
xdev | exploitdev) ref="$HOME/exploitdev" ;;
evade | evasion) ref="$HOME/evasion" ;;
c2) ref="$HOME/c2" ;;
cloud) ref="$HOME/cloud" ;;
*) die "unknown handbook '$book' (htp, ad, ipp, xdev, evade, c2, cloud)" ;;
esac
[[ -f "$ref" ]] || die "$ref is missing — run dotfiles-Offense's ./bootstrap.sh"

# The box root: nearest ancestor with scope/scope.txt.
root=""
dir="$start"
while [[ -n "$dir" && "$dir" != "/" ]]; do
	if [[ -f "$dir/scope/scope.txt" ]]; then
		root="$dir"
		break
	fi
	dir="$(dirname "$dir")"
done
[[ -n "$root" ]] || die "no lab or engagement here — run mklab <box>, labs or eng first"

# ── the filled copy ───────────────────────────────────────────────────────────
# `LABEL : value` from scope.txt, first match, trailing `# comment` and spaces dropped.
scope_field() {
	sed -n "s/^[[:space:]]*$1[[:space:]]*:[[:space:]]*//p" "$root/scope/scope.txt" |
		head -n 1 | sed 's/[[:space:]]*#.*$//; s/[[:space:]]*$//'
}
# A value goes into a sed replacement, so allow only what a host/IP/domain can hold.
safe() { [[ "$1" =~ ^[A-Za-z0-9._:-]+$ ]]; }

copy="$root/$(basename "$(readlink -f "$ref")").filled"
[[ -e "$copy" ]] || cp "$ref" "$copy"

ip="$(scope_field 'IN SCOPE')"
ip="${ip%%[ ,]*}"
[[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || ip=""
host="$(scope_field HOSTNAME)"
domain="$(scope_field DOMAIN)"
lhost=""
for ifc in tun0 tun1 tap0 wg0; do
	lhost="$(ip -4 -brief addr show "$ifc" 2>/dev/null | awk '{print $3}' | cut -d/ -f1)" || true
	[[ -n "$lhost" ]] && break
done

subs=()
# The references do not all spell a token the same way (ad says <dc-ip>, ippsec <ip>,
# c2 <LHOST>); on a one-box lab they all mean the same address.
for pair in "ip_address=$ip" "dc-ip=$ip" "target-ip=$ip" "ip=$ip" "hostname=$host" \
	"domain=$domain" "your-ip=$lhost" "LHOST=$lhost"; do
	val="${pair#*=}"
	[[ -n "$val" ]] && safe "$val" && subs+=(-e "s,<${pair%%=*}>,$val,g")
done
# No `sed -i`: BSD sed (the Mac) and GNU sed disagree on its argument.
if ((${#subs[@]})); then
	sed "${subs[@]}" "$copy" >"$copy.tmp" && mv "$copy.tmp" "$copy"
fi

if ((fill_only)); then
	printf '%s\n' "$copy"
	exit 0
fi

notes="$root/notes.md"
[[ -e "$notes" ]] || : >"$notes"

# The handbook view lives beside this script in the repo; resolve through the symlink.
self="$(readlink -f "${BASH_SOURCE[0]}")"
view="$(dirname "$(dirname "$self")")/nvim/handbook.lua"

# printf %q so a path with spaces survives tmux handing the command to a shell. The copy
# is the operator's own file, so it opens writable (no -R).
if [[ -r "$view" ]]; then
	ref_cmd="nvim -c $(printf %q "luafile $view") $(printf %q "$copy")"
else
	ref_cmd="nvim $(printf %q "$copy")" # still folds, through the file's own modeline
fi
# dotfiles-nvim turns line numbers, the sign column and the 80-column marker OFF for
# markdown. Turn them back on for notes.md so both right panes share one shape: the
# gutter, then 80 columns, then the edge of the window.
notes_cmd="nvim -c $(printf %q "setlocal number relativenumber signcolumn=yes colorcolumn=80") $(printf %q "$notes")"

# New panes (and windows) of this session inherit the box, like tmux-eng.sh sets it.
tmux set-environment ENGAGEMENT "$root"

panes="$(tmux display-message -p '#{window_panes}')"
if [[ "$panes" -gt 1 ]]; then
	left="$(tmux new-window -P -F '#{pane_id}' -n "$(basename "$root")" -c "$root")"
else
	left="$(tmux display-message -p '#{pane_id}')"
fi

# ── RIGHT WIDTH ───────────────────────────────────────────────────────────────
# Exactly nvim's gutter + 80 text columns, so the 80-column marker sits on the window's
# right edge. dotfiles-nvim's gutter: line numbers ('numberwidth' 4, or digits+1 once a
# file passes 999 lines) + the always-on sign column (2). Measured with that config:
# textoff=6 on the references. WORKBENCH_RIGHT_WIDTH overrides the whole width. The shell
# keeps at least 20 columns however small the window.
# $((…)) strips the leading blanks BSD wc pads its count with.
a=$(($(wc -l <"$copy"))) b=$(($(wc -l <"$notes")))
digits="${#a}"
((${#b} > digits)) && digits="${#b}"
numw=$((digits + 1 > 4 ? digits + 1 : 4))
right_w="${WORKBENCH_RIGHT_WIDTH:-$((numw + 2 + 80))}"
win_w="$(tmux display-message -p -t "$left" '#{window_width}')"
((right_w > win_w - 21)) && right_w=$((win_w - 21))
ref_pane="$(tmux split-window -h -l "$right_w" -t "$left" -P -F '#{pane_id}' -c "$root" "$ref_cmd")"
tmux split-window -v -l 50% -t "$ref_pane" -c "$root" "$notes_cmd"
tmux select-pane -t "$left"

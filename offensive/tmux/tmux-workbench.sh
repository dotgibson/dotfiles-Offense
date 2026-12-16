#!/usr/bin/env bash
# tmux-workbench.sh — lay out the current tmux window for working a box:
#
#   (right column: 40% of the window, at least 88 columns — see RIGHT_MIN below)
#   ┌──────────────────────┬───────────────┐
#   │                      │  handbook     │   read-only reference (htp by default),
#   │  your shell          │  (nvim -R)    │   with the F2/F3/F4 fold keys
#   │  (run commands)      ├───────────────┤
#   │                      │  notes.md     │   the box's notes — the same file
#   │                      │  (nvim)       │   `note "…"` appends to
#   └──────────────────────┴───────────────┘
#
# Usage:  tmux-workbench.sh [handbook] [start-dir]
#   handbook   htp (default) | ad | ipp | xdev | evade | c2 | cloud
#   start-dir  where to look for the box (default: $ENGAGEMENT, else the pane's cwd)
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

[[ -n "${TMUX:-}" ]] || die "not inside tmux — start tmux (or open a terminal) first"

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

notes="$root/notes.md"
[[ -e "$notes" ]] || : >"$notes"

# The handbook view lives beside this script in the repo; resolve through the symlink.
self="$(readlink -f "${BASH_SOURCE[0]}")"
view="$(dirname "$(dirname "$self")")/nvim/handbook.lua"

# printf %q so a path with spaces survives tmux handing the command to a shell.
if [[ -r "$view" ]]; then
	ref_cmd="nvim -R -c $(printf %q "luafile $view") $(printf %q "$ref")"
else
	ref_cmd="nvim -R $(printf %q "$ref")" # still folds, through the file's own modeline
fi
notes_cmd="nvim $(printf %q "$notes")"

# New panes (and windows) of this session inherit the box, like tmux-eng.sh sets it.
tmux set-environment ENGAGEMENT "$root"

panes="$(tmux display-message -p '#{window_panes}')"
if [[ "$panes" -gt 1 ]]; then
	left="$(tmux new-window -P -F '#{pane_id}' -n "$(basename "$root")" -c "$root")"
else
	left="$(tmux display-message -p '#{pane_id}')"
fi

# Right column: 40% of the window, but never narrower than RIGHT_MIN columns. The default
# 88 is dotfiles-nvim's colorcolumn=80 plus its gutter (4 for line numbers, 2 for the
# always-on sign column) and a little slack, so a full 80-column line and the column
# marker both fit. On a small screen the shell pane gives up the difference.
# WORKBENCH_RIGHT_MIN overrides it.
RIGHT_MIN="${WORKBENCH_RIGHT_MIN:-88}"
win_w="$(tmux display-message -p -t "$left" '#{window_width}')"
right_w=$((win_w * 40 / 100))
((right_w < RIGHT_MIN)) && right_w="$RIGHT_MIN"
ref_pane="$(tmux split-window -h -l "$right_w" -t "$left" -P -F '#{pane_id}' -c "$root" "$ref_cmd")"
tmux split-window -v -l 50% -t "$ref_pane" -c "$root" "$notes_cmd"
tmux select-pane -t "$left"

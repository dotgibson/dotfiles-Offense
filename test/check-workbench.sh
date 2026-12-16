#!/usr/bin/env bash
# test/check-workbench.sh
# ──────────────────────────────────────────────────────────────────────────────
# WORKBENCH — do the handbook fold keys and the three-pane layout still do what the
# docs say?
#
#   1. offensive/nvim/handbook.lua, on every field reference: opens with every section
#      closed, F2 opens the section under the cursor with its prose still folded, F4
#      shows the prose, F3 closes all / opens all, and a closed section's fold line
#      shows the section TITLE, not the `++++` marker.
#   2. offensive/tmux/tmux-workbench.sh, in a PRIVATE tmux server (-L, never yours):
#      a single-pane window splits into shell | handbook / notes with the box's notes.md
#      and $ENGAGEMENT set; a split window gets a NEW window instead; outside a box, and
#      for an unknown handbook, it refuses.
#
# A leg whose tool is absent (nvim, tmux) is SKIPPED and says so; a skip is not a pass.
# Usage: test/check-workbench.sh        exit 0 = all pass, 1 = a failure
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VIEW="$ROOT/offensive/nvim/handbook.lua"
WB="$ROOT/offensive/tmux/tmux-workbench.sh"
TMP="$(mktemp -d)"
SOCK="wbtest$$"
cleanup() {
	tmux -L "$SOCK" kill-server 2>/dev/null || true
	rm -rf "$TMP"
}
trap cleanup EXIT

pass=0 fail=0
ok() {
	printf '  \033[32m✓\033[0m %s\n' "$1"
	pass=$((pass + 1))
}
bad() {
	printf '  \033[31m✗\033[0m %s\n' "$1"
	fail=$((fail + 1))
}

echo ":: workbench — handbook fold keys"
if ! command -v nvim >/dev/null 2>&1; then
	echo "  - SKIP: nvim not installed"
else
	# The probe drives the real mappings and writes one line per assertion.
	cat >"$TMP/probe.lua" <<'EOF'
local out = io.open(os.getenv("PROBE_OUT"), "w")
local function key(k)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end
local function closed_starts()
	local n = 0
	for l = 1, vim.fn.line("$") do
		if vim.fn.foldclosed(l) == l then n = n + 1 end
	end
	return n
end
local marks = {}
for l = 1, vim.fn.line("$") do
	if vim.fn.getline(l) == string.rep("+", 40) then table.insert(marks, l) end
end
out:write("fdm " .. vim.wo.foldmethod .. "\n")
out:write("sections " .. #marks .. " closed_on_open " .. closed_starts() .. "\n")
local first = marks[1]
local ft = vim.fn.foldtextresult(first)
out:write("foldtext_has_title " .. tostring(ft:find(vim.trim(vim.fn.getline(first - 1)), 1, true) ~= nil) .. "\n")
-- F2 on the first section opens it
vim.fn.cursor(first, 1)
key("<F2>")
out:write("f2_opens " .. tostring(vim.fn.foldclosed(first) == -1) .. "\n")
-- any prose fold (level 2) inside it is still closed
local prose_closed, prose_seen = true, false
local l = first + 1
while l <= vim.fn.line("$") and vim.fn.getline(l) ~= string.rep("/", 40) do
	if vim.fn.foldlevel(l) == 2 then
		prose_seen = true
		if vim.fn.foldclosed(l) == -1 then prose_closed = false end
	end
	l = l + 1
end
out:write("prose_seen " .. tostring(prose_seen) .. " prose_closed " .. tostring(prose_closed) .. "\n")
key("<F4>")
local shown = true
l = first + 1
while l <= vim.fn.line("$") and vim.fn.getline(l) ~= string.rep("/", 40) do
	if vim.fn.foldclosed(l) ~= -1 then shown = false end
	l = l + 1
end
out:write("f4_shows " .. tostring(shown) .. "\n")
key("<F3>") -- one section open → close all
out:write("f3_close_all " .. tostring(closed_starts() >= #marks and vim.fn.foldclosed(first) == first) .. "\n")
key("<F3>") -- all closed → open all
out:write("f3_open_all " .. tostring(closed_starts() == 0) .. "\n")
vim.cmd("normal! gg")
vim.fn.cursor(first, 1)
key("<F2>")
out:write("f2_closes " .. tostring(vim.fn.foldclosed(first) == first) .. "\n")
out:close()
vim.cmd("qa!")
EOF
	for ref in hacktheplanet activedirectory ippsec exploitdev evasion c2 cloud; do
		f="$ROOT/offensive/$ref"
		[[ -f "$f" ]] || {
			bad "$ref: missing"
			continue
		}
		PROBE_OUT="$TMP/$ref.out" nvim --clean --headless -R -c "luafile $VIEW" -c "luafile $TMP/probe.lua" "$f" >/dev/null 2>&1 || true
		r="$TMP/$ref.out"
		[[ -s "$r" ]] || {
			bad "$ref: probe produced nothing"
			continue
		}
		grep -q '^fdm expr$' "$r" && ok "$ref: handbook view applied" || bad "$ref: foldmethod is not expr"
		read -r _ n _ c < <(grep '^sections' "$r")
		[[ "$n" -gt 0 && "$c" -ge "$n" ]] && ok "$ref: opens with all $n sections closed" || bad "$ref: $c closed of $n sections"
		grep -q '^foldtext_has_title true' "$r" && ok "$ref: closed section shows its title" || bad "$ref: fold line lacks the title"
		grep -q '^f2_opens true' "$r" && ok "$ref: F2 opens the section" || bad "$ref: F2 did not open"
		if grep -q '^prose_seen true' "$r"; then
			grep -q 'prose_closed true' "$r" && ok "$ref: prose stays folded in an opened section" || bad "$ref: prose open on F2"
		fi
		grep -q '^f4_shows true' "$r" && ok "$ref: F4 shows the prose" || bad "$ref: F4 left folds closed"
		grep -q '^f3_close_all true' "$r" && ok "$ref: F3 closes all" || bad "$ref: F3 close-all"
		grep -q '^f3_open_all true' "$r" && ok "$ref: F3 opens all" || bad "$ref: F3 open-all"
		grep -q '^f2_closes true' "$r" && ok "$ref: F2 closes the section" || bad "$ref: F2 did not close"
	done
fi

echo ":: workbench — tmux layout"
if ! command -v tmux >/dev/null 2>&1; then
	echo "  - SKIP: tmux not installed"
else
	H="$TMP/home"
	mkdir -p "$H/labs/forest/scope" "$H/labs/forest/recon" "$H/nobox"
	: >"$H/labs/forest/scope/scope.txt"
	ln -s "$ROOT/offensive/hacktheplanet" "$H/hacktheplanet"
	ln -s "$ROOT/offensive/activedirectory" "$H/ad"
	# A stub stands in for nvim in the panes (it just sleeps), so this leg needs no
	# editor and the panes stay alive long enough to inspect.
	mkdir -p "$TMP/bin"
	printf '#!/bin/sh\nexec sleep 60\n' >"$TMP/bin/nvim"
	chmod +x "$TMP/bin/nvim"
	tm() { tmux -L "$SOCK" "$@"; }
	HOME="$H" PATH="$TMP/bin:$PATH" tm -f /dev/null new-session -d -s t -x 200 -y 50 -c "$H/labs/forest/recon"
	tm set-option -g default-command "exec sleep 600"
	# run-shell output goes to an attached client, and there is none — so the exit code
	# comes back through a file.
	run() {
		rm -f "$TMP/rc"
		tm run-shell -t t "HOME='$H' PATH='$TMP/bin:$PATH' '$WB' $* 2>/dev/null; echo rc=\$? >'$TMP/rc'"
		cat "$TMP/rc" 2>/dev/null || echo "rc=none"
	}

	out="$(run htp "'$H/labs/forest/recon'")"
	sleep 0.5
	[[ "$out" == *rc=0* ]] && ok "splits from inside the box (found via scope/scope.txt)" || bad "layout failed: $out"
	[[ "$(tm display-message -p -t t:0 '#{window_panes}')" == 3 ]] && ok "three panes" || bad "pane count $(tm display-message -p -t t:0 '#{window_panes}')"
	starts="$(tm list-panes -t t:0 -F '#{pane_start_command}')"
	[[ "$starts" == *hacktheplanet* && "$starts" == *handbook.lua* ]] && ok "handbook pane: hacktheplanet with the fold view" || bad "handbook pane: $starts"
	[[ "$starts" == *labs/forest/notes.md* ]] && ok "notes pane: the box's notes.md" || bad "notes pane: $starts"
	[[ -f "$H/labs/forest/notes.md" ]] && ok "notes.md created when missing" || bad "notes.md not created"
	[[ "$(tm show-environment -t t ENGAGEMENT)" == "ENGAGEMENT=$H/labs/forest" ]] && ok "session \$ENGAGEMENT set to the box" || bad "ENGAGEMENT: $(tm show-environment -t t ENGAGEMENT)"
	[[ "$(tm display-message -p -t t:0 '#{pane_index}')" == 0 ]] && ok "focus left on the shell pane" || bad "focus moved off the shell"
	lw="$(tm display-message -p -t t:0.0 '#{pane_width}')"
	[[ "$lw" -ge 110 && "$lw" -le 130 ]] && ok "shell pane ~60% wide on a wide window ($lw/200)" || bad "shell pane width $lw/200"

	# A small (laptop) window: 40% would be 56 columns, so the right column holds 88
	# (colorcolumn 80 + nvim's gutter) and the shell pane takes the rest.
	tm new-session -d -s small -x 140 -y 40 -c "$H/labs/forest/recon"
	rm -f "$TMP/rc"
	tm run-shell -t small "HOME='$H' PATH='$TMP/bin:$PATH' '$WB' htp '$H/labs/forest' 2>/dev/null; echo rc=\$? >'$TMP/rc'"
	sleep 0.5
	rw="$(tm display-message -p -t small:0.1 '#{pane_width}')"
	[[ "$rw" -ge 88 ]] && ok "small window: right column keeps >= 88 columns ($rw/140)" || bad "small window: right column only $rw/140"
	tm kill-session -t small

	out="$(run ad "'$H/labs/forest'")"
	sleep 0.5
	[[ "$(tm list-windows -t t | wc -l)" -eq 2 ]] && ok "an already-split window gets a NEW window" || bad "did not open a new window"
	[[ "$(tm list-panes -t t:1 -F '#{pane_start_command}')" == *"/ad"* ]] && ok "workbench ad opens the AD handbook" || bad "ad handbook not opened"

	out="$(run htp "'$H/nobox'")"
	[[ "$out" == *rc=1* ]] && ok "refuses outside a lab/engagement" || bad "ran outside a box: $out"
	out="$(run nosuch "'$H/labs/forest'")"
	[[ "$out" == *rc=1* ]] && ok "refuses an unknown handbook" || bad "accepted an unknown handbook: $out"
fi

echo
if ((fail > 0)); then
	echo "✗ workbench: $fail failed, $pass passed"
	exit 1
fi
echo "✓ workbench: $pass passed"

-- offensive/nvim/handbook.lua — the reading view for the seven vim-folded field references
-- (htp / xdev / evade / ipp / ad / c2 / cloud) and the workbench's handbook pane.
--
-- Loaded by `_ref_open` (offensive/offensive.zsh) and tmux-workbench.sh as
--   nvim -R -c "luafile <this file>" ~/hacktheplanet
-- so it touches ONLY the handbook buffer it is opened on. Nothing here is global editor
-- config: that belongs to dotfiles-nvim, and Core vendors it in. The references stay
-- readable in plain vim too, through their own `fdm=marker` modeline.
--
-- WHAT IT ADDS. The modeline folds each `++++` … `////` section, but an OPEN section is
-- still a wall of `#` prose with the commands buried in it. This replaces the marker folds
-- with an equivalent expression that has a second level: every run of 2+ comment lines
-- inside a section becomes its own nested fold. Then:
--
--   F2   open/close the section the cursor is in
--   F3   close every section, or open them all when they are all closed
--   F4   hide/show the explanation lines: each prose run collapses to one
--        "▸ N lines of notes" row, so the commands in an open section sit together
--
-- Closed sections show their TITLE (the line above the `++++` marker), not the marker.
-- zM / zR (close all / open all, prose included) and za keep their usual meaning.
--
-- WHY NOT JUST `fdm=marker`. Marker folds have one level per marker pair and the files
-- have no inner markers; adding them by hand to 1,300 lines of prose would be a
-- maintenance tax on every edit. The levels are computed once at load from the same
-- markers, so the files do not change.
--
-- nvim-ufo. dotfiles-nvim makes ufo the sole fold owner, and ufo replaces any
-- non-marker foldmethod with its own manual folds — `disableFold` alone does NOT stop
-- that (measured: foldmethod came back `manual`), so this buffer is DETACHED from ufo
-- before foldmethod=expr is set. pcall'd: no ufo, nothing to do.

local buf = vim.api.nvim_get_current_buf()
-- This script's own path, so a jump command (below) can re-apply the view to
-- the reference it opens. Loaded as `luafile <path>`, so source is "@<path>".
local SELF = debug.getinfo(1, "S").source:sub(2)
local OPEN_MARK = string.rep("+", 40)
local CLOSE_MARK = string.rep("/", 40)

-- ── fold levels, computed once (the buffer is read-only in the daily path) ──
local function compute(lines)
  local lv, title = {}, {}
  local inside = false
  -- pass 1: section membership + comment flags
  local is_c = {}
  for i, l in ipairs(lines) do
    if l == OPEN_MARK then
      inside = true
      title[i] = vim.trim(lines[i - 1] or "")
      lv[i] = ">1"
    elseif l == CLOSE_MARK and inside then
      inside = false
      lv[i] = "<1"
    elseif inside then
      is_c[i] = l:match("^%s*#") ~= nil
      lv[i] = "1"
    else
      lv[i] = "0"
    end
  end
  -- pass 2: a run of 2+ comment lines inside a section becomes a level-2 fold.
  -- Explicit ">2"/"<2" so two prose runs split only by a blank line stay two folds,
  -- and a lone comment line is never folded (one line hides nothing).
  local i, n = 1, #lines
  while i <= n do
    if is_c[i] then
      local j = i
      while j + 1 <= n and is_c[j + 1] do
        j = j + 1
      end
      if j > i then
        lv[i] = ">2"
        for k = i + 1, j - 1 do
          lv[k] = "2"
        end
        lv[j] = "<2"
      end
      i = j + 1
    else
      i = i + 1
    end
  end
  return lv, title
end

local levels, titles = compute(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
vim.b[buf].handbook_titles = titles

_G.HandbookFoldExpr = function(lnum)
  return levels[lnum] or "="
end

_G.HandbookFoldText = function()
  local s, e = vim.v.foldstart, vim.v.foldend
  local n = e - s + 1
  if vim.v.foldlevel >= 2 then
    return string.format("    ▸ %d lines of notes", n)
  end
  local t = (vim.b.handbook_titles or {})[s]
  if t == nil or t == "" then
    t = vim.fn.getline(s + 1)
  end
  return string.format("▸ %s  (%d lines)", t, n)
end

-- Window-local, so it is (re)applied to every window that shows the buffer. ufo
-- re-attaches on BufWinEnter (e.g. `:b#` back to the handbook), so detach each time too.
local function apply(win)
  pcall(function()
    require("ufo").detach(buf)
  end)
  local wo = vim.wo[win]
  wo.foldmethod = "expr"
  wo.foldexpr = "v:lua.HandbookFoldExpr(v:lnum)"
  wo.foldtext = "v:lua.HandbookFoldText()"
  wo.foldenable = true
  wo.foldminlines = 1
  wo.fillchars = "fold: "
end

-- ── syntax: make a comment look like a comment ──
-- The references carry no filetype, so nvim paints them one flat colour and a
-- `#` note is indistinguishable from a runnable command. This is a tiny
-- BUFFER-LOCAL syntax (not a filetype, nothing global): `#` lines dim to
-- Comment, the `<fill-this-in>` tokens get their own colour so they stand out,
-- and the section markers fade. Commands keep the normal foreground, so the
-- line you copy is the bright one. pcall'd: a syntax error must never stop the
-- fold view above from applying.
local function highlight()
  pcall(function()
    vim.cmd("syntax clear")
    -- tokens you substitute: <ip_address>, <NThash>, <rid>/<sid>, …
    vim.cmd([[syntax match hbFill /<[A-Za-z][A-Za-z0-9_./-]*>/ containedin=ALL]])
    -- a whole-line note (this also covers the `# companion:gen` markers)
    vim.cmd([[syntax match hbComment /^\s*#.*$/ contains=hbFill]])
    -- a trailing `# note` after a command
    vim.cmd([[syntax match hbComment /\s#\s.*$/ contains=hbFill]])
    -- the ++++ / //// section markers, when a section is open
    vim.cmd([[syntax match hbMarker /^\(+\{40}\|\/\{40}\)$/]])
    vim.cmd("highlight default link hbComment Comment")
    vim.cmd("highlight default link hbFill Special")
    vim.cmd("highlight default link hbMarker NonText")
  end)
end

-- ── jump to another reference without leaving the editor ──
-- The references cross-link each other ("domain user? -> ~/ad"), but ~/ad is a
-- SHELL function, unreachable from inside this (read-only) buffer. So expose the
-- same jump as a buffer-local command: `:Ad` (or `:ad`) opens that reference in
-- this pane with the same fold+syntax view, which is what `workbench` wants —
-- migrate files in place, never leave nvim. Re-created on each file because the
-- command is buffer-local and the jump re-runs this script on the new buffer.
local JUMPS = {
  Htp = "hacktheplanet", Ad = "ad", C2 = "c2", Cloud = "cloud",
  Evade = "evasion", Xdev = "exploitdev", Ipp = "ippsec",
}
local function nav()
  for name, file in pairs(JUMPS) do
    pcall(vim.api.nvim_buf_create_user_command, buf, name, function()
      vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.expand("~/" .. file)))
      vim.cmd("luafile " .. vim.fn.fnameescape(SELF))
    end, { desc = "handbook: open ~/" .. file })
    -- so `:ad` works, not only `:Ad` (user commands must start uppercase)
    pcall(vim.cmd, "cnoreabbrev <buffer> " .. name:lower() .. " " .. name)
  end
end

-- Start like the modeline did (every section closed); prose hidden inside a section
-- once it is opened, which is the point of the whole view.
apply(vim.api.nvim_get_current_win())
vim.wo.foldlevel = 0
vim.cmd("normal! zX")
highlight()
nav()

vim.api.nvim_create_autocmd("BufWinEnter", {
  buffer = buf,
  callback = function()
    vim.schedule(function()
      -- 'foldlevelstart' (99 in dotfiles-nvim) resets foldlevel on re-entry, so
      -- come back the way the file opens: every section closed.
      local win = vim.api.nvim_get_current_win()
      apply(win)
      vim.wo[win].foldlevel = 0
      highlight()
    end)
  end,
})

-- prose state is tracked per buffer so F2 opening a section respects it
vim.b[buf].handbook_prose = false

local function map(lhs, fn, desc)
  vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = desc })
end

-- F2: the section under the cursor. On a prose fold, act on the enclosing section.
map("<F2>", function()
  local l = vim.fn.line(".")
  if vim.fn.foldlevel(l) >= 2 then
    -- jump to the section's opening line so zc/zo target level 1, then come back
    local start = vim.fn.search("^" .. OPEN_MARK .. "$", "bnW")
    if start > 0 then
      l = start
    end
  end
  if vim.fn.foldclosed(l) ~= -1 then
    vim.cmd(l .. "foldopen")
    if vim.b[buf].handbook_prose then
      vim.cmd("silent! " .. l .. "," .. vim.fn.foldclosedend(l) .. "foldopen!")
    end
  else
    vim.cmd(l .. "foldclose")
  end
end, "Handbook: open/close this section")

-- F3: all sections. Closed if any is open; else open all (honouring the prose state).
map("<F3>", function()
  local any_open = false
  for l, v in pairs(levels) do
    if v == ">1" and vim.fn.foldclosed(l) == -1 then
      any_open = true
      break
    end
  end
  if any_open then
    vim.wo.foldlevel = 0
  else
    vim.wo.foldlevel = vim.b[buf].handbook_prose and 2 or 1
  end
end, "Handbook: close all / open all sections")

-- F4: show/hide the explanation lines inside every open section.
map("<F4>", function()
  local show = not vim.b[buf].handbook_prose
  vim.b[buf].handbook_prose = show
  local view = vim.fn.winsaveview()
  for l, v in pairs(levels) do
    if v == ">2" then
      -- only touch prose folds whose section is open
      local sec = l
      while sec > 0 and levels[sec] ~= ">1" do
        sec = sec - 1
      end
      if sec > 0 and vim.fn.foldclosed(sec) == -1 then
        vim.cmd("silent! " .. l .. (show and "foldopen" or "foldclose"))
      end
    end
  end
  vim.fn.winrestview(view)
  vim.api.nvim_echo({ { show and "notes shown (F4 hides)" or "notes hidden (F4 shows)", "Comment" } }, false, {})
end, "Handbook: hide/show the explanation lines")

-- zM / zR keep working as the file header says. dotfiles-nvim maps them globally to
-- nvim-ufo, which this buffer is detached from, so shadow them with the native meaning.
map("zM", function()
  vim.wo.foldlevel = 0
end, "Close all folds")
map("zR", function()
  vim.wo.foldlevel = 2
end, "Open all folds")

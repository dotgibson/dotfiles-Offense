-- offensive/nvim/handbook.lua — the reading view for the seven vim-folded field references
-- (htp / xdev / evade / ipp / ad / c2 / cloud) and the workbench's handbook pane.
--
-- Loaded by `_ref_open` (offensive/offensive.zsh) as
--   nvim -R -c "luafile <this file>" ~/hacktheplanet
-- and by tmux-workbench.sh on the box's own filled copy (<box>/hacktheplanet.filled,
-- writable), so it touches ONLY the handbook buffer it is opened on. Nothing here is global editor
-- config: that belongs to dotfiles-nvim, and Core vendors it in. The references stay
-- readable in plain vim too, through their own `fdm=marker` modeline.
--
-- WHAT IT ADDS. The modeline folds each `++++` … `////` section, but an OPEN section is
-- still a wall of `#` prose with the commands buried in it. This replaces the marker folds
-- with an equivalent expression that has a second level: every run of 3+ comment lines
-- inside a section that also holds commands becomes its own nested fold (a section that
-- is all notes stays readable when opened). Then:
--
--   F2   open what is folded under the cursor (a section, or a note inside one);
--        on open text, close the section around it
--   F3   close every section, or open them all when they are all closed
--   F4   hide/show the explanation lines: each prose run collapses to one
--        row showing its first words, so the commands in an open section sit together
--   F5   (in a box's filled copy) ask for the target's hostname and domain once you
--        have enumerated them, fill every <hostname>/<domain> in this file, save them
--        to the box's scope/scope.txt, and fill the box's other handbook copies too
--
-- Closed sections show their TITLE (the line above the `++++` marker), not the marker.
-- zM / zR (close all / open all, prose included) and za keep their usual meaning.
--
-- WHY NOT JUST `fdm=marker`. Marker folds have one level per marker pair and the files
-- have no inner markers; adding them by hand to 1,300 lines of prose would be a
-- maintenance tax on every edit. The levels are computed from the same markers (at load
-- and after each edit), so the files do not change.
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

-- ── fold levels ──
-- Recomputed on every edit (below): the workbench opens a filled copy that is yours
-- to write in, and the table is indexed by line number.
local MIN_PROSE = 3 -- a shorter run hides too little to be worth a fold row
local function compute(lines)
  local lv, title = {}, {}
  local inside, sec = false, 0
  -- pass 1: section membership, comment flags, and which sections hold a command
  local is_c, sec_of, has_cmd = {}, {}, {}
  for i, l in ipairs(lines) do
    if l == OPEN_MARK then
      inside = true
      sec = sec + 1
      title[i] = vim.trim(lines[i - 1] or "")
      lv[i] = ">1"
    elseif l == CLOSE_MARK and inside then
      inside = false
      lv[i] = "<1"
    elseif inside then
      is_c[i] = l:match("^%s*#") ~= nil
      sec_of[i] = sec
      if not is_c[i] and l:match("%S") then
        has_cmd[sec] = true
      end
      lv[i] = "1"
    else
      lv[i] = "0"
    end
  end
  -- pass 2: a run of MIN_PROSE+ comment lines becomes a level-2 fold — but only in a
  -- section that has a command for the prose to make way for. A section that is ALL
  -- notes (most of ippsec, the method parts of c2/evasion) would otherwise open onto a
  -- single "▸ N lines" row and look empty. Explicit ">2"/"<2" so two runs split by a
  -- blank line stay two folds.
  local i, n = 1, #lines
  while i <= n do
    if is_c[i] then
      local j = i
      while j + 1 <= n and is_c[j + 1] do
        j = j + 1
      end
      if j - i + 1 >= MIN_PROSE and has_cmd[sec_of[i]] then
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

local levels, titles
local function refresh()
  levels, titles = compute(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  vim.b[buf].handbook_titles = titles
end
refresh()

_G.HandbookFoldExpr = function(lnum)
  return levels[lnum] or "="
end

_G.HandbookFoldText = function()
  local s, e = vim.v.foldstart, vim.v.foldend
  local n = e - s + 1
  if vim.v.foldlevel >= 2 then
    -- show the note's first words, so a closed note still says what it is about
    local first = vim.trim(vim.fn.getline(s))
    if vim.fn.strdisplaywidth(first) > 60 then
      first = vim.fn.strcharpart(first, 0, 57) .. "…"
    end
    return string.format("    %s  ▸ +%d lines", first, n - 1)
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
  Htp = "hacktheplanet",
  Ad = "ad",
  C2 = "c2",
  Cloud = "cloud",
  Evade = "evasion",
  Xdev = "exploitdev",
  Ipp = "ippsec",
}
-- Inside a lab or engagement the jump opens that box's FILLED copy (made on first use by
-- tmux-workbench.sh --fill, same as prefix+W), so :ad from the workbench lands on an ad
-- with the box's IP already in it. Outside one it opens the read-only reference.
local FILL = vim.fn.fnamemodify(SELF, ":h:h") .. "/tmux/tmux-workbench.sh"
local function target(name)
  local here = vim.fn.expand("%:p:h")
  if vim.fn.executable(FILL) == 1 then
    local out = vim.fn.systemlist({ FILL, "--fill", name:lower(), here })
    if vim.v.shell_error == 0 and out[1] and vim.fn.filereadable(out[1]) == 1 then
      return out[1], false
    end
  end
  return vim.fn.expand("~/" .. JUMPS[name]), true
end
local function nav()
  for name, file in pairs(JUMPS) do
    pcall(vim.api.nvim_buf_create_user_command, buf, name, function()
      local path, readonly = target(name)
      vim.cmd((readonly and "view " or "edit ") .. vim.fn.fnameescape(path))
      vim.cmd("luafile " .. vim.fn.fnameescape(SELF))
    end, { desc = "handbook: open " .. file .. " (this box's filled copy when in one)" })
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

-- The filled copy is editable, and the levels are indexed by line: recompute them after
-- an edit so the folds below it do not shift by the lines you added.
vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
  buffer = buf,
  callback = refresh,
})

-- prose state is tracked per buffer so F2 opening a section respects it
vim.b[buf].handbook_prose = false

local function map(lhs, fn, desc)
  vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = desc })
end

-- F2: open whatever is folded under the cursor — a closed section, or a closed note
-- inside an open one. On open text, close the section around it. (It used to jump to
-- the section on a note row, so F2 on "▸ +N lines" closed the section instead of
-- opening the note.)
map("<F2>", function()
  local l = vim.fn.line(".")
  local closed = vim.fn.foldclosed(l)
  if closed ~= -1 then
    vim.cmd(closed .. "foldopen")
    if levels[closed] == ">1" and vim.b[buf].handbook_prose then
      vim.cmd("silent! " .. closed .. "," .. vim.fn.foldclosedend(closed) .. "foldopen!")
    end
    return
  end
  -- open text: find the section's opening line and close that fold
  local start = l
  while start > 0 and levels[start] ~= ">1" do
    if levels[start] == "<1" and start ~= l then
      return -- between sections: nothing to close
    end
    start = start - 1
  end
  if start > 0 then
    vim.cmd(start .. "foldclose")
  end
end, "Handbook: open what is folded here / close this section")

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

-- F5: fill in what enumeration found. mklab knows the IP but not the hostname or the
-- domain, so those stay tokens until you learn them; this asks once and fills them
-- everywhere. Only in a box's filled copy: the tracked reference is public, and a real
-- name typed into it would be published on the next commit.
local function find_scope()
  local dir = vim.fn.expand("%:p:h")
  while dir ~= "" and dir ~= "/" do
    if vim.fn.filereadable(dir .. "/scope/scope.txt") == 1 then
      return dir
    end
    dir = vim.fn.fnamemodify(dir, ":h")
  end
end
local function scope_get(lines, label)
  for _, l in ipairs(lines) do
    local v = l:match("^%s*" .. label .. "%s*:%s*(.-)%s*$")
    if v then
      return (v:gsub("%s*#.*$", ""))
    end
  end
  return ""
end
local function scope_set(lines, label, value)
  local line = string.format("%-11s: %s", label, value)
  for i, l in ipairs(lines) do
    if l:match("^%s*" .. label .. "%s*:") then
      lines[i] = line
      return
    end
  end
  -- no such line (a lab made before mklab wrote one): add it above IN SCOPE, outside it
  for i, l in ipairs(lines) do
    if l:match("^%s*IN SCOPE%s*:") then
      table.insert(lines, i, line)
      return
    end
  end
  table.insert(lines, line)
end
local function fill()
  if not vim.fn.expand("%:t"):match("%.filled$") then
    vim.notify("F5 fills a box's copy (prefix+W opens one) — never the public reference", vim.log.levels.WARN)
    return
  end
  local root = find_scope()
  if not root then
    vim.notify("no scope/scope.txt above this file — not inside a lab or engagement", vim.log.levels.WARN)
    return
  end
  local scope = root .. "/scope/scope.txt"
  local lines = vim.fn.readfile(scope)
  local got = {}
  for _, f in ipairs({
    { "HOSTNAME", "hostname", "Hostname (e.g. forest): " },
    { "DOMAIN", "domain", "Domain (e.g. htb.local): " },
  }) do
    local ok, v = pcall(vim.fn.input, f[3], scope_get(lines, f[1]))
    if not ok then
      return -- <Esc>/<C-c>: change nothing
    end
    v = vim.trim(v)
    if v ~= "" then
      if not v:match("^[%w%.%-_]+$") then
        vim.notify(f[1] .. ": '" .. v .. "' is not a host or domain name — skipped", vim.log.levels.WARN)
      else
        got[#got + 1] = { label = f[1], token = "<" .. f[2] .. ">", value = v }
        scope_set(lines, f[1], v)
      end
    end
  end
  if #got == 0 then
    return
  end
  vim.fn.writefile(lines, scope)
  -- this buffer: substitute in place (undoable with u), then save
  local view = vim.fn.winsaveview()
  local n = 0
  for _, g in ipairs(got) do
    local before = vim.fn.searchcount({ pattern = vim.fn.escape(g.token, "\\/.*$^~[]"), maxcount = 0 }).total or 0
    n = n + before
    vim.cmd("silent! keeppatterns %s/" .. vim.fn.escape(g.token, "/") .. "/" .. g.value .. "/g")
  end
  vim.fn.winrestview(view)
  vim.cmd("silent! write")
  refresh()
  -- the box's other filled copies pick the new values up from scope.txt
  if vim.fn.executable(FILL) == 1 then
    local me = vim.fn.expand("%:p")
    for _, other in ipairs(vim.fn.glob(root .. "/*.filled", false, true)) do
      if other ~= me then
        local book = ({
          hacktheplanet = "htp",
          activedirectory = "ad",
          ippsec = "ipp",
          exploitdev = "xdev",
          evasion = "evade",
          c2 = "c2",
          cloud = "cloud",
        })[vim.fn.fnamemodify(other, ":t:r")]
        if book then
          vim.fn.system({ FILL, "--fill", book, root })
        end
      end
    end
  end
  local ip = scope_get(lines, "IN SCOPE"):match("^[%d%.]+") or "<ip_address>"
  local names = {}
  for _, g in ipairs(got) do
    names[#names + 1] = g.value
  end
  vim.api.nvim_echo({
    { string.format("filled %d field(s); saved to scope.txt. For name resolution:\n", n), "Comment" },
    { string.format("echo '%s %s' | sudo tee -a /etc/hosts", ip, table.concat(names, " ")), "Special" },
  }, true, {})
end
map("<F5>", fill, "Handbook: fill in the hostname/domain you found")
pcall(vim.api.nvim_buf_create_user_command, buf, "Fill", fill, { desc = "handbook: fill hostname/domain" })

-- zM / zR keep working as the file header says. dotfiles-nvim maps them globally to
-- nvim-ufo, which this buffer is detached from, so shadow them with the native meaning.
map("zM", function()
  vim.wo.foldlevel = 0
end, "Close all folds")
map("zR", function()
  vim.wo.foldlevel = 2
end, "Open all folds")

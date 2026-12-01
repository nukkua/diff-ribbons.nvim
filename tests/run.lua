vim.opt.rtp:prepend(vim.fn.getcwd())
vim.o.columns = 120
local api = vim.api
local ribbons = require("diff_ribbons")
local ns = api.nvim_get_namespaces().diff_ribbons

local function eq(a, b)
  assert(vim.deep_equal(a, b), "expected " .. vim.inspect(b) .. ", got " .. vim.inspect(a))
end

local function wait_for(f)
  assert(vim.wait(1000, f, 10), "timed out waiting for ribbons")
end

local function pane(lines)
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.cmd.diffthis()
  return api.nvim_get_current_win(), api.nvim_get_current_buf()
end

local function pair(old, new)
  vim.cmd.tabnew()
  local before, old_buf = pane(old)
  vim.cmd("rightbelow vnew")
  local after, new_buf = pane(new)
  return before, after, old_buf, new_buf
end

local function gutter()
  local win = api.nvim_tabpage_list_wins(0)[2]
  assert(win and not vim.wo[win].diff, "no central gutter")
  return win, api.nvim_win_get_buf(win)
end

local function marks(buf, group)
  local name = "DiffRibbons" .. group
  return vim.tbl_filter(function(m)
    local d = m[4]
    return d.hl_group == name or (d.virt_text and vim.startswith(d.virt_text[1][2], name))
  end,
    api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true }))
end

local function filler()
  return vim.tbl_contains(vim.split(vim.o.diffopt, ","), "filler")
end

local function moved_pair()
  local old = { "start", "local function moved()", "  work()", "end" }
  local new = { "start" }
  for i = 1, 8 do
    old[#old + 1], new[#new + 1] = "unchanged " .. i, "unchanged " .. i
  end
  vim.list_extend(new, { "  local function moved()", "    work()", "  end" })
  return pair(old, new)
end

do
  local find_moves = require("diff_ribbons.moves")
  local source = { "gone", "  alpha", "", "  beta", "gamma", "stable" }
  local destination = { "stable", "alpha ", " ", "beta", "gamma", "added" }
  eq(find_moves(source, destination, { { 1, 5, 0, 0 }, { 6, 0, 2, 5 } }), { { 2, 4, 2, 4 } })
  eq(find_moves(source, destination, { { 2, 3, 0, 0 }, { 6, 0, 2, 3 } }), {})
  eq(find_moves(source, destination, { { 1, 6, 1, 6 } }), {})
  local repeated = vim.list_extend(vim.deepcopy(destination), { "alpha", "", "beta", "gamma" })
  eq(find_moves(source, repeated, { { 1, 5, 0, 0 }, { 6, 0, 2, 9 } }), {})
end

do
  local kitty = require("diff_ribbons.kitty")
  local support = kitty.supports_terminal
  local wezterm = { TERM = "xterm-256color", TERM_PROGRAM = "WezTerm", WEZTERM_PANE = "0" }
  eq(support({ TERM = "xterm-kitty", KITTY_WINDOW_ID = "1" }), true)
  eq(support(wezterm), true)
  eq(support(vim.tbl_extend("force", wezterm, { TERM = "wezterm" })), true)
  eq(support(vim.tbl_extend("force", wezterm, { TERM = "screen-256color" })), false)
  for _, key in ipairs({ "TMUX", "STY", "SSH_CONNECTION" }) do
    eq(support(vim.tbl_extend("force", wezterm, { [key] = "1" })), false)
  end
  eq(support({ TERM = "xterm-256color", TERM_PROGRAM = "Konsole" }), false)
  eq(support({ TERM = "xterm-kitty" }), false)
  eq(kitty.cell_size(), nil)
  eq(kitty.target(), nil)
  eq({ kitty.tmux_size("xterm-kitty|1|10|21|on|3.5a\n") }, { 10, 21 })
  eq({ kitty.tmux_size("xterm-kitty|1|10|21||3.2a") }, { 10, 21 })
  eq(select(3, kitty.tmux_size("xterm-kitty|1|10|21|off|3.5a")), "tmux allow-passthrough is not on")
  for _, info in ipairs({ "xterm-kitty|1|10|21|off|3.5a", "xterm-kitty|1|10|21||3.5a",
    "xterm-kitty|2|10|21|on|3.5a", "xterm-256color|1|10|21|on|3.5a", "xterm-kitty|1|0|21|on|3.5a" }) do
    eq(kitty.tmux_size(info), nil)
  end
  eq(kitty.tmux_wrap("\27_Gtest;\27\\"), "\27Ptmux;\27\27_Gtest;\27\27\\\27\\")
  local marker = vim.fn.nr2char(0x10eeee)
  eq(kitty.placeholder(2, 3), marker .. vim.fn.nr2char(0x30d) .. marker:rep(2))
  eq(kitty.placeholder(2, 2, 3), marker .. vim.fn.nr2char(0x30d) .. vim.fn.nr2char(0x30e) .. marker)
  eq(kitty.placeholder(999, 3), nil)
  eq(vim.fn.strdisplaywidth(kitty.placeholder(2, 3)), 3)
  eq(kitty.colors(0xa0c0f0), { 0xa0, 0xc0, 0xf0 })
  local color = kitty.colors(0xa0c0f0)
  local fill = string.char(color[1], color[2], color[3], 255)
  local empty = string.char(0, 0, 0, 0)
  local changes = { { 1, 4, 3, 5, group = "change" } }
  local width, height, ch = 28, 54, 9
  local raw = kitty.bitmap(changes, 20, height, 3, 5, ch, { change = color })
  eq(#raw, width * height * 4)
  local function pixel(x, y)
    local i = (y * width + x) * 4 + 1
    return raw:sub(i, i + 3)
  end
  -- No outline: the ribbon's edges are solid fill and the pane areas stay empty.
  eq({ pixel(0, ch), pixel(width - 1, 3 * ch) }, { empty, empty })
  eq({ pixel(3, ch + 1), pixel(3, ch + 3), pixel(3, 4 * ch - 3), pixel(22, 3 * ch + 3), pixel(22, 5 * ch - 2) },
    { fill, fill, fill, fill, fill })
  local antialias = false
  for y = 0, height - 1 do
    for x = 3, 22 do
      local alpha = pixel(x, y):byte(4)
      if alpha > 0 and alpha < 255 then antialias = true end
    end
  end
  assert(antialias, "sloping edges lack pixel coverage")
  local thin = kitty.bitmap({ { 2.5, 2.5, 4, 4, group = "faded" } }, 20, height, 3, 5, ch, { faded = color })
  local function ink_count(image)
    local count = 0
    for i = 4, #image, 4 do
      if image:byte(i) > 0 then count = count + 1 end
    end
    return count
  end
  assert(ink_count(thin) > 0 and ink_count(thin) < ink_count(raw) / 4, "faded pixel band is not a hairline")

  local spans = {
    { 3, 6, 5, 7, group = "change" },
    { 8, 8, 6, 7, group = "change" },
  }
  local row, count = kitty.bounds(spans, 12)
  eq({ row, count }, { 2, 7 })
  eq({ kitty.bounds({}, 1) }, { 0, 0 })
  local full = kitty.bitmap(spans, 20, 12 * ch, 3, 5, ch, { change = color })
  local crop = kitty.bitmap(spans, 20, count * ch, 3, 5, ch, { change = color }, row)
  local row_bytes = width * ch * 4
  assert(crop == full:sub(row * row_bytes + 1, (row + count) * row_bytes), "cropping shifted ribbon pixels")
end

do
  local before, after = pair({ "same", "one", "two", "three", "end" }, { "same", "end" })
  vim.wo[after].number = true
  vim.wo[before].winbar, vim.wo[after].winbar = "HEAD", "local"
  local diffopt = vim.o.diffopt
  local close = assert(ribbons.attach(before, after))
  local gap, buf = gutter()
  wait_for(function() return #marks(buf, "Delete") > 0 end)
  local overlay = api.nvim_tabpage_list_wins(0)[4]
  local config = api.nvim_win_get_config(overlay)
  eq({ config.relative, config.row, config.width, config.height },
    { "editor", api.nvim_win_get_position(gap)[1], api.nvim_win_get_width(gap) + 2, api.nvim_win_get_height(gap) + 1 })
  eq(api.nvim_buf_get_extmarks(buf, ns, { 0, 0 }, { 0, -1 }, {}), {})
  eq({ vim.o.diffopt, vim.wo[after].number }, { diffopt, true })
  assert(api.nvim_win_text_height(after, { start_row = 1, end_row = 1, end_vcol = 0 }).fill > 0)
  for _, mark in ipairs(marks(buf, "Delete")) do
    local virt = mark[4].virt_text
    assert(not virt or not ("▘▝▖▌▞▛▗▚▐▜▙▟"):find(virt[1][1], 1, true), "fallback used compact-mode quadrants")
  end
  close()
  vim.cmd("tabclose!")
end

do
  local saved = api.nvim_get_hl(0, { name = "Normal" })
  api.nvim_set_hl(0, "Normal", { fg = 0xffffff })
  api.nvim_set_hl(0, "DiffRibbonsAdd", { bg = 0x146640 })
  local before, after = pair({ "same", "end" }, { "same", "", "end" })
  local close = assert(ribbons.attach(before, after))
  local _, buf = gutter()
  wait_for(function() return #marks(buf, "Add") > 0 end)
  local partial = false
  for _, mark in ipairs(marks(buf, "Add")) do
    local text = mark[4].virt_text
    if text then
      local char = text[1][1]
      local cp = vim.fn.char2nr(char)
      assert((cp >= 0x2500 and cp <= 0x259f), "taper requires a nonstandard terminal glyph: " .. char)
      if char == "▄" then partial = true end
    end
  end
  assert(partial, "single-line taper jumped from a hairline to a full cell")
  eq(api.nvim_get_hl(0, { name = "DiffRibbonsGutter", link = false }).bg, nil)
  close()
  api.nvim_set_hl(0, "DiffRibbonsAdd", { link = "DiffAdd" })
  api.nvim_set_hl(0, "Normal", saved)
  vim.cmd("tabclose!")
end

do
  local kitty = require("diff_ribbons.kitty")
  local target, send = kitty.target, kitty.send
  local image_ns = api.nvim_get_namespaces().diff_ribbons_images
  local uploaded
  kitty.target = function() return { tmux = true, cw = 10, ch = 20 } end
  kitty.send = function(s, raw, row, col, width, height, output)
    eq(output.tmux, true)
    eq(#raw, width * height * 4)
    uploaded = { row, col, width, height }
    s.virtual_id = 42
    return true
  end
  local before, after, _, after_buf = pair({ "same", "end" }, { "same", "", "end" })
  vim.wo[before].winbar, vim.wo[after].winbar = "HEAD", "local"
  local close = assert(ribbons.attach(before, after, { actions = { apply = function() end, revert = function() end } }))
  local gap, buf = gutter()
  wait_for(function() return uploaded ~= nil end)
  local placement = api.nvim_buf_get_extmarks(buf, image_ns, 0, -1, { details = true })
  local cells = api.nvim_win_get_width(gap) + 2
  eq({ uploaded[2], uploaded[3], uploaded[4] }, { api.nvim_win_get_position(gap)[2] - 1, cells * 10, #placement * 20 })
  eq(placement[1][2], uploaded[1] - api.nvim_win_get_position(gap)[1])
  eq(api.nvim_get_namespaces().diff_ribbons_actions, nil) -- actions draw no clickable labels
  eq(placement[1][3], 0)
  eq(placement[1][4].virt_text[1][1], kitty.placeholder(1, cells))
  api.nvim_buf_set_lines(after_buf, 0, -1, false, { "same", "end" })
  api.nvim_exec_autocmds("TextChanged", { buffer = after_buf })
  wait_for(function() return #api.nvim_buf_get_extmarks(buf, image_ns, 0, -1, {}) == 0 end)
  close()
  kitty.target, kitty.send = target, send
  vim.cmd("tabclose!")
  wait_for(filler)
end

do
  local before, after, base, result = pair({ "one", "old", "tail" }, { "one", "new", "tail" })
  local clicked
  local close = assert(ribbons.attach(after, before, { actions = { apply = function(hunk) clicked = hunk end } }))
  eq(vim.fn.maparg("<LeftMouse>", "n"), "")
  local _, buf = gutter()
  wait_for(function() return #marks(buf, "Change") > 0 end)
  api.nvim_set_current_win(after)
  api.nvim_win_set_cursor(after, { 2, 0 })
  vim.cmd.DiffRibbonsApply()
  eq(clicked, { before = { buf = result, start = 1, count = 1 }, after = { buf = base, start = 1, count = 1 } })
  local local_buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(local_buf, 0, -1, true, { "unrelated", "one", "old", "tail" })
  assert(ribbons.copy_hunk(clicked, local_buf, true))
  eq(api.nvim_buf_get_lines(local_buf, 0, -1, true), { "unrelated", "one", "new", "tail" })
  eq(ribbons.copy_hunk(clicked, local_buf, true), nil)
  assert(ribbons.copy_hunk(clicked, local_buf, false))
  eq(api.nvim_buf_get_lines(local_buf, 0, -1, true), { "unrelated", "one", "old", "tail" })
  api.nvim_buf_delete(local_buf, { force = true })
  close()
  vim.cmd("tabclose!")
end

do
  for _, case in ipairs({
    { { "anchor" }, { "add", "anchor" }, 0, 0, 0, 1, { "add", "anchor", "local" } },
    { { "anchor", "remove" }, { "anchor" }, 1, 1, 1, 0, { "local", "anchor" } },
  }) do
    local before, after, base, result = pair(case[1], case[2])
    local called
    local close = assert(ribbons.attach(before, after, { actions = {
      apply = function(hunk) called = hunk end,
    } }))
    local _, buf = gutter()
    wait_for(function() return #api.nvim_buf_get_extmarks(buf, api.nvim_get_namespaces().diff_ribbons, 0, -1, {}) > 0 end)
    api.nvim_set_current_win(case[4] == 0 and before or after)
    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd.DiffRibbonsApply()
    eq(called, {
      before = { buf = base, start = case[3], count = case[4] },
      after = { buf = result, start = case[5], count = case[6] },
    })
    local target = api.nvim_create_buf(false, true)
    local local_lines = case[4] == 0 and { "anchor", "local" } or { "local", "anchor", "remove" }
    api.nvim_buf_set_lines(target, 0, -1, true, local_lines)
    assert(ribbons.copy_hunk(called, target))
    eq(api.nvim_buf_get_lines(target, 0, -1, true), case[7])
    assert(ribbons.copy_hunk(called, target, true))
    eq(api.nvim_buf_get_lines(target, 0, -1, true), local_lines)
    api.nvim_buf_delete(target, { force = true })
    close()
    assert(not api.nvim_buf_is_valid(buf), "action gutter buffer survived close")
    vim.cmd("tabclose!")
  end
end

do
  local before = api.nvim_create_buf(false, true)
  local after = api.nvim_create_buf(false, true)
  local target = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(after, 0, -1, true, { "first" })
  local hunk = {
    before = { buf = before, start = 0, count = 0 },
    after = { buf = after, start = 0, count = 1 },
  }
  assert(ribbons.copy_hunk(hunk, target))
  eq(api.nvim_buf_get_lines(target, 0, -1, true), { "first" })
  assert(ribbons.copy_hunk(hunk, target, true))
  eq(api.nvim_buf_get_lines(target, 0, -1, true), { "" })
  local path = vim.fn.tempname()
  vim.fn.writefile({ "already on disk" }, path)
  local unloaded = vim.fn.bufadd(path)
  eq(api.nvim_buf_is_loaded(unloaded), false)
  eq({ ribbons.copy_hunk(hunk, unloaded) }, { nil, "Target buffer is not loaded" })
  eq(api.nvim_buf_is_loaded(unloaded), false)
  vim.fn.delete(path)
  for _, buf in ipairs({ before, after, target, unloaded }) do api.nvim_buf_delete(buf, { force = true }) end
end

ribbons.setup({ kitty = false })

do
  eq(ribbons.get_hunks({ "" }, { "new" }, ""), {
    { before = { start = 0, count = 0 }, after = { start = 0, count = 1 } },
  })
  eq(ribbons.get_hunks({ "A" }, { "a" }, "icase"), {})
  local old, new = { "old", "old", "same", "last" }, { "new", "new", "same", "different" }
  local before, after, old_buf, new_buf = pair(old, new)
  local faded
  local close = assert(ribbons.attach(before, after, { decorate = function(h)
    eq({ h.before.buf, h.after.buf }, { old_buf, new_buf })
    if h.before.start == 0 then return { faded = faded } end
  end }))
  local _, buf = gutter()
  wait_for(function() return #marks(buf, "Change") > 0 end)
  faded = true
  ribbons.refresh()
  wait_for(function() return #marks(buf, "Faded") > 0 end)
  assert(#marks(buf, "Change") > 0, "undecorated hunk disappeared")
  faded = false
  ribbons.refresh()
  wait_for(function() return #marks(buf, "Faded") == 0 end)
  close()
  vim.cmd("tabclose!")
end

do
  local before, after = pair({ "start", "one", "two", "three", "four", "five", "end" }, { "start", "end" })
  vim.wo[before].number, vim.wo[after].number = true, true
  vim.wo[after].signcolumn, vim.wo[after].foldcolumn, vim.wo[after].statuscolumn = "yes", "1", "%l"
  assert(filler(), "test needs native filler enabled")
  local close = assert(ribbons.attach(before, after))
  local gap, buf = gutter()
  local tips
  wait_for(function()
    tips = vim.tbl_filter(function(m) return m[3] == api.nvim_win_get_width(gap) + 1 end, marks(buf, "Delete"))
    return #tips > 0
  end)
  eq(#tips, 2)
  eq({ tips[1][2], tips[2][2] }, { 0, 1 })
  assert(tips[1][4].virt_text and tips[2][4].virt_text, "tip is not fractional at the line boundary")
  eq(api.nvim_win_text_height(after, { start_row = 1, end_row = 1, end_vcol = 0 }).fill, 0)
  local overlays = vim.tbl_filter(function(w) return api.nvim_win_get_config(w).relative ~= "" end,
    api.nvim_tabpage_list_wins(0))
  eq(#overlays, 1)
  local overlay = api.nvim_win_get_config(overlays[1])
  eq(overlay.col, api.nvim_win_get_position(gap)[2] - 1)
  eq(overlay.width, api.nvim_win_get_width(gap) + 2)
  eq(overlay.focusable, false)
  eq(overlay.mouse, false)
  eq(vim.wo[before].number, true)
  eq({ vim.wo[after].number, vim.wo[after].signcolumn, vim.wo[after].foldcolumn, vim.wo[after].statuscolumn },
    { false, "no", "0", "" })
  assert(vim.iter(marks(buf, "Delete")):any(function(m)
    return m[4].virt_text and vim.fn.stridx("▘▝▖▌▞▛▗▚▐▜▙▟", m[4].virt_text[1][1]) >= 0
  end), "steep edge lacked quadrant glyphs")
  close()
  eq({ vim.wo[after].number, vim.wo[after].signcolumn, vim.wo[after].foldcolumn, vim.wo[after].statuscolumn },
    { true, "yes", "1", "%l" })
  eq(api.nvim_win_is_valid(overlays[1]), false)
  vim.cmd("tabclose!")
  wait_for(filler)
end

do
  local old = { "start", "same one", "old content", "stable", "gone one", "gone two", "end" }
  local new = { "start", "addition one", "addition two", "same one", "new content", "stable", "end" }
  local before, after, before_buf, after_buf = pair(old, new)
  vim.wo[before].winhighlight = "Normal:Comment,DiffAdd:Error"
  local diffopt = vim.o.diffopt
  local close = assert(ribbons.attach(before, after))
  eq(ribbons.attach(before, after), close)
  local gap, buf = gutter()
  eq(api.nvim_get_current_win(), after)
  eq(api.nvim_win_get_width(gap), 9)
  assert(math.abs(api.nvim_win_get_width(before) - api.nvim_win_get_width(after)) <= 2)
  assert(vim.wo[before].winhighlight:find("DiffAdd:DiffRibbonsDelete", 1, true))
  assert(vim.wo[before].winhighlight:find("Normal:Comment", 1, true))
  assert(vim.wo[after].winhighlight:find("DiffAdd:DiffRibbonsAdd", 1, true))
  wait_for(function() return #marks(buf, "Add") > 0 end)
  assert(#marks(buf, "Delete") > 0, "deleted lines had no ribbon")
  assert(#marks(buf, "Change") > 0, "replaced line had no ribbon")
  assert(vim.iter(marks(buf, "Add")):any(function(m) return m[4].virt_text ~= nil end), "taper lacked sub-cell edges")
  eq(filler(), false)
  eq(api.nvim_buf_get_lines(before_buf, 0, -1, false), old)
  eq(api.nvim_buf_get_lines(after_buf, 0, -1, false), new)

  vim.cmd.wincmd("h")
  eq(api.nvim_get_current_win(), before)
  vim.cmd.wincmd("l")
  eq(api.nvim_get_current_win(), after)

  local tab = api.nvim_get_current_tabpage()
  vim.cmd.tabnew()
  eq(vim.o.diffopt, diffopt)
  api.nvim_set_current_tabpage(tab)
  wait_for(function() return not filler() end)
  local spare = api.nvim_list_tabpages()[#api.nvim_list_tabpages()]
  if spare ~= tab then vim.cmd.tabclose(vim.api.nvim_tabpage_get_number(spare)) end
  vim.opt.diffopt:append("iwhite")

  api.nvim_buf_set_lines(after_buf, 0, -1, false, old)
  api.nvim_exec_autocmds("TextChanged", { buffer = after_buf })
  wait_for(function() return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) == 0 end)
  close()
  close()
  eq(api.nvim_win_is_valid(gap), false)
  eq(vim.o.diffopt, diffopt .. ",iwhite")
  vim.o.diffopt = diffopt
  eq(vim.wo[before].winhighlight, "Normal:Comment,DiffAdd:Error")
  eq(vim.wo[after].winhighlight, "")
  eq(vim.wo[before].diff and vim.wo[after].diff, true)
  vim.cmd("tabclose!")
end

do
  local before, after = pair({ "same" }, { "same", "added", "another" })
  ribbons.setup({ width = 13 })
  assert(ribbons.attach(after, before))
  local gap, buf = gutter()
  eq(api.nvim_win_get_width(gap), 13)
  wait_for(function() return #marks(buf, "Delete") > 0 end)
  eq(#marks(buf, "Add"), 0)
  api.nvim_win_close(before, true)
  wait_for(function() return not api.nvim_win_is_valid(gap) end)
  vim.cmd("tabclose!")
end

do
  local before, after = pair({ "same" }, { "same", "added" })
  vim.wo[after].number = true
  ribbons.setup({ compact = false })
  local close = assert(ribbons.attach(before, after))
  local _, buf = gutter()
  wait_for(function() return #marks(buf, "Add") > 0 end)
  eq(filler(), true)
  eq(vim.wo[after].number, true)
  close()
  ribbons.setup({ compact = true })
  vim.cmd("tabclose!")
end

do
  ribbons.setup({ compact = false })
  local before, after, _, after_buf = moved_pair()
  local called
  local close = assert(ribbons.attach(after, before, { actions = { revert = function(hunk) called = hunk end } }))
  local gap, buf = gutter()
  wait_for(function() return #marks(buf, "Moved") > 0 end)
  api.nvim_set_current_win(after)
  api.nvim_win_set_cursor(0, { 10, 0 })
  vim.cmd.DiffRibbonsRevert()
  eq(called.before, { buf = after_buf, start = 9, count = 3 })
  eq(called.after.count, 0, "a moved connector must not become an actionable hunk")
  assert(filler(), "aligned move ribbons removed filler")
  local left, right = {}, {}
  for _, mark in ipairs(marks(buf, "Moved")) do
    if mark[3] == 0 then left[#left + 1] = mark[2] end
    if mark[3] == api.nvim_win_get_width(gap) + 1 then right[#right + 1] = mark[2] end
  end
  eq(left, { 1, 2, 3 })
  eq(right, { 12, 13, 14 })
  api.nvim_buf_set_lines(after_buf, 9, -1, false, { "not moved", "another line", "a third line" })
  api.nvim_exec_autocmds("TextChanged", { buffer = after_buf })
  wait_for(function() return #marks(buf, "Moved") == 0 end)
  close()
  vim.cmd("tabclose!")
  ribbons.setup({ compact = true })
end

do
  local before, after = pair({ "before" }, { "after" })
  vim.cmd("rightbelow vnew")
  api.nvim_win_set_width(0, 85)
  assert(api.nvim_win_get_width(before) + api.nvim_win_get_width(after) < 62)
  eq(ribbons.attach(before, after), nil)
  vim.cmd("tabclose!")
end

do
  vim.cmd.colorscheme("habamax")
  eq(api.nvim_get_hl(0, { name = "DiffRibbonsAdd" }).link, "DiffAdd")
  eq(api.nvim_get_hl(0, { name = "DiffRibbonsMoved" }).link, "DiffText")
  eq(api.nvim_get_hl(0, { name = "DiffRibbonsFaded" }).link, "Comment")
  local group = api.nvim_create_augroup("TestRibbonColors", { clear = true })
  api.nvim_create_autocmd("ColorScheme", {
    group = group, callback = function() api.nvim_set_hl(0, "DiffRibbonsAdd", { bg = "#12ab34" }) end,
  })
  vim.cmd.colorscheme("morning")
  eq(api.nvim_get_hl(0, { name = "DiffRibbonsAdd" }).bg, 0x12ab34)
  eq(api.nvim_get_hl(0, { name = "DiffRibbonsDelete" }).link, "DiffDelete")
  wait_for(function() return api.nvim_get_hl(0, { name = "DiffRibbonsAddInk" }).fg == 0x12ab34 end)
end

do
  local kitty = require("diff_ribbons.kitty")
  ribbons.setup({ kitty = true })
  local cell_size, send = kitty.cell_size, kitty.send
  local raw
  kitty.cell_size = function() return 5, 9 end
  kitty.send = function(_, image)
    raw = image
    return true
  end
  local group = api.nvim_create_augroup("TestRibbonColors", { clear = true })
  local function pixel(rgb) return string.char(rgb[1], rgb[2], rgb[3], 255) end
  local old, new = { 0x12, 0xab, 0x34 }, { 0xab, 0x34, 0x12 }
  local color = "#12ab34"
  api.nvim_create_autocmd("ColorScheme", {
    group = group, callback = function() api.nvim_set_hl(0, "DiffRibbonsAdd", { bg = color }) end,
  })
  vim.cmd.colorscheme("morning")
  local before, after = pair({ "same" }, { "same", "added" })
  local close = assert(ribbons.attach(before, after))
  wait_for(function() return raw and raw:find(pixel(old), 1, true) end)
  raw, color = nil, "#ab3412"
  api.nvim_exec_autocmds("CmdlineLeave", { pattern = ":" })
  vim.cmd.colorscheme("habamax")
  wait_for(function() return raw and raw:find(pixel(new), 1, true) end)
  close()
  vim.cmd("tabclose!")
  api.nvim_del_augroup_by_id(group)
  kitty.cell_size, kitty.send = cell_size, send
end

do
  local kitty = require("diff_ribbons.kitty")
  local cell_size, send, columns = kitty.cell_size, kitty.send, vim.o.columns
  local saved_change = api.nvim_get_hl(0, { name = "DiffRibbonsChange" })
  local saved_faded = api.nvim_get_hl(0, { name = "DiffRibbonsFaded" })
  local cw, ch = 11, 23
  local upload
  kitty.cell_size = function() return cw, ch end
  kitty.send = function(_, raw, _, col, width, height)
    upload = { raw = raw, col = col, width = width, height = height }
    return true
  end
  vim.o.columns = 174
  api.nvim_set_hl(0, "DiffRibbonsChange", { bg = 0x5f87af })
  api.nvim_set_hl(0, "DiffRibbonsFaded", { fg = 0x0000ff })
  local before, after = pair(
    { "same", "legacy a", "legacy b", "legacy c", "middle", "same", "legacy x", "legacy y", "legacy z", "end" },
    { "same", "strict a", "strict b", "strict c", "middle", "same", "verbose x", "verbose y", "verbose z", "end" })
  local faded = false
  local close = assert(ribbons.attach(before, after, { decorate = function(h)
    if faded and h.after.start == 6 then return { faded = true } end
  end }))
  local gap = gutter()
  local function coverage()
    local start = (api.nvim_win_get_position(gap)[2] - 1 - upload.col) * cw
    local stop = start + (api.nvim_win_get_width(gap) + 2) * cw
    local solid, thin = 0, 0
    for y = 0, upload.height - 1 do
      local at = (y * upload.width + start) * 4
      local row = upload.raw:sub(at + 1, at + (stop - start) * 4)
      if row == string.rep(string.char(95, 135, 175, 255), stop - start) then solid = solid + 1 end
      if row == string.rep(string.char(0, 0, 255, 255), stop - start) then thin = thin + 1 end
    end
    return { solid, thin }
  end
  wait_for(function() return upload ~= nil end)
  eq(coverage(), { 6 * ch, 0 })
  upload, faded = nil, true
  ribbons.refresh()
  wait_for(function() return upload ~= nil end)
  eq(coverage(), { 3 * ch, 1 })
  close()
  vim.cmd("tabclose!")
  kitty.cell_size, kitty.send, vim.o.columns = cell_size, send, columns
  api.nvim_set_hl(0, "DiffRibbonsChange", saved_change)
  api.nvim_set_hl(0, "DiffRibbonsFaded", saved_faded)
end

do
  local kitty = require("diff_ribbons.kitty")
  local cell_size, send = kitty.cell_size, kitty.send
  local raw
  kitty.cell_size = function() return 5, 9 end
  kitty.send = function(_, image)
    raw = image
    return true
  end
  api.nvim_set_hl(0, "DiffRibbonsMoved", { fg = 0xf112a7 })
  local before, after = moved_pair()
  local close = assert(ribbons.attach(before, after))
  wait_for(function() return raw and raw:find(string.char(0xf1, 0x12, 0xa7, 255), 1, true) end)
  close()
  vim.cmd("tabclose!")
  kitty.cell_size, kitty.send = cell_size, send
  api.nvim_set_hl(0, "DiffRibbonsMoved", { link = "DiffText" })
end

do
  local kitty = require("diff_ribbons.kitty")
  local cell_size, send = kitty.cell_size, kitty.send
  local uploads = 0
  kitty.cell_size = function() return 8, 20 end
  kitty.send = function()
    uploads = uploads + 1
    return true
  end
  local before, after = pair({ "same", "end" }, { "same", "", "end" })
  vim.wo[before].winbar, vim.wo[after].winbar = "HEAD", "local"
  local close = assert(ribbons.attach(before, after))
  local gap, buf = gutter()
  wait_for(function() return uploads == 1 end)
  local scratch = api.nvim_create_buf(false, true)
  local float = api.nvim_open_win(scratch, false, {
    relative = "editor", row = 9, col = 1, width = 5, height = 1, border = "single",
  })
  api.nvim_exec_autocmds("WinScrolled", {})
  -- A notification below a one-line insertion must not turn it into glyphs.
  wait_for(function() return uploads == 2 or #marks(buf, "Add") > 0 end)
  eq(#marks(buf, "Add"), 0)
  eq(api.nvim_exec2("DiffRibbonsStatus", { output = true }).output, "Diff ribbons: pixels (direct terminal)")
  api.nvim_win_close(float, true)
  -- The border, not the popup's content, touches the visible ribbon.
  float = api.nvim_open_win(scratch, false, {
    relative = "editor", row = 2, col = api.nvim_win_get_position(gap)[2], width = 5, height = 1, border = "single",
  })
  wait_for(function() return #marks(buf, "Add") > 0 end)
  eq(api.nvim_exec2("DiffRibbonsStatus", { output = true }).output,
    "Diff ribbons: characters (floating window overlaps the image)")
  api.nvim_win_close(float, true)
  wait_for(function() return uploads == 3 and #marks(buf, "Add") == 0 end)
  close()
  vim.cmd("tabclose!")
  kitty.cell_size, kitty.send = cell_size, send
end

print("diff-ribbons: all tests passed")

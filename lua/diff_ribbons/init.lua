local M = {}
local api = vim.api
local active = {}
local width = 9
local ns = api.nvim_create_namespace("diff_ribbons")
local groups = {
  DiffRibbonsAdd = "DiffAdd",
  DiffRibbonsChange = "DiffChange",
  DiffRibbonsDelete = "DiffDelete",
  DiffRibbonsGutter = "Normal",
}
local palette, palette_version = {}, 0

local function colors()
  local function resolved(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  local gutter = resolved("DiffRibbonsGutter")
  local bg = gutter.reverse and gutter.fg or gutter.bg
  local ctermbg = gutter.reverse and gutter.ctermfg or gutter.ctermbg
  for name in pairs(groups) do
    if name ~= "DiffRibbonsGutter" then
      local h = resolved(name)
      local ink = h.reverse and h.fg or h.bg
      local ctermink = h.reverse and h.ctermfg or h.ctermbg
      palette[name] = {
        fill = ink ~= nil or ctermink ~= nil,
        cut = (bg ~= nil and ink ~= nil) or (ctermbg ~= nil and ctermink ~= nil),
      }
      api.nvim_set_hl(0, name .. "Ink", { fg = ink or h.fg, ctermfg = ctermink or h.ctermfg })
      api.nvim_set_hl(0, name .. "Cut", { fg = bg, bg = ink, ctermfg = ctermbg, ctermbg = ctermink })
    end
  end
  palette_version = palette_version + 1
end

local function highlights()
  for name, link in pairs(groups) do
    api.nvim_set_hl(0, name, { default = true, link = link })
  end
end

highlights()
api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("DiffRibbonsHighlights", { clear = true }),
  callback = function()
    highlights()
    vim.schedule(colors)
  end,
})

function M.setup(opts)
  local n = (opts or {}).width
  if n ~= nil then
    assert(type(n) == "number" and n % 1 == 0 and n >= 3 and n <= 25, "width must be an integer from 3 to 25")
    width = n
  end
end

local diff_flags = {
  iblank = "ignore_blank_lines",
  icr = "ignore_cr_at_eol",
  iwhiteall = "ignore_whitespace",
  iwhite = "ignore_whitespace_change",
  iwhiteeol = "ignore_whitespace_change_at_eol",
  ["indent-heuristic"] = "indent_heuristic",
}

local function hunks(before, after, diffopt)
  local opts = { result_type = "indices" }
  local ignore_case = false
  for _, flag in ipairs(vim.split(diffopt, ",")) do
    local key, value = flag:match("^([^:]+):(.+)$")
    if key == "algorithm" then opts.algorithm = value end
    if key == "linematch" then opts.linematch = tonumber(value) end
    if diff_flags[flag] then opts[diff_flags[flag]] = true end
    if flag == "icase" then ignore_case = true end
  end
  if ignore_case then before, after = vim.fn.tolower(before), vim.fn.tolower(after) end
  return vim.text.diff(before, after, opts)
end

local function contents(buf)
  local count = api.nvim_buf_line_count(buf)
  -- Native diff still works when recomputing a second diff would be expensive.
  if count > 25000 or api.nvim_buf_get_offset(buf, count) > 2 * 1024 * 1024 then return end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  if count == 1 and lines[1] == "" then return "" end
  return table.concat(lines, "\n") .. "\n"
end

local function text_top(win)
  return api.nvim_win_get_position(win)[1] + (vim.wo[win].winbar ~= "" and 1 or 0)
end

local function viewport(win, origin)
  local buf = api.nvim_win_get_buf(win)
  local first, last, topfill, skipcol = unpack(api.nvim_win_call(win, function()
    local view = vim.fn.winsaveview()
    return { view.topline, vim.fn.line("w$"), view.topfill, view.skipcol }
  end))
  return {
    win = win, count = api.nvim_buf_line_count(buf), first = first, last = last,
    top = text_top(win) - origin, height = api.nvim_win_get_height(win),
    topfill = topfill, skipcol = skipcol, rows = {},
  }
end

local function row_at(v, line)
  if v.rows[line] then return v.rows[line] end
  local n = v.top + v.topfill
  if line ~= v.first then
    n = n + api.nvim_win_text_height(v.win, {
      start_row = v.first - 1, start_vcol = v.skipcol, end_row = line - 1, end_vcol = 0,
    }).all
  end
  v.rows[line] = n
  return n
end

local function end_at(v, line)
  local wrap = api.nvim_win_text_height(v.win, {
    start_row = line - 1, start_vcol = line == v.first and v.skipcol or 0, end_row = line - 1,
  }).all
  return math.min(v.top + v.height, row_at(v, line) + math.max(1, wrap))
end

local function span(v, first, count)
  local limit = v.top + v.height
  if count == 0 then
    if first + 1 < v.first then return v.top, v.top, -1 end
    if first > v.last then return limit, limit, 1 end
    local next_line = first + 1
    local anchor
    if next_line <= v.count and next_line <= v.last then
      local filler = next_line == v.first and v.topfill
        or api.nvim_win_text_height(v.win, { start_row = first, end_row = first, end_vcol = 0 }).fill
      anchor = row_at(v, next_line) - filler / 2
    elseif first >= v.first then
      local edge = end_at(v, first)
      local filler = first == v.count and api.nvim_win_text_height(v.win, {
        start_row = first - 1, start_vcol = 0,
      }).fill or 0
      anchor = math.min(limit, edge + filler / 2)
    else
      anchor = v.top
    end
    return anchor, anchor, 0
  end
  local last = first + count - 1
  if last < v.first then return v.top, v.top, -1 end
  if first > v.last then return limit, limit, 1 end
  return (first < v.first and v.top or row_at(v, first)), (last > v.last and limit or end_at(v, last)), 0
end

local function raster(changes, left, right, cells, height)
  local grid = {}
  for _, h in ipairs(changes) do
    local a, b, aa = span(left, h[1], h[2])
    local c, d, cc = span(right, h[3], h[4])
    if aa == 0 or cc == 0 or aa ~= cc then
      local group = h.kind or (h[2] == 0 and "DiffRibbonsAdd"
        or h[4] == 0 and "DiffRibbonsDelete" or "DiffRibbonsChange")
      for x = 1, cells do
        local t = (x - 1) / (cells - 1)
        t = t * t * (3 - 2 * t)
        local top = a + (c - a) * t
        local bottom = b + (d - b) * t
        if bottom - top < 0.25 then
          local center = (top + bottom) / 2
          top, bottom = center - 0.125, center + 0.125
        end
        for y = math.max(1, math.floor(top) + 1), math.min(height, math.ceil(bottom)) do
          local start = math.max(0, math.floor((top - y + 1) * 8 + 0.5))
          local stop = math.min(8, math.floor((bottom - y + 1) * 8 + 0.5))
          if start < stop then
            grid[y] = grid[y] or {}
            local cell = grid[y][x]
            if not cell or stop - start > cell[3] - cell[2] then grid[y][x] = { group, start, stop } end
          end
        end
      end
    end
  end
  return grid
end

local lower = { "▁", "▂", "▃", "▄", "▅", "▆", "▇" }
local function glyph(group, start, stop, unicode)
  local style = palette[group]
  if start == 0 and stop == 8 and style.fill then return end
  local ink = group .. "Ink"
  if not unicode then return style.fill and " " or "#", style.fill and group or ink end
  -- Interior strokes need a solid glyph to meet the next column without gaps.
  if start > 0 and stop < 8 then
    local center = start + stop
    if center >= 7 and center <= 9 then return "━", ink end
    if center < 7 then start, stop = 0, stop - start
    else start, stop = 8 - (stop - start), 8 end
  end
  if stop == 8 then return lower[8 - start] or "█", ink end
  if style.cut then return lower[8 - stop], group .. "Cut" end
  return stop <= 2 and "▔" or "▀", ink
end

local function paint(s, grid, cells, height)
  local unicode = vim.fn.strdisplaywidth("▁") == 1 and vim.fn.strdisplaywidth("━") == 1
  if s.cells == cells and s.height == height and s.palette == palette_version and s.unicode == unicode
    and vim.deep_equal(s.grid, grid) then return end
  if s.cells ~= cells or s.height ~= height then
    vim.bo[s.buf].modifiable = true
    local lines = {}
    local line = string.rep(" ", cells)
    for i = 1, height do lines[i] = line end
    api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
    vim.bo[s.buf].modifiable = false
  end
  s.cells, s.height, s.grid = cells, height, grid
  s.palette, s.unicode = palette_version, unicode
  api.nvim_buf_clear_namespace(s.buf, ns, 0, -1)
  for y, row in pairs(grid) do
    for x, cell in pairs(row) do
      local group, start, stop = unpack(cell)
      local char, hl = glyph(group, start, stop, unicode)
      if char then
        api.nvim_buf_set_extmark(s.buf, ns, y - 1, x - 1, {
          virt_text = { { char, hl } }, virt_text_pos = "overlay", hl_mode = "replace",
        })
      else
        api.nvim_buf_set_extmark(s.buf, ns, y - 1, x - 1, { end_col = x, hl_group = group })
      end
    end
  end
end

local function redraw(s)
  if api.nvim_get_current_tabpage() ~= s.tab or not api.nvim_win_is_valid(s.win) then return end
  if not api.nvim_win_is_valid(s.before) or not api.nvim_win_is_valid(s.after) then return end
  local cells, height = api.nvim_win_get_width(s.win), api.nvim_win_get_height(s.win)
  if cells < 3 or not vim.wo[s.before].diff or not vim.wo[s.after].diff then
    return paint(s, {}, cells, height)
  end
  local a, b = api.nvim_win_get_buf(s.before), api.nvim_win_get_buf(s.after)
  local key = { a, api.nvim_buf_get_changedtick(a), b, api.nvim_buf_get_changedtick(b), vim.o.diffopt }
  if not vim.deep_equal(key, s.key) then
    local old, new = contents(a), contents(b)
    s.key, s.hunks = key, old and new and hunks(old, new, vim.o.diffopt) or {}
    if s.reversed then
      for i, h in ipairs(s.hunks) do
        local kind = h[2] == 0 and "DiffRibbonsAdd" or h[4] == 0 and "DiffRibbonsDelete"
        s.hunks[i] = { h[3], h[4], h[1], h[2], kind = kind or nil }
      end
    end
  end
  local origin = text_top(s.win)
  local left, right = viewport(s.left, origin), viewport(s.right, origin)
  paint(s, raster(s.hunks, left, right, cells, height), cells, height)
end

local function color_pane(win, additions)
  local map = { DiffAdd = additions, DiffChange = "DiffRibbonsChange" }
  local original = {}
  local function update(open)
    if not api.nvim_win_is_valid(win) then return end
    local entries = {}
    for _, entry in ipairs(vim.split(vim.wo[win].winhighlight, ",", { trimempty = true })) do
      local key, value = entry:match("^([^:]+):(.*)$")
      if open and map[key] then
        original[key] = entry
      elseif map[key] and value == map[key] then
        if original[key] then entries[#entries + 1] = original[key] end
      else
        entries[#entries + 1] = entry
      end
    end
    if open then
      for key, value in pairs(map) do entries[#entries + 1] = key .. ":" .. value end
    end
    vim.wo[win].winhighlight = table.concat(entries, ",")
  end
  update(true)
  return function() update(false) end
end

local function detach(s)
  if s.closed then return end
  s.closed = true
  active[s.before] = nil
  api.nvim_del_augroup_by_id(s.group)
  s.restore_before()
  s.restore_after()
  if api.nvim_win_is_valid(s.win) then api.nvim_win_close(s.win, true) end
end

--- Add a ribbon gutter between two existing native diff windows.
--- Returns a detach function, or nil if no gutter can fit.
function M.attach(before, after)
  if before == after or not api.nvim_win_is_valid(before) or not api.nvim_win_is_valid(after) then return end
  local tab = api.nvim_get_current_tabpage()
  if api.nvim_win_get_tabpage(before) ~= tab or api.nvim_win_get_tabpage(after) ~= tab then return end
  if not vim.wo[before].diff or not vim.wo[after].diff then return end
  if active[before] and active[before].after == after then return active[before].close end
  local p, q = api.nvim_win_get_position(before), api.nvim_win_get_position(after)
  local left, right, reversed = before, after, false
  if p[2] > q[2] then left, right, p, q, reversed = after, before, q, p, true end
  local lw, rw = api.nvim_win_get_width(left), api.nvim_win_get_width(right)
  if p[1] ~= q[1] or p[2] + lw + 1 ~= q[2] or lw + rw < width + 49 then return end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].undolevels = -1
  local ok, win = pcall(api.nvim_open_win, buf, false, { split = "right", win = left, width = width, noautocmd = true })
  if not ok then api.nvim_buf_delete(buf, { force = true }); return end
  local s = { before = before, after = after, left = left, right = right, reversed = reversed,
    tab = tab, win = win, buf = buf, group = api.nvim_create_augroup("DiffRibbons" .. win, { clear = true }) }
  active[before] = s
  s.close = function() detach(s) end

  local wo = vim.wo[win]
  wo.diff, wo.scrollbind, wo.cursorbind, wo.winfixwidth = false, false, false, true
  wo.number, wo.relativenumber, wo.wrap, wo.list, wo.spell = false, false, false, false, false
  wo.cursorline, wo.cursorcolumn, wo.foldenable = false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.colorcolumn = "no", "0", "", ""
  wo.winbar = vim.wo[left].winbar ~= "" and vim.wo[right].winbar ~= "" and " " or ""
  wo.statusline, wo.fillchars = " ", "eob: "
  wo.winhighlight = "Normal:DiffRibbonsGutter,NormalNC:DiffRibbonsGutter,EndOfBuffer:DiffRibbonsGutter"
  local remaining = lw + rw - api.nvim_win_get_width(win) - 1
  pcall(api.nvim_win_set_width, left, math.floor(remaining * lw / (lw + rw) + 0.5))
  s.restore_before = color_pane(before, "DiffRibbonsDelete")
  s.restore_after = color_pane(after, "DiffRibbonsAdd")
  colors()

  local function refresh()
    if s.closed or s.pending then return end
    s.pending = true
    vim.schedule(function()
      s.pending = false
      if not s.closed then redraw(s) end
    end)
  end
  api.nvim_create_autocmd({ "BufWinEnter", "ColorScheme", "DiffUpdated", "TabEnter", "WinScrolled", "WinResized" }, {
    group = s.group, callback = refresh,
  })
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    group = s.group, callback = function(ev)
      if api.nvim_win_is_valid(before) and api.nvim_win_get_buf(before) == ev.buf
        or api.nvim_win_is_valid(after) and api.nvim_win_get_buf(after) == ev.buf then refresh() end
    end,
  })
  api.nvim_create_autocmd("WinEnter", {
    group = s.group, callback = function()
      if api.nvim_get_current_win() ~= win then return end
      local next_win = vim.fn.win_getid(vim.fn.winnr("#")) == left and right or left
      if api.nvim_win_is_valid(next_win) then api.nvim_set_current_win(next_win) end
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = s.group, pattern = { tostring(before), tostring(after), tostring(win) },
    callback = function() vim.schedule(s.close) end,
  })
  refresh()
  return s.close
end

return M

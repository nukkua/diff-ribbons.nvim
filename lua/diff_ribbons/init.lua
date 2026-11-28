local M = {}
local api = vim.api
local kitty = require("diff_ribbons.kitty")
local find_moves = require("diff_ribbons.moves")
local active = {}
local width = 9
local compact = true
local use_kitty = true
local compact_owner
local ns = api.nvim_create_namespace("diff_ribbons")
local image_ns = api.nvim_create_namespace("diff_ribbons_images")
local action_ns = api.nvim_create_namespace("diff_ribbons_actions")
local groups = {
  DiffRibbonsAdd = "DiffAdd",
  DiffRibbonsChange = "DiffChange",
  DiffRibbonsDelete = "DiffDelete",
  DiffRibbonsMoved = "DiffText",
  DiffRibbonsGutter = "Normal",
  DiffRibbonsAction = "PmenuSel",
}
local palette, pixel_palette, palette_version = {}, {}, 0

local function colors()
  local function resolved(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  local gutter = resolved("DiffRibbonsGutter")
  local bg = gutter.reverse and gutter.fg or gutter.bg
  local ctermbg = gutter.reverse and gutter.ctermfg or gutter.ctermbg
  for name in pairs(groups) do
    if name ~= "DiffRibbonsGutter" and name ~= "DiffRibbonsAction" then
      local h = resolved(name)
      local ink = h.reverse and h.fg or h.bg
      local ctermink = h.reverse and h.ctermfg or h.ctermbg
      palette[name] = {
        fill = ink ~= nil or ctermink ~= nil,
        cut = (bg ~= nil and ink ~= nil) or (ctermbg ~= nil and ctermink ~= nil),
      }
      if name == "DiffRibbonsMoved" then
        ink, ctermink = ink or h.fg, ctermink or h.ctermfg
      end
      pixel_palette[name] = ink and kitty.colors(ink, bg) or nil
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
    vim.schedule(function()
      colors()
      for _, s in pairs(active) do s.refresh() end
    end)
  end,
})

function M.setup(opts)
  opts = opts or {}
  local n = opts.width
  if n ~= nil then
    assert(type(n) == "number" and n % 1 == 0 and n >= 3 and n <= 25, "width must be an integer from 3 to 25")
    width = n
  end
  if opts.compact ~= nil then
    assert(type(opts.compact) == "boolean", "compact must be a boolean")
    compact = opts.compact
  end
  if opts.kitty ~= nil then
    assert(type(opts.kitty) == "boolean", "kitty must be a boolean")
    use_kitty = opts.kitty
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
  if count == 1 and lines[1] == "" then return "", {} end
  return table.concat(lines, "\n") .. "\n", lines
end

local function alignment_key(flag)
  return flag == "filler" and flag or flag:match("^(linematch):%d+$")
end

local function restore_alignment(s)
  if compact_owner ~= s then return end
  compact_owner = nil
  local flags = vim.split(vim.o.diffopt, ",", { trimempty = true })
  local present = {}
  for _, flag in ipairs(flags) do
    local key = alignment_key(flag)
    if key then present[key] = true end
  end
  for _, entry in ipairs(s.alignment) do
    if not present[alignment_key(entry.flag)] then
      table.insert(flags, math.min(entry.index, #flags + 1), entry.flag)
    end
  end
  local restored = table.concat(flags, ",")
  if restored ~= vim.o.diffopt then vim.o.diffopt = restored end
end

local bare_margin = { number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", statuscolumn = "" }

local function margin(s, bare)
  if not api.nvim_win_is_valid(s.right) then return end
  local wo = vim.wo[s.right]
  if bare then
    s.margin = s.margin or {}
    for name, value in pairs(bare_margin) do
      if wo[name] ~= value then
        if s.margin[name] == nil then s.margin[name] = wo[name] end
        wo[name] = value
      end
    end
  elseif not bare and s.margin then
    for name, value in pairs(s.margin) do
      if wo[name] == bare_margin[name] then wo[name] = value end
    end
    s.margin = nil
  end
end

local function compact_diff(s)
  for _, w in ipairs(api.nvim_tabpage_list_wins(s.tab)) do
    if w ~= s.before and w ~= s.after and vim.wo[w].diff then
      restore_alignment(s)
      return false
    end
  end
  if compact_owner then return compact_owner == s end
  local flags, removed = {}, {}
  for i, flag in ipairs(vim.split(vim.o.diffopt, ",", { trimempty = true })) do
    if alignment_key(flag) then removed[#removed + 1] = { index = i, flag = flag }
    else flags[#flags + 1] = flag end
  end
  if #removed > 0 then
    -- 'linematch' forces filler even without the explicit flag.
    s.alignment, compact_owner = removed, s
    vim.o.diffopt = table.concat(flags, ",")
  end
  return true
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

local function bands(changes, left, right)
  local result = {}
  for _, h in ipairs(changes) do
    local a, b, aa = span(left, h[1], h[2])
    local c, d, cc = span(right, h[3], h[4])
    if aa == 0 or cc == 0 or aa ~= cc then
      local group = h.kind or (h[2] == 0 and "DiffRibbonsAdd"
        or h[4] == 0 and "DiffRibbonsDelete" or "DiffRibbonsChange")
      local old_end, new_end = h[1] + h[2] - 1, h[3] + h[4] - 1
      result[#result + 1] = { a, b, c, d, group = group, hunk = h,
        lt = aa == 0 and h[2] > 0 and h[1] >= left.first,
        lb = aa == 0 and h[2] > 0 and old_end <= left.last,
        rt = cc == 0 and h[4] > 0 and h[3] >= right.first,
        rb = cc == 0 and h[4] > 0 and new_end <= right.last,
      }
    end
  end
  return result
end

local quadrants = { "▘", "▝", "▀", "▖", "▌", "▞", "▛", "▗", "▚", "▐", "▜", "▄", "▙", "▟", "█" }

local function ribbon_at(a, b, c, d, x)
  local t = x * x * (3 - 2 * x)
  local top, bottom = a + (c - a) * t, b + (d - b) * t
  if bottom - top < 0.25 then
    local center = (top + bottom) / 2
    return center - 0.125, center + 0.125
  end
  return top, bottom
end

local function half(top, bottom, edge, bit)
  local function covers(y)
    return math.min(bottom, y + 0.5) - math.max(top, y) >= 0.125
  end
  return (covers(edge) and bit or 0) + (covers(edge + 0.5) and bit * 4 or 0)
end

local function raster(changes, cells, height, compact_view)
  local grid = {}
  for _, h in ipairs(changes) do
    local a, b, c, d = unpack(h)
    local group = h.group
    for x = 1, cells do
      local pos = (x - 1) / (cells - 1)
      local top, bottom = ribbon_at(a, b, c, d, pos)
      local lt, lb, rt, rb, angled
      if compact_view and x > 1 and x < cells then
        local delta = 0.25 / (cells - 1)
        lt, lb = ribbon_at(a, b, c, d, pos - delta)
        rt, rb = ribbon_at(a, b, c, d, pos + delta)
        angled = math.max(math.abs(lt - rt), math.abs(lb - rb)) >= 0.25
      end
      local first = angled and math.min(lt, rt) or top
      local last = angled and math.max(lb, rb) or bottom
      for y = math.max(1, math.floor(first) + 1), math.min(height, math.ceil(last)) do
        local start = math.max(0, math.floor((top - y + 1) * 8 + 0.5))
        local stop = math.min(8, math.floor((bottom - y + 1) * 8 + 0.5))
        local mask = angled and (half(lt, lb, y - 1, 1) + half(rt, rb, y - 1, 2)) or 0
        local diagonal = mask ~= 0 and mask ~= 3 and mask ~= 12 and mask ~= 15 and mask or nil
        if start < stop or diagonal then
          grid[y] = grid[y] or {}
          local cell = grid[y][x]
          if not cell or (group == "DiffRibbonsMoved" and cell[1] ~= group)
            or stop - start > cell[3] - cell[2] then
            grid[y][x] = { group, start, stop, diagonal }
          end
        end
      end
    end
  end
  return grid
end

local lower = { "▁", "▂", "▃", "▄", "▅", "▆", "▇" }
local function glyph(group, start, stop, diagonal, unicode)
  local style = palette[group]
  local ink = group .. "Ink"
  if diagonal and unicode then return quadrants[diagonal], ink end
  if start >= stop or start == 0 and stop == 8 and style.fill then return end
  if not unicode then return style.fill and " " or "#", style.fill and group or ink end
  -- Interior strokes need a solid glyph to meet the next column without gaps.
  if start > 0 and stop < 8 then
    local center = start + stop
    if center >= 7 and center <= 9 then
      local thickness = stop - start
      return (thickness <= 2 and "━" or thickness <= 5 and "▄" or "█"), ink
    end
    if center < 7 then start, stop = 0, stop - start
    else start, stop = 8 - (stop - start), 8 end
  end
  if stop == 8 then return lower[8 - start] or "█", ink end
  if style.cut then return lower[8 - stop], group .. "Cut" end
  return (stop <= 2 and "▔" or stop <= 5 and "▀" or "█"), ink
end

local function paint(s, grid, cells, height)
  local unicode = vim.fn.strdisplaywidth("▁━") == 2 and (not s.compact or vim.fn.strdisplaywidth("▞") == 1)
  local padding = s.padding or 0
  if s.cells == cells and s.height == height and s.painted_padding == padding
    and s.palette == palette_version and s.unicode == unicode
    and vim.deep_equal(s.grid, grid) then return end
  if s.cells ~= cells or s.height ~= height or s.painted_padding ~= padding then
    s.action_padding = nil
    vim.bo[s.buf].modifiable = true
    local lines = {}
    local line = string.rep(" ", cells)
    for i = 1, height + padding do lines[i] = line end
    api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
    vim.bo[s.buf].modifiable = false
  end
  s.cells, s.height, s.grid = cells, height, grid
  s.painted_padding = padding
  s.palette, s.unicode = palette_version, unicode
  api.nvim_buf_clear_namespace(s.buf, ns, 0, -1)
  for y, row in pairs(grid) do
    for x, cell in pairs(row) do
      local group, start, stop, diagonal = unpack(cell)
      local char, hl = glyph(group, start, stop, diagonal, unicode)
      if char then
        api.nvim_buf_set_extmark(s.buf, ns, y - 1 + padding, x - 1, {
          virt_text = { { char, hl } }, virt_text_pos = "overlay", hl_mode = "replace",
        })
      elseif start < stop then
        api.nvim_buf_set_extmark(s.buf, ns, y - 1 + padding, x - 1, { end_col = x, hl_group = group })
      end
    end
  end
end

local gutter_hl = table.concat(vim.tbl_map(function(name) return name .. ":DiffRibbonsGutter" end,
  { "Normal", "NormalNC", "NormalFloat", "EndOfBuffer", "WinBar", "WinBarNC", "StatusLine", "StatusLineNC" }), ",")

local function surface(s, cells, height)
  local top, col = unpack(api.nvim_win_get_position(s.win))
  local row = text_top(s.win)
  s.padding = 0
  if col == 0 or col + cells >= vim.o.columns then
    if s.overlay and api.nvim_win_is_valid(s.overlay) then api.nvim_win_close(s.overlay, true) end
    return cells, row
  end
  s.padding = row - top
  local config = { relative = "editor", row = top, col = col - 1, width = cells + 2, height = height + s.padding }
  if s.overlay and api.nvim_win_is_valid(s.overlay) then
    if not vim.deep_equal(s.overlay_config, config) then api.nvim_win_set_config(s.overlay, config) end
  else
    local opts = vim.tbl_extend("force", config, {
      anchor = "NW", style = "minimal", focusable = false, mouse = false, zindex = 40, noautocmd = true,
    })
    s.overlay = api.nvim_open_win(s.buf, false, opts)
    local wo = vim.wo[s.overlay]
    wo.diff, wo.scrollbind, wo.cursorbind, wo.wrap, wo.foldenable = false, false, false, false, false
    wo.winhighlight, wo.winblend = gutter_hl, 0
  end
  s.overlay_config = config
  return cells + 2, row
end

local function clear_pixels(s)
  kitty.clear(s)
  if s.placeholders and api.nvim_buf_is_valid(s.buf) then
    api.nvim_buf_clear_namespace(s.buf, image_ns, 0, -1)
  end
  s.placeholders = nil
end

local function buttons(changes, cells, height, actions)
  local out = {}
  if not actions or vim.o.diffexpr ~= "" then return out end
  local label = actions.revert and actions.apply and "< >" or actions.apply and ">" or "<"
  local col = math.floor((cells - #label) / 2)
  for _, change in ipairs(changes) do
    local top, bottom = ribbon_at(change[1], change[2], change[3], change[4], 0.5)
    local first, last = math.max(0, math.floor(top)), math.min(height - 1, math.ceil(bottom) - 1)
    if first <= last then
      -- Button cells cannot show the pixel ribbon, so sit beside the ribbon instead of punching a hole in it.
      local below, above = math.ceil(math.max(change[2], change[4])), math.floor(math.min(change[1], change[3])) - 1
      local row = below < height and below or above >= 0 and above
        or math.max(first, math.min(last, math.floor((top + bottom) / 2)))
      if not out[row] then out[row] = { col = col, label = label, hunk = change.hunk } end
    end
  end
  return out
end

local function paint_buttons(s, layout)
  if s.action_padding == s.padding and vim.deep_equal(s.buttons, layout) then return end
  s.buttons, s.action_padding = layout, s.padding
  api.nvim_buf_clear_namespace(s.buf, action_ns, 0, -1)
  for row, button in pairs(layout) do
    api.nvim_buf_set_extmark(s.buf, action_ns, s.padding + row, button.col, {
      virt_text = { { button.label, "DiffRibbonsAction" } }, virt_text_pos = "overlay", priority = 200,
    })
  end
end

local function place_pixels(s, first, rows, cells)
  local hl = "DiffRibbonsImage" .. s.win
  api.nvim_set_hl(0, hl, { fg = s.virtual_id })
  api.nvim_buf_clear_namespace(s.buf, image_ns, 0, -1)
  for i = 1, rows do
    local row = first + i - 1
    local button = s.next_buttons and s.next_buttons[row]
    local function place(col, count)
      if count == 0 then return end
      api.nvim_buf_set_extmark(s.buf, image_ns, s.padding + row, col, {
        virt_text = { { kitty.placeholder(i, count, col > 0 and col + 1 or nil), hl } },
        virt_text_pos = "overlay", hl_mode = "replace",
      })
    end
    if button then
      local stop = button.col + #button.label
      place(0, button.col)
      place(stop, cells - stop)
    else
      place(0, cells)
    end
  end
  s.placeholders = true
end

local function border_size(border, first, second)
  local function visible(index)
    local cell = border[index]
    return cell ~= nil and cell ~= "" and (type(cell) == "string" or cell[1] ~= "")
  end
  return (visible(first) and 1 or 0) + (visible(second) and 1 or 0)
end

local function overlaps_float(s, row, rows, left, right)
  for _, win in ipairs(api.nvim_tabpage_list_wins(s.tab)) do
    if win ~= s.overlay then
      local config = api.nvim_win_get_config(win)
      if config.relative ~= "" and not config.hide then
        local top, col = unpack(api.nvim_win_get_position(win))
        local h = config.height + (vim.wo[win].winbar ~= "" and 1 or 0)
        local w = config.width
        if config.border then
          h = h + border_size(config.border, 2, 6)
          w = w + border_size(config.border, 4, 8)
        end
        if top < row + rows and top + h > row and col < right and col + w > left then return true end
      end
    end
  end
end

local function paint_pixels(s, changes, cells, origin, height)
  local target = s.target
  if not target then return nil, s.target_reason end
  if not s.overlay or not api.nvim_win_is_valid(s.overlay) then return nil, "gutter is not visible" end
  if vim.fn.pumvisible() == 1 then return nil, "completion menu is visible" end
  local cw, ch = target.cw, target.ch
  if not target.tmux then cw, ch = kitty.cell_size() end
  if not cw then return nil, "terminal pixel dimensions do not match Neovim's grid" end
  local row, rows = kitty.bounds(changes, height)
  if rows <= 0 then
    paint(s, {}, cells, height)
    clear_pixels(s)
    return true
  end
  local gap = s.overlay_config.col
  local left, right = gap, gap + cells
  if target.tmux then
    local sample = kitty.placeholder(rows, cells)
    if not sample or vim.fn.strdisplaywidth(sample) ~= cells then return nil, "Kitty placeholders do not fit" end
  else
    left = api.nvim_win_get_position(s.left)[2] + vim.fn.getwininfo(s.left)[1].textoff
    right = api.nvim_win_get_position(s.right)[2] + api.nvim_win_get_width(s.right)
  end
  local width_px, height_px = (right - left) * cw, rows * ch
  if left > gap or gap + cells > right or width_px * height_px > 8 * 1024 * 1024 then
    return nil, "image does not fit the terminal grid or pixel budget"
  end
  if overlaps_float(s, origin + row, rows, left, right) then return nil, "floating window overlaps the image" end
  local key = { changes, cw, ch, left, right, gap, cells, origin, height, palette_version, target.tmux }
  if target.tmux then key[12] = s.next_buttons end
  if vim.deep_equal(s.image_key, key) then return true end
  local raw = kitty.bitmap(changes, cells * cw, height_px, (gap - left) * cw,
    (right - gap - cells) * cw, ch, pixel_palette, row)
  if not raw then return nil, "a visible ribbon highlight lacks an RGB color" end
  paint(s, {}, cells, height)
  if kitty.send(s, raw, origin + row, left, width_px, height_px, target) then
    if target.tmux then place_pixels(s, row, rows, cells) end
    s.image_key = key
    return true
  end
  return nil, "could not prepare the graphics upload"
end

local function redraw(s)
  if api.nvim_get_current_tabpage() ~= s.tab or not api.nvim_win_is_valid(s.win) then return end
  if not api.nvim_win_is_valid(s.before) or not api.nvim_win_is_valid(s.after) then return end
  local cells, height = api.nvim_win_get_width(s.win), api.nvim_win_get_height(s.win)
  if cells < 3 or not vim.wo[s.before].diff or not vim.wo[s.after].diff then
    s.pixel_reason = "diff panes or gutter are not visible"
    restore_alignment(s)
    margin(s, false)
    clear_pixels(s)
    if s.overlay and api.nvim_win_is_valid(s.overlay) then api.nvim_win_close(s.overlay, true) end
    paint(s, {}, cells, height)
    if s.actions then paint_buttons(s, {}) end
    return
  end
  local a, b = api.nvim_win_get_buf(s.before), api.nvim_win_get_buf(s.after)
  local key = { a, api.nvim_buf_get_changedtick(a), b, api.nvim_buf_get_changedtick(b) }
  local changed = not vim.deep_equal(s.buffers, key)
  if changed then
    s.buffers = key
    s.old, s.old_lines = contents(a)
    s.new, s.new_lines = contents(b)
  end
  if s.compact and s.old and s.new and vim.o.diffexpr == "" then
    margin(s, compact_diff(s))
  else
    restore_alignment(s)
    margin(s, false)
  end
  local diffopt = vim.o.diffopt
  if changed or s.diffopt ~= diffopt then
    s.diffopt, s.hunks = diffopt, s.old and s.new and hunks(s.old, s.new, diffopt) or {}
    s.moves = s.old_lines and s.new_lines and find_moves(s.old_lines, s.new_lines, s.hunks) or {}
    for _, move in ipairs(s.moves) do
      move.kind = "DiffRibbonsMoved"
      if s.reversed then move[1], move[3] = move[3], move[1] end
    end
    if s.reversed then
      for i, h in ipairs(s.hunks) do
        local kind = h[2] == 0 and "DiffRibbonsAdd" or h[4] == 0 and "DiffRibbonsDelete"
        s.hunks[i] = { h[3], h[4], h[1], h[2], kind = kind or nil }
      end
    end
  end
  local origin
  cells, origin = surface(s, cells, height)
  local left, right = viewport(s.left, origin), viewport(s.right, origin)
  local changes = bands(s.hunks, left, right)
  s.origin = origin
  if s.actions then s.next_buttons = buttons(changes, cells, height, s.actions) end
  vim.list_extend(changes, bands(s.moves, left, right))
  local pixels, reason = paint_pixels(s, changes, cells, origin, height)
  s.pixel_reason = reason
  if not pixels then
    clear_pixels(s)
    paint(s, raster(changes, cells, height, s.compact), cells, height)
  end
  if s.actions then paint_buttons(s, s.next_buttons); s.next_buttons = nil end
end

api.nvim_create_user_command("DiffRibbonsStatus", function()
  local tab = api.nvim_get_current_tabpage()
  for _, s in pairs(active) do
    if s.tab == tab then
      local reason = s.pixel_reason or s.target_reason
      if reason then
        print("Diff ribbons: characters (" .. reason .. ")")
      else
        print("Diff ribbons: pixels (" .. (s.target.tmux and "Kitty via tmux" or "direct terminal") .. ")")
      end
      return
    end
  end
  print("Diff ribbons: no active diff in this tab")
end, { desc = "Show the diff ribbon renderer and any fallback reason" })

local function range(buf, first, count)
  return { buf = buf, start = count == 0 and first or first - 1, count = count }
end

local function invoke(s, direction, h)
  if s.closed or not h or not s.actions or not s.actions[direction] or vim.o.diffexpr ~= ""
    or not api.nvim_win_is_valid(s.before) or not api.nvim_win_is_valid(s.after)
    or not vim.wo[s.before].diff or not vim.wo[s.after].diff then return end
  local a, b = api.nvim_win_get_buf(s.before), api.nvim_win_get_buf(s.after)
  if not vim.deep_equal(s.buffers, { a, api.nvim_buf_get_changedtick(a), b, api.nvim_buf_get_changedtick(b) })
    or s.diffopt ~= vim.o.diffopt then return end
  local i, j = s.reversed and 3 or 1, s.reversed and 1 or 3
  s.actions[direction]({ before = range(a, h[i], h[i + 1]), after = range(b, h[j], h[j + 1]) })
  return true
end

local function cursor_action(direction)
  local win, line = api.nvim_get_current_win(), api.nvim_win_get_cursor(0)[1]
  for _, s in pairs(active) do
    if s.actions and (win == s.before or win == s.after) then
      local i = win == s.left and 1 or 3
      local anchor
      for _, h in ipairs(s.hunks or {}) do
        if h[i] <= line and line < h[i] + h[i + 1] then return invoke(s, direction, h) end
        if h[i + 1] == 0 and math.max(h[i], 1) == line then anchor = h end
      end
      return invoke(s, direction, anchor)
    end
  end
end

local function mouse_action()
  local pos = vim.fn.getmousepos()
  for _, s in pairs(active) do
    if s.tab == api.nvim_get_current_tabpage() and s.actions and s.buttons and s.origin
      and (pos.winid == s.win or pos.winid == s.overlay or pos.winid == s.left or pos.winid == s.right)
      and api.nvim_win_is_valid(s.win) and text_top(s.win) == s.origin then
      local button = s.buttons[pos.screenrow - s.origin - 1]
      if button then
        local overlay = s.overlay and api.nvim_win_is_valid(s.overlay)
        local gutter_col = api.nvim_win_get_position(s.win)[2] - (overlay and 1 or 0)
        local col = pos.screencol - 1 - gutter_col - button.col
        local char = button.label:sub(col + 1, col + 1)
        local direction = char == "<" and "revert" or char == ">" and "apply"
        if col >= 0 and direction then
          vim.schedule(function() invoke(s, direction, button.hunk) end)
          return ""
        end
      end
    end
  end
  return "<LeftMouse>"
end

local action_keys, owns_mouse
local click_mapping = "<Plug>(DiffRibbonsClick)"

local function mouse_mapping()
  for _, mapping in ipairs(api.nvim_get_keymap("n")) do
    if mapping.lhs == "<LeftMouse>" then return mapping end
  end
end

local function setup_actions()
  if not action_keys then
    action_keys = true
    for _, direction in ipairs({ "apply", "revert" }) do
      api.nvim_create_user_command("DiffRibbons" .. (direction:gsub("^%l", string.upper)), function()
        if not cursor_action(direction) then vim.notify("No ribbon action at the cursor", vim.log.levels.WARN) end
      end, { desc = direction .. " the ribbon hunk at the cursor" })
    end
    vim.keymap.set("n", click_mapping, mouse_action, { expr = true })
  end
  if not mouse_mapping() then
    vim.keymap.set("n", "<LeftMouse>", click_mapping, { desc = "Click a diff ribbon button" })
    owns_mouse = true
  end
end

local function release_mouse()
  if not owns_mouse then return end
  for _, s in pairs(active) do
    if s.actions then return end
  end
  local mapping = mouse_mapping()
  if mapping and mapping.rhs == click_mapping and mapping.desc == "Click a diff ribbon button" then
    vim.keymap.del("n", "<LeftMouse>")
  end
  owns_mouse = false
end

M.copy_hunk = require("diff_ribbons.hunk").copy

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
  if s.actions then release_mouse() end
  api.nvim_del_augroup_by_id(s.group)
  clear_pixels(s)
  restore_alignment(s)
  margin(s, false)
  s.restore_before()
  s.restore_after()
  if s.overlay and api.nvim_win_is_valid(s.overlay) then api.nvim_win_close(s.overlay, true) end
  if api.nvim_win_is_valid(s.win) then api.nvim_win_close(s.win, true) end
end

--- Add a ribbon gutter between two existing native diff windows.
--- Returns a detach function, or nil if no gutter was opened.
function M.attach(before, after, opts)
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
  local want_compact, want_pixels = compact, compact and use_kitty
  local function probe()
    if not want_pixels then return nil, "pixel ribbons are disabled in setup" end
    return kitty.target()
  end
  local target, target_reason = probe()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].undolevels = -1
  local ok, win = pcall(api.nvim_open_win, buf, false, { split = "right", win = left, width = width, noautocmd = true })
  if not ok then api.nvim_buf_delete(buf, { force = true }); return end
  local s = { before = before, after = after, left = left, right = right, reversed = reversed,
    compact = want_compact and (target ~= nil or not want_pixels), target = target, target_reason = target_reason,
    tab = tab, win = win, buf = buf, group = api.nvim_create_augroup("DiffRibbons" .. win, { clear = true }) }
  active[before] = s
  s.close = function() detach(s) end
  s.actions = opts and opts.actions
  if s.actions then setup_actions() end

  local wo = vim.wo[win]
  wo.diff, wo.scrollbind, wo.cursorbind, wo.winfixwidth = false, false, false, true
  wo.number, wo.relativenumber, wo.wrap, wo.list, wo.spell = false, false, false, false, false
  wo.cursorline, wo.cursorcolumn, wo.foldenable = false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.colorcolumn = "no", "0", "", ""
  wo.winbar = vim.wo[left].winbar ~= "" and vim.wo[right].winbar ~= "" and " " or ""
  wo.statusline, wo.fillchars = " ", "eob: "
  wo.winhighlight = gutter_hl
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
  s.refresh = refresh
  api.nvim_create_autocmd({ "BufWinEnter", "DiffUpdated", "TabEnter", "WinResized",
    "VimResume", "CmdlineLeave", "CompleteChanged", "CompleteDone", "WinNew", "WinClosed" }, {
    group = s.group, callback = refresh,
  })
  api.nvim_create_autocmd("WinScrolled", {
    group = s.group, callback = function() s.image_key = nil; refresh() end,
  })
  api.nvim_create_autocmd("TabLeave", {
    group = s.group, callback = function() clear_pixels(s); restore_alignment(s) end,
  })
  api.nvim_create_autocmd({ "VimSuspend", "VimLeavePre", "CmdlineEnter" }, {
    group = s.group, callback = function() clear_pixels(s) end,
  })
  if want_pixels then
    local function retarget()
      clear_pixels(s)
      s.target, s.target_reason = probe()
      s.compact = s.target ~= nil
      refresh()
    end
    api.nvim_create_autocmd({ "FocusGained", "VimResized", "VimResume" }, {
      group = s.group, callback = retarget,
    })
    api.nvim_create_autocmd("OptionSet", {
      group = s.group, pattern = "termguicolors", callback = retarget,
    })
  end
  api.nvim_create_autocmd("OptionSet", {
    group = s.group, pattern = { "diff", "diffopt", "diffexpr" }, callback = refresh,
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

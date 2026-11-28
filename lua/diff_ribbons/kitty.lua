local M = {}
local api, uv = vim.api, vim.uv
local ffi = require("ffi")
local bit = require("bit")

ffi.cdef([[
struct diff_ribbons_winsize { unsigned short rows, cols, width, height; };
int ioctl(int fd, unsigned long request, ...);
]])

local id = 0x44520000
local little_endian = ffi.abi("le")
local virtual_id = math.floor(uv.hrtime() % 0xffffff)
local marker = "􎻮"

-- Row marks are ordered by Kitty's rowcolumn-diacritics.txt, not by display width.
local row_codes = [[
0305 030D 030E 0310 0312 033D 033E 033F 0346 034A 034B 034C 0350 0351 0352 0357 035B 0363
0364 0365 0366 0367 0368 0369 036A 036B 036C 036D 036E 036F 0483 0484 0485 0486 0487 0592
0593 0594 0595 0597 0598 0599 059C 059D 059E 059F 05A0 05A1 05A8 05A9 05AB 05AC 05AF 05C4
0610 0611 0612 0613 0614 0615 0616 0617 0657 0658 0659 065A 065B 065D 065E 06D6 06D7 06D8
06D9 06DA 06DB 06DC 06DF 06E0 06E1 06E2 06E4 06E7 06E8 06EB 06EC 0730 0732 0733 0735 0736
073A 073D 073F 0740 0741 0743 0745 0747 0749 074A 07EB 07EC 07ED 07EE 07EF 07F0 07F1 07F3
0816 0817 0818 0819 081B 081C 081D 081E 081F 0820 0821 0822 0823 0825 0826 0827 0829 082A
082B 082C 082D 0951 0953 0954 0F82 0F83 0F86 0F87 135D 135E 135F 17DD 193A 1A17 1A75 1A76
1A77 1A78 1A79 1A7A 1A7B 1A7C 1B6B 1B6D 1B6E 1B6F 1B70 1B71 1B72 1B73 1CD0 1CD1 1CD2 1CDA
1CDB 1CE0 1DC0 1DC1 1DC3 1DC4 1DC5 1DC6 1DC7 1DC8 1DC9 1DCB 1DCC 1DD1 1DD2 1DD3 1DD4 1DD5
1DD6 1DD7 1DD8 1DD9 1DDA 1DDB 1DDC 1DDD 1DDE 1DDF 1DE0 1DE1 1DE2 1DE3 1DE4 1DE5 1DE6 1DFE
20D0 20D1 20D4 20D5 20D6 20D7 20DB 20DC 20E1 20E7 20E9 20F0 2CEF 2CF0 2CF1 2DE0 2DE1 2DE2
2DE3 2DE4 2DE5 2DE6 2DE7 2DE8 2DE9 2DEA 2DEB 2DEC 2DED 2DEE 2DEF 2DF0 2DF1 2DF2 2DF3 2DF4
2DF5 2DF6 2DF7 2DF8 2DF9 2DFA 2DFB 2DFC 2DFD 2DFE 2DFF A66F A67C A67D A6F0 A6F1 A8E0 A8E1
A8E2 A8E3 A8E4 A8E5 A8E6 A8E7 A8E8 A8E9 A8EA A8EB A8EC A8ED A8EE A8EF A8F0 A8F1 AAB0 AAB2
AAB3 AAB7 AAB8 AABE AABF AAC1 FE20 FE21 FE22 FE23 FE24 FE25 FE26 10A0F 10A38 1D185 1D186
1D187 1D188 1D189 1D1AA 1D1AB 1D1AC 1D1AD 1D242 1D243 1D244
]]
local row_marks

function M.placeholder(row, cols, first_col)
  if not row_marks then
    row_marks = {}
    for code in row_codes:gmatch("%x+") do row_marks[#row_marks + 1] = vim.fn.nr2char(tonumber(code, 16)) end
  end
  local mark = row_marks[row]
  return mark and marker .. mark .. (first_col and row_marks[first_col] or "") .. marker:rep(cols - 1) or nil
end

function M.supports_terminal(env)
  if env.TMUX or env.STY or env.SSH_CONNECTION then return false end
  if env.TERM == "xterm-kitty" and env.KITTY_WINDOW_ID then return true end
  return env.TERM_PROGRAM == "WezTerm" and env.WEZTERM_PANE ~= nil
    and (env.TERM == "xterm-256color" or env.TERM == "wezterm")
end

local function tui()
  local uis = api.nvim_list_uis()
  return ffi.os == "Linux" and (ffi.arch == "x64" or ffi.arch == "arm64")
    and #uis == 1 and uis[1].stdout_tty and vim.o.termguicolors
end

function M.cell_size()
  if not tui() or not M.supports_terminal(vim.env) then return end
  local size = ffi.new("struct diff_ribbons_winsize[1]")
  -- Neovim's embedded core inherits the terminal descriptors, not the controlling TTY.
  for fd = 0, 2 do
    if ffi.C.ioctl(fd, 0x5413, size) == 0 then
      local w = size[0]
      if w.cols == vim.o.columns and w.rows == vim.o.lines and w.width >= w.cols and w.height >= w.rows
        and w.width % w.cols == 0 and w.height % w.rows == 0 then return w.width / w.cols, w.height / w.rows end
    end
  end
end

function M.tmux_size(info)
  local term, attached, cw, ch, passthrough, version = vim.trim(info):match(
    "^([^|]*)|([^|]*)|(%d+)|(%d+)|([^|]*)|([^|]*)$")
  if not term then return nil, nil, "tmux did not report its client and cell size" end
  if attached ~= "1" then return nil, nil, "tmux needs exactly one attached client" end
  if term ~= "xterm-kitty" then return nil, nil, "tmux client TERM is not xterm-kitty" end
  if passthrough ~= "on" and passthrough ~= "all"
    and not (passthrough == "" and version:match("^3%.2[a-z]*$")) then
    return nil, nil, "tmux allow-passthrough is not on"
  end
  cw, ch = tonumber(cw), tonumber(ch)
  if cw > 0 and ch > 0 then return cw, ch end
  return nil, nil, "tmux did not report a positive cell size"
end

function M.target()
  local env = vim.env
  if not env.TMUX then
    local cw, ch = M.cell_size()
    if cw then return { cw = cw, ch = ch } end
  end
  if not vim.o.termguicolors then return nil, "termguicolors is off" end
  if not tui() then return nil, "a single supported Linux terminal UI is required" end
  if not env.TMUX then
    if not M.supports_terminal(env) then return nil, "terminal is not recognized as local Kitty or WezTerm" end
    return nil, "terminal pixel dimensions do not match Neovim's grid"
  end
  if env.STY or env.SSH_CONNECTION or not (env.TMUX_PANE or ""):match("^%%%d+$") then
    return nil, "not a supported local tmux pane"
  end
  local ok, result = pcall(function()
    return vim.system({ "tmux", "display-message", "-p", "-t", env.TMUX_PANE,
      "#{client_termname}|#{session_attached}|#{client_cell_width}|#{client_cell_height}|#{allow-passthrough}|#{version}",
    }, { text = true }):wait(120)
  end)
  if not ok or result.code ~= 0 then return nil, "could not query tmux client" end
  local cw, ch, reason = M.tmux_size(result.stdout)
  if cw then return { tmux = true, cw = cw, ch = ch } end
  return nil, reason
end

local function rgb(value)
  return math.floor(value / 65536), math.floor(value / 256) % 256, value % 256
end

local function mix(a, b, weight)
  return math.floor(a + (b - a) * weight + 0.5)
end

function M.colors(fill, background)
  local r, g, b = rgb(fill)
  local br, bg, bb = rgb(background or fill)
  local contrast = 0.213 * br + 0.715 * bg + 0.072 * bb < 128 and 255 or 0
  return {
    r, g, b,
    mix(r, contrast, 0.40), mix(g, contrast, 0.40), mix(b, contrast, 0.40),
  }
end

local function pack(r, g, b, a)
  local value = r + g * 256 + b * 65536 + a * 16777216
  return little_endian and value or bit.bswap(value)
end

local function rgba(color, coverage, border)
  local k = math.min(1, border / coverage)
  return pack(mix(color[1], color[4], k), mix(color[2], color[5], k),
    mix(color[3], color[6], k), math.floor(coverage * 255 + 0.5))
end

local function overlap(lo, hi, y)
  return math.max(0, math.min(hi, y + 1) - math.max(lo, y))
end

function M.bounds(bands, height)
  if #bands == 0 then return 0, 0 end
  local top, bottom = height, 0
  for _, h in ipairs(bands) do
    top = math.min(top, h[1], h[3])
    bottom = math.max(bottom, h[2], h[4])
  end
  local first = math.max(0, math.floor(top) - 1)
  local last = math.min(height, math.ceil(bottom) + 1)
  return first, math.max(0, last - first)
end

function M.bitmap(bands, gutter, height, left, right, cell_height, palette, row)
  local width = left + gutter + right
  local pixels = ffi.new("uint32_t[?]", width * height)
  local offset = (row or 0) * cell_height
  local function edge(y, x, count, color)
    if y < offset or y >= offset + height or y % 1 ~= 0 then return end
    local first = (y - offset) * width + x
    for i = first, first + count - 1 do pixels[i] = color end
  end
  for _, h in ipairs(bands) do
    local color = palette[h.group]
    if not color then return end
    local a, b, c, d = h[1] * cell_height, h[2] * cell_height, h[3] * cell_height, h[4] * cell_height
    local fill = pack(color[1], color[2], color[3], 255)
    local accent = rgba(color, 1, 1)
    if h.lt then edge(a, 0, left, accent) end
    if h.lb then edge(b - 1, 0, left, accent) end
    if h.rt then edge(c, left + gutter, right, accent) end
    if h.rb then edge(d - 1, left + gutter, right, accent) end
    for x = 0, gutter - 1 do
      local t = (x + 0.5) / gutter
      t = t * t * (3 - 2 * t)
      local top, bottom = a + (c - a) * t, b + (d - b) * t
      if bottom - top < 1 then
        local mid = (top + bottom) / 2
        top, bottom = mid - 0.5, mid + 0.5
      end
      local thickness = math.min(1.25, (bottom - top) / 2)
      local first = math.max(offset, math.floor(top))
      local last = math.min(offset + height - 1, math.ceil(bottom) - 1)
      local fill_first = math.min(last + 1, math.max(first, math.ceil(top + thickness)))
      local fill_last = math.max(fill_first - 1, math.min(last, math.floor(bottom - thickness) - 1))
      local col = left + x - offset * width
      local function border(y)
        local coverage = overlap(top, bottom, y)
        if coverage > 0 then
          local fraction = overlap(top, top + thickness, y) + overlap(bottom - thickness, bottom, y)
          pixels[y * width + col] = rgba(color, coverage, fraction)
        end
      end
      for y = first, fill_first - 1 do border(y) end
      for y = fill_first, fill_last do pixels[y * width + col] = fill end
      for y = fill_last + 1, last do border(y) end
    end
  end
  return ffi.string(pixels, width * height * 4)
end

local function command(params, payload)
  return "\27_G" .. params .. ";" .. (payload or "") .. "\27\\"
end

local function delete(image)
  return image and command("a=d,d=I,q=2,i=" .. image) or ""
end

function M.tmux_wrap(data)
  return "\27Ptmux;" .. data:gsub("\27", "\27\27") .. "\27\\"
end

function M.clear(s)
  if s.image then
    local data = delete(s.image)
    api.nvim_ui_send(s.image_tmux and M.tmux_wrap(data) or data)
  end
  s.image, s.image_key, s.image_tmux = nil, nil, nil
end

function M.send(s, raw, row, col, width, height, target)
  -- Kitty consumes the private file locally, avoiding multi-megabyte escape sequences.
  local fd, path = uv.fs_mkstemp("/tmp/diff-ribbons-tty-graphics-protocol-XXXXXX")
  if not fd then return false end
  local written = uv.fs_write(fd, raw, 0)
  uv.fs_close(fd)
  if written ~= #raw then uv.fs_unlink(path); return false end
  vim.defer_fn(function() uv.fs_unlink(path) end, 10000)
  local encoded = vim.base64.encode(path)
  if target.tmux then
    if not s.virtual_id then
      virtual_id = virtual_id % 0xfffffe + 1
      s.virtual_id = virtual_id
    end
    local params = ("a=T,t=t,f=32,q=2,U=1,i=%d,s=%d,v=%d,c=%d,r=%d"):format(
      s.virtual_id, width, height, width / target.cw, height / target.ch)
    api.nvim_ui_send(M.tmux_wrap(command(params, encoded)))
    s.image, s.image_tmux = s.virtual_id, true
  else
    id = id + 1
    local params = ("a=T,t=t,f=32,q=2,C=1,z=-1,i=%d,s=%d,v=%d"):format(id, width, height)
    local position = ("\27[%d;%dH"):format(row + 1, col + 1)
    vim.cmd.redraw()
    api.nvim_ui_send("\0277" .. position .. command(params, encoded) .. "\0278" .. delete(s.image))
    s.image = id
  end
  return true
end

return M

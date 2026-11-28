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

function M.supports_terminal(env)
  if env.TMUX or env.STY or env.SSH_CONNECTION then return false end
  if env.TERM == "xterm-kitty" and env.KITTY_WINDOW_ID then return true end
  return env.TERM_PROGRAM == "WezTerm" and env.WEZTERM_PANE ~= nil
    and (env.TERM == "xterm-256color" or env.TERM == "wezterm")
end

function M.cell_size()
  local uis = api.nvim_list_uis()
  if ffi.os ~= "Linux" or (ffi.arch ~= "x64" and ffi.arch ~= "arm64")
    or not M.supports_terminal(vim.env)
    or #uis ~= 1 or not uis[1].stdout_tty or not vim.o.termguicolors then return end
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

local function rgb(value)
  return math.floor(value / 65536), math.floor(value / 256) % 256, value % 256
end

local function mix(a, b, weight)
  return math.floor(a + (b - a) * weight + 0.5)
end

function M.colors(fill, background)
  local r, g, b = rgb(fill)
  local br, bg, bb = rgb(background)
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

function M.clear(s)
  if s.image then api.nvim_ui_send(delete(s.image)) end
  s.image, s.image_key = nil, nil
end

function M.send(s, raw, row, col, width, height)
  -- Kitty consumes the private file locally, avoiding multi-megabyte escape sequences.
  local fd, path = uv.fs_mkstemp("/tmp/diff-ribbons-tty-graphics-protocol-XXXXXX")
  if not fd then return false end
  local written = uv.fs_write(fd, raw, 0)
  uv.fs_close(fd)
  if written ~= #raw then uv.fs_unlink(path); return false end
  vim.defer_fn(function() uv.fs_unlink(path) end, 10000)
  id = id + 1
  local params = ("a=T,t=t,f=32,q=2,C=1,z=-1,i=%d,s=%d,v=%d"):format(id, width, height)
  local position = ("\27[%d;%dH"):format(row + 1, col + 1)
  vim.cmd.redraw()
  api.nvim_ui_send("\0277" .. position .. command(params, vim.base64.encode(path)) .. "\0278" .. delete(s.image))
  s.image = id
  return true
end

return M

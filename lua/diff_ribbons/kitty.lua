local M = {}
local api, uv = vim.api, vim.uv
local ffi = require("ffi")

ffi.cdef([[
struct diff_ribbons_winsize { unsigned short rows, cols, width, height; };
int ioctl(int fd, unsigned long request, ...);
]])

local id = 0x44520000
local clear_pixel = string.char(0, 0, 0, 0)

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

local function rgba(color, coverage, border)
  local k = math.min(1, border / coverage)
  return string.char(mix(color[1], color[4], k), mix(color[2], color[5], k),
    mix(color[3], color[6], k), math.floor(coverage * 255 + 0.5))
end

local function overlap(lo, hi, y)
  return math.max(0, math.min(hi, y + 1) - math.max(lo, y))
end

function M.bitmap(bands, gutter, height, left, right, cell_height, palette)
  local rows, left_edge, right_edge = {}, {}, {}
  for _, h in ipairs(bands) do
    local color = palette[h.group]
    if not color then return end
    local a, b, c, d = h[1] * cell_height, h[2] * cell_height, h[3] * cell_height, h[4] * cell_height
    local accent = rgba(color, 1, 1)
    if h.lt then left_edge[a] = accent end
    if h.lb then left_edge[b - 1] = accent end
    if h.rt then right_edge[c] = accent end
    if h.rb then right_edge[d - 1] = accent end
    for x = 1, gutter do
      local t = (x - 0.5) / gutter
      t = t * t * (3 - 2 * t)
      local top, bottom = a + (c - a) * t, b + (d - b) * t
      if bottom - top < 1 then
        local mid = (top + bottom) / 2
        top, bottom = mid - 0.5, mid + 0.5
      end
      local thickness = math.min(1.25, (bottom - top) / 2)
      for y = math.max(0, math.floor(top)), math.min(height - 1, math.ceil(bottom) - 1) do
        local coverage = overlap(top, bottom, y)
        if coverage > 0 then
          local border = overlap(top, top + thickness, y) + overlap(bottom - thickness, bottom, y)
          rows[y] = rows[y] or {}
          rows[y][x] = rgba(color, coverage, border)
        end
      end
    end
  end

  local out, blank = {}, string.rep(clear_pixel, gutter)
  for y = 0, height - 1 do
    local row = rows[y]
    if row then for x = 1, gutter do row[x] = row[x] or clear_pixel end end
    out[y + 1] = string.rep(left_edge[y] or clear_pixel, left)
      .. (row and table.concat(row) or blank) .. string.rep(right_edge[y] or clear_pixel, right)
  end
  return table.concat(out)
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

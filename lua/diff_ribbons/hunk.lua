local M = {}
local api = vim.api

local function lines(buf)
  local text = api.nvim_buf_get_lines(buf, 0, -1, true)
  return #text == 1 and text[1] == "" and {} or text
end

local function diff_text(text)
  return #text == 0 and "" or table.concat(text, "\n") .. "\n"
end

-- Translate the source range through independent target edits, but never through an overlap.
local function offset(source, target, start, count)
  local shift = 0
  for _, h in ipairs(vim.text.diff(diff_text(source), diff_text(target), { result_type = "indices" })) do
    local at = h[2] == 0 and h[1] or h[1] - 1
    if (h[2] == 0 or count == 0) and at == start then return end
    if at + h[2] <= start then shift = shift + h[4] - h[2]
    elseif at < start + count then return end
  end
  return start + shift
end

function M.copy(hunk, target, reverse)
  if not api.nvim_buf_is_loaded(target) then return nil, "Target buffer is not loaded" end
  if not vim.bo[target].modifiable or vim.bo[target].readonly then return nil, "Target is read-only" end
  local from = reverse and hunk.after or hunk.before
  local to = reverse and hunk.before or hunk.after
  local start = from.start
  local target_lines = lines(target)
  if target ~= from.buf then
    if #target_lines == 0 and api.nvim_buf_call(target, function() return vim.fn.wordcount().bytes end) > 0 then
      target_lines = { "" }
    end
    start = offset(lines(from.buf), target_lines, start, from.count)
    if not start then return nil, "Hunk overlaps local edits or is already applied" end
  end
  local replacement = api.nvim_buf_get_lines(to.buf, to.start, to.start + to.count, true)
  local stop = #target_lines == 0 and start == 0 and from.count == 0 and 1 or start + from.count
  api.nvim_buf_set_lines(target, start, stop, true, replacement)
  return true
end

return M

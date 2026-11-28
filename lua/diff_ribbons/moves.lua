local function index(lines, hunks, side)
  local keys, trimmed = {}, {}
  for i, h in ipairs(hunks) do
    local first, last = h[side], h[side] + h[side + 1] - 1
    local a, b
    for row = first, last do
      local line = vim.trim(lines[row])
      trimmed[row] = line
      if line ~= "" then
        if a then
          local key = table.concat({ trimmed[a], b - a, trimmed[b], row - b, line }, "\n")
          if keys[key] == nil then keys[key] = { a, row, first, last, i }
          else keys[key] = false end
        end
        a, b = b, row
      end
    end
  end
  return keys, trimmed
end

return function(before, after, hunks)
  local sources, old = index(before, hunks, 1)
  local destinations, new = index(after, hunks, 3)
  local candidates = {}
  for key, source in pairs(sources) do
    local target = destinations[key]
    if source and target and source[5] ~= target[5] then
      candidates[#candidates + 1] = { source, target }
    end
  end
  table.sort(candidates, function(a, b) return a[1][1] < b[1][1] end)

  local moves, used = {}, {}
  local previous = 0
  for _, pair in ipairs(candidates) do
    local a, b = unpack(pair)
    local first, last, dest = a[1], a[2], b[1]
    if first > previous then
      local available = true
      for row = dest, b[2] do
        if used[row] then available = false; break end
      end
      if available then
        while first > math.max(previous + 1, a[3]) and dest > b[3]
          and not used[dest - 1] and old[first - 1] == new[dest - 1] do
          first, dest = first - 1, dest - 1
        end
        while last < a[4] and dest + last - first < b[4]
          and not used[dest + last - first + 1] and old[last + 1] == new[dest + last - first + 1] do
          last = last + 1
        end
        local count = last - first + 1
        for row = dest, dest + count - 1 do used[row] = true end
        moves[#moves + 1] = { first, count, dest, count }
        previous = last
      end
    end
  end
  return moves
end

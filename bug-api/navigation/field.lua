local grid = require("navigation.grid")
local field = {}
local floor, ceil, abs, max = math.floor, math.ceil, math.abs, math.max

local function key(x, y)
  return floor(x / 8) .. ":" .. floor(y / 8)
end

function field.build(s, points)
  local directions = {}
  local x, y = grid.coordinates(s, s.start)
  local remaining = 96
  for index, point in ipairs(points) do
    local dx, dy = point.x - x, point.y - y
    local steps = ceil(max(abs(dx), abs(dy)) / 8)
    for i = 0, steps - 1 do
      directions[key(x + dx * i / steps, y + dy * i / steps)] = index
      remaining = remaining - 1
      if remaining == 0 then return directions end
    end
    x, y = point.x, point.y
  end
  return directions
end

local offsets = {{0, 0}, {8, 0}, {-8, 0}, {0, 8}, {0, -8}}

function field.join(s, cache)
  local x, y = grid.coordinates(s, s.start)
  for i = #cache, 1, -1 do
    local item = cache[i]
    if item.destination == s.destination then
      for _, delta in ipairs(offsets) do
        local index = item.directions[key(x + delta[1], y + delta[2])]
        if index then
          local suffix = {}
          for j = index, #item.points do
            suffix[#suffix + 1] = item.points[j]
          end
          return suffix
        end
      end
    end
  end
end

function field.suffix(s, points)
  local turns, after = {}, s.goal
  for i = #points, 1, -1 do
    local x, y = floor(points[i].x), floor(points[i].y)
    if x < s.left or x > s.right or y < s.top or y > s.bottom then break end
    local id = grid.cell(s, x, y)
    if not grid.visible(s, id, after) then break end
    turns[#turns + 1], after = id, id
  end
  if #turns > 0 then return turns end
end

function field.rejoin(s, id, x, y)
  if not s.tail then return end
  local goal = s.tail[#s.tail]
  local gx, gy = grid.coordinates(s, goal)
  if max(abs(x - gx), abs(y - gy)) > s.stride then return end
  if not grid.visible(s, id, goal) then return end
  s.rejoined = true
  return true
end

return field

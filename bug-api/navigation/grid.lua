local clear = require("navigation.clearance").clear
local floor, abs = math.floor, math.abs

local function cell(search, x, y)
  return (y - search.top) * search.width + x - search.left + 1
end

local function coordinates(s, id)
  return (id - 1) % s.width + s.left, floor((id - 1) / s.width) + s.top
end

local function point(s, id)
  local x, y = coordinates(s, id)
  return {x = x + 0.5, y = y + 0.5}
end

local function visible(s, from, to)
  local x, y = coordinates(s, from)
  local gx, gy = coordinates(s, to)
  local dx, dy = abs(gx - x), abs(gy - y)
  local sx, sy = gx > x and 1 or -1, gy > y and 1 or -1
  local i, j = 0, 0
  while i < dx or j < dy do
    local cross = (2 * i + 1) * dy - (2 * j + 1) * dx
    if cross == 0 and (not clear(s, x + sx, y) or not clear(s, x, y + sy)) then
      return false
    end
    if cross <= 0 then
      x, i = x + sx, i + 1
    end
    if cross >= 0 then
      y, j = y + sy, j + 1
    end
    if not clear(s, x, y) then
      return false
    end
  end
  return true
end

return {cell = cell, coordinates = coordinates, point = point, visible = visible}

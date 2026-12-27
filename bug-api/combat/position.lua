local query = require("core.query")
local clearance = require("navigation.clearance")
local targets = require("combat.targets")
local position = {}

local function obstacle(surface, a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  local length = dx * dx + dy * dy
  if length < 1 then return end
  local area = {
    {math.min(a.x, b.x) - 1, math.min(a.y, b.y) - 1},
    {math.max(a.x, b.x) + 1, math.max(a.y, b.y) + 1},
  }
  local first, nearest = nil, 1
  for _, wall in ipairs(surface.find_entities_filtered{area = area, type = "wall", limit = 24}) do
    local point = wall.position
    local x, y = point.x - a.x, point.y - a.y
    local t = (x * dx + y * dy) / length
    if t > 0 and t < nearest and (x - t * dx) ^ 2 + (y - t * dy) ^ 2 < 0.5 then
      first, nearest = wall, t
    end
  end
  return first
end

local function approach(job, step, point, range, flank)
  local names = clearance.roster(job)
  if not names then return end
  local s, origin = job.spec.surface, job.route.group.position
  local angle = math.atan2(origin.y - point.y, origin.x - point.x)
  local side = job.id % 2 == 0 and 1 or -1
  local offsets = flank and {1.1, -1.1, 0.65, -0.65} or {0, 0.65, -0.65, 1.1, -1.1}
  for _, offset in ipairs(offsets) do
    local direction = angle + side * offset
    local p = {x = point.x + range * math.cos(direction), y = point.y + range * math.sin(direction)}
    if query.distance_squared(p, step.route.destination) <= step.attack_radius ^ 2
      and clearance.sample(s, names, p.x, p.y) and not obstacle(s, p, point) then
      return p
    end
  end
end

function position.choose(job, step, target, profile, style)
  local route = job.route
  local center, dest = route.group.position, target.position
  local wall = obstacle(job.spec.surface, center, dest)
  if wall and step.tactics.breach and targets.allowed(job, step, wall) then
    return "breach", wall
  end
  local range = profile.range
  local distance = math.sqrt(query.distance_squared(center, dest))
  local flank = (step.tactics.flank or style.flank or profile.flank) and distance > 5
  local too_close = range and distance < math.max(profile.minimum, range * 0.4)
  if route.approached ~= target and (flank or range and (wall or too_close)) then
    local point = approach(job, step, dest, range and range * 0.8 or 3, flank or wall)
    if point then
      route.approached = target
      return flank and "flank" or "position", nil, point
    end
  end
  if range and wall then return "covered" end
  return "engage", target
end

position.obstacle = obstacle

return position

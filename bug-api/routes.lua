local query = require("query")
local limits = require("recruitment").limits
local routes = {}

local defaults = {radius = 5, fallback_radius = 0, retries = 1, stall_ticks = 300}
local fields = {destination = true, waypoints = true, return_home = true, timeout = true}

local function generated(surface, p)
  return surface.is_chunk_generated({math.floor(p.x / 32), math.floor(p.y / 32)})
end

local function stops(surface, options)
  local points, count = {}, 0
  if options.waypoints ~= nil then
    if not query.plain(options.waypoints) then
      return nil, "invalid_waypoints"
    end
    for index, value in pairs(options.waypoints) do
      local point = query.position(value)
      if not point or not query.integer(index, 1, limits.max_waypoints) then
        return nil, "invalid_waypoints"
      end
      points[index] = point
      count = count + 1
    end
    for i = 1, count do
      if not points[i] then
        return nil, "invalid_waypoints"
      end
    end
  end
  points[count + 1] = query.position(options.destination)
  if not points[count + 1] then
    return nil, "invalid_destination"
  end
  for _, point in ipairs(points) do
    if not generated(surface, point) then
      return nil, "ungenerated_destination"
    end
  end
  return points
end

function routes.representative(members)
  local largest, size
  for _, unit in ipairs(members) do
    local box = unit.prototype.collision_box
    local a, b = box.left_top, box.right_bottom
    local area = (b.x - a.x) * (b.y - a.y)
    if not size or area > size then
      largest, size = unit.name, area
    end
  end
  return largest
end

function routes.validate(surface, options)
  if not query.plain(options) then
    return nil, "invalid_route"
  end
  for key in pairs(options) do
    if not fields[key] and defaults[key] == nil then
      return nil, "unknown_option"
    end
  end
  local route = {}
  for key, default in pairs(defaults) do
    route[key] = options[key]
    if route[key] == nil then
      route[key] = default
    end
  end
  if not query.integer(route.radius, 2, 64) then
    return nil, "invalid_radius"
  elseif not query.integer(route.fallback_radius, 0, 24) then
    return nil, "invalid_fallback_radius"
  elseif not query.integer(route.retries, 0, limits.max_retries) then
    return nil, "invalid_retries"
  elseif not query.integer(route.stall_ticks, 60, 3600) then
    return nil, "invalid_stall_ticks"
  elseif options.return_home ~= nil and type(options.return_home) ~= "boolean" then
    return nil, "invalid_return_home"
  elseif options.timeout ~= nil and not query.integer(options.timeout, 1, limits.max_ttl) then
    return nil, "invalid_timeout"
  end

  local points, err = stops(surface, options)
  if not points then
    return nil, err
  end
  route.points = points
  return route
end

function routes.plan(job, options)
  local route, err = routes.validate(job.spec.surface, options)
  if not route then
    return nil, err
  end
  route.origin = job.members[1].position
  route.prototype = routes.representative(job.members)
  if options.return_home then
    local points = route.points
    route.home_index = #points + 1
    points[route.home_index] = route.origin
  end
  route.deadline = math.min(job.expires, game.tick + (options.timeout or limits.max_ttl))
  return route
end

local function clear(job, route, point)
  local surface = job.spec.surface
  return generated(surface, point) and surface.can_place_entity{
    name = route.prototype, position = point, force = job.spec.force,
  }
end

-- Probe the approach side first. A walkable destination can still be inside a sealed area.
local function alternative(job, route, goal, from, retry)
  local radius = route.fallback_radius
  if radius == 0 then
    return
  end
  local dx, dy = from.x - goal.x, from.y - goal.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length == 0 then
    dx, dy, length = 1, 0, 1
  end
  local x, y = dx / length, dy / length
  local side = retry % 2 == 0 and 1 or -1
  local directions = {
    {x, y}, {-side * y, side * x}, {side * y, -side * x}, {-x, -y},
  }
  for i = 1, radius do
    local step = retry > 0 and (radius + 1 - i) or i
    for _, d in ipairs(directions) do
      local p = {x = goal.x + step * d[1], y = goal.y + step * d[2]}
      if (not route.target or query.distance_squared(p, route.target) >= 1)
        and clear(job, route, p) then
        return p
      end
    end
  end
end

function routes.target(job, route, index, retry)
  local point = route.points[index]
  if not generated(job.spec.surface, point) then
    return nil, "ungenerated_destination"
  end
  local from = job.members[1].position
  local open = clear(job, route, point) or query.distance_squared(from, point) < 0.01
  if open and retry == 0 then
    return point
  end
  local other = alternative(job, route, point, from, retry)
  if other then
    return other
  end
  if open then
    return point
  end
  return nil, "blocked_destination"
end

return routes

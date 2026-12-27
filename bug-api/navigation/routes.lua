local query = require("core.query")
local limits = require("swarm.recruitment").limits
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

function routes.representative(members, measure_speed)
  local largest, size, slowest
  local sizes = {}
  for _, unit in ipairs(members) do
    local name = unit.name
    local area = sizes[name]
    if not area then
      local prototype = unit.prototype
      local box = prototype.collision_box
      local speed = measure_speed and prototype.speed
      if speed and speed > 0 and (not slowest or speed < slowest) then
        slowest = speed
      end
      local a, b = box.left_top, box.right_bottom
      area = (b.x - a.x) * (b.y - a.y)
      sizes[name] = area
    end
    if not size or area > size then
      largest, size = name, area
    end
  end
  return largest, slowest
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

function routes.plan(job, options, measure_speed)
  local route, err = routes.validate(job.spec.surface, options)
  if not route then
    return nil, err
  end
  route.origin = job.members[1].position
  route.prototype, route.slowest_speed = routes.representative(job.members, measure_speed)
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

local function directions(count)
  local result = {{x = 1, y = 0}}
  for i = 1, count / 2 - 1 do
    local angle = i * 2 * math.pi / count
    local x, y = math.cos(angle), math.sin(angle)
    result[#result + 1] = {x = x, y = y}
    result[#result + 1] = {x = x, y = -y}
  end
  result[#result + 1] = {x = -1, y = 0}
  return result
end

local inner, outer = directions(8), directions(16)

local function distinct(route, point)
  if route.target and query.distance_squared(point, route.target) < 1 then
    return false
  end
  if not route.misses then
    return true
  end
  for _, failed in ipairs(route.misses) do
    if query.distance_squared(point, failed) < 1 then
      return false
    end
  end
  return true
end

local function outside_pocket(job, route, goal, point)
  local dx, dy = point.x - goal.x, point.y - goal.y
  local radius = route.fallback_radius
  if query.distance_squared(route.rejected, point) < radius ^ 2 then
    return false
  end
  for i = 1, 4 do
    local offset = {x = point.x + i * dx / radius, y = point.y + i * dy / radius}
    if not clear(job, route, offset) then
      return false
    end
  end
  return true
end

local function alternative(job, route, goal, from, retry)
  local radius = route.fallback_radius
  if radius == 0 then
    return
  end
  local x, y = from.x - goal.x, from.y - goal.y
  local length = math.sqrt(x * x + y * y)
  if length == 0 then
    x, length = 1, 1
  end
  x, y = x / length, y / length
  local side = retry % 2 == 0 and 1 or -1
  local backup
  for i = 1, radius do
    local step = retry > 0 and (radius + 1 - i) or i
    for _, d in ipairs(step == radius and outer or inner) do
      local p = {
        x = goal.x + step * (x * d.x - side * y * d.y),
        y = goal.y + step * (y * d.x + side * x * d.y),
      }
      if distinct(route, p) and clear(job, route, p) then
        if not route.rejected or outside_pocket(job, route, goal, p) then
          return p
        end
        backup = backup or p
      end
    end
    if backup then
      return backup
    end
  end
end

function routes.cancel_check(route)
  if route.probe then
    storage.swarm.probes[route.probe] = nil
    route.probe = nil
  end
  route.contact = nil
  route.bend, route.exit = nil, nil
  route.approach, route.candidate, route.rejected = nil, nil, nil
end

local function bend(job, route, path, goal)
  local start = path[1].position
  local dx, dy = goal.x - start.x, goal.y - start.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length < 1 or length > 64 then
    return
  end
  local peak, index = 5 * length
  for i, node in ipairs(path) do
    local pos = node.position
    local offset = math.abs((pos.x - start.x) * dy - (pos.y - start.y) * dx)
    if offset > peak then
      index, peak = i, offset
    end
  end
  if not index then
    return
  end
  if peak > 32 * length then
    return
  end
  local a, b = index, index
  local function edge(node)
    if not node then
      return false
    end
    local pos = node.position
    return math.abs((pos.x - start.x) * dy - (pos.y - start.y) * dx) >= peak - length
  end
  while edge(path[a - 1]) do a = a - 1 end
  while edge(path[b + 1]) do b = b + 1 end
  local x, y = path[a].position, path[b].position
  local direction = ((x.x - start.x) * dy - (x.y - start.y) * dx) > 0 and 1 or -1
  local function offset(p)
    local q = {x = p.x + direction * dy / length, y = p.y - direction * dx / length}
    return clear(job, route, q) and q or p
  end
  local entry, exit = offset(x), offset(y)
  if query.distance_squared(entry, exit) < 4 then
    return entry
  end
  return entry, exit
end

function routes.path_finished(event)
  local swarm = storage.swarm
  local pending = swarm.probes
  local id = pending and pending[event.id]
  if not id then
    return
  end
  pending[event.id] = nil
  local job = swarm.active[id]
  local route = job and job.route
  if not route or route.probe ~= event.id then
    return
  end
  route.probe = nil
  local path = event.path
  if route.contact then
    route.contact.retry = event.try_again_later
    route.contact.blocked = not path
    route.contact.ready = true
    return
  end
  local candidate = route.candidate
  route.candidate = nil
  if event.try_again_later or (path and #path > 512) then
    return
  end
  if path and #path > 0 then
    route.approach = candidate
    for _, node in ipairs(path) do
      if node.needs_destroy_to_reach then
        route.approach = nil
        break
      end
    end
  end
  if route.approach and job.orders and route.gathering then
    route.bend, route.exit = bend(job, route, path, candidate)
  end
  if not route.approach then
    route.rejected = candidate
    route.misses = route.misses or {}
    route.misses[#route.misses + 1] = candidate
  end
end

local function probe(job, unit, point, radius)
  local r, swarm = job.route, storage.swarm
  if swarm.probe_tick == game.tick then return false end
  swarm.probes = swarm.probes or {}
  if table_size(swarm.probes) >= 4 then return false end
  local prototype = unit.prototype
  r.probe = job.spec.surface.request_path{
    start = unit.position, goal = point, radius = radius, force = job.spec.force,
    bounding_box = prototype.collision_box, collision_mask = prototype.collision_mask,
    entity_to_ignore = unit, pathfind_flags = {cache = false, low_priority = true},
  }
  r.probe_until = game.tick + 60
  r.path_checks = (r.path_checks or 0) + 1
  swarm.probes[r.probe], swarm.probe_tick = job.id, game.tick
  return true
end

function routes.contact(job, target)
  local r = job.route
  if r.focus == target or not target.prototype.is_building then return true end
  if r.contact then
    local result = r.contact
    if result.target == target and not result.ready and game.tick < r.probe_until then return end
    routes.cancel_check(r)
    if result.target == target and result.ready and not result.retry then
      r.contact_tries = nil
      return not result.blocked
    end
    if result.target ~= target then r.contact_tries = nil end
  end
  local best, reach, goal = nil, 0, target.position
  local bounds = target.bounding_box
  local size = math.sqrt(query.distance_squared(bounds.left_top, bounds.right_bottom)) * 0.5
  for _, unit in ipairs(job.members) do
    local attack = unit.prototype.attack_parameters
    local radius = math.min(64, size + (attack and attack.range or 0) + 0.75)
    local d = query.distance_squared(unit.position, goal)
    if d <= radius ^ 2 then return true end
    if radius > reach and d <= 64 ^ 2 then best, reach = unit, radius end
  end
  if not best then return true end
  if (r.contact_tries or 0) >= 3 then return false end
  if r.probe or not probe(job, best, goal, reach) then return end
  r.contact_tries = (r.contact_tries or 0) + 1
  r.contact = {target = target}
end

local function check_path(job, point)
  local r = job.route
  if r.checked == r.index then return false end
  for _, unit in ipairs(job.members) do
    if unit.name == r.prototype and query.distance_squared(unit.position, point) <= 256 ^ 2 then
      if not probe(job, unit, point, 0.75) then return false end
      r.candidate, r.checked = point, r.index
      return true
    end
  end
  return false
end

function routes.target(job, route, index, retry)
  local point = route.points[index]
  if not generated(job.spec.surface, point) then
    return nil, "ungenerated_destination"
  end
  if retry > 0 and route.probe then
    if game.tick < route.probe_until then
      return nil, "checking_path"
    end
    routes.cancel_check(route)
  end
  local approach = route.approach
  if retry > 0 and approach
    and query.distance_squared(approach, point) <= route.fallback_radius ^ 2 + 0.000001
    and query.distance_squared(approach, route.target) >= 1 and clear(job, route, approach) then
    return approach
  end
  local from = job.members[1].position
  local open = clear(job, route, point) or query.distance_squared(from, point) < 0.01
  if open and retry == 0 then
    return point
  end
  if retry > 0 and open and job.orders and route.gathering and route.center then
    from = {x = 2 * point.x - route.center.x, y = 2 * point.y - route.center.y}
  end
  local other = alternative(job, route, point, from, retry)
  if other then
    if retry > 0 and check_path(job, other) then
      return nil, "checking_path"
    end
    return other
  end
  if open then
    return point
  end
  return nil, "blocked_destination"
end

return routes

local query = require("core.query")
local policy = require("permissions.policy")
local movement = require("navigation.movement")
local expansion = {}

local ranges = {
  interval = {60, 216000, 3600}, min_distance = {16, 256, 32}, max_distance = {16, 256, 96},
  min_units = {1, 100, 5}, max_units = {1, 100, 10}, leave = {0, 155, 2},
  radius = {1, 128, 32}, spacing = {8, 256, 24}, timeout = {60, 216000, 3600},
  population_limit = {1, 1000000, 1000}, colony_limit = {1, 1000, 10},
  min_population = {0, 1000000, 0}, min_pollution = {0, 1000000, 0},
  min_evolution = {0, 100, 0}, limit_radius = {16, 512, 128}, clearance = {1, 128, 24},
}
local fields = {
  origin = true, sites = true, names = true, spawner = true, allow_wander = true,
  avoid_forces = true,
}

local function spawner(name)
  local prototype = type(name) == "string" and prototypes.entity[name]
  return prototype and prototype.type == "unit-spawner"
end

local function list(values, convert)
  if not query.plain(values) then
    return
  end
  local items, count, highest = {}, 0, 0
  for i, value in pairs(values) do
    if not query.integer(i, 1, 32) then
      return
    end
    local item = convert(value)
    if not item then
      return
    end
    items[i] = item
    count, highest = count + 1, math.max(highest, i)
  end
  if count > 0 and highest == count then
    return items
  end
end

local function force(name)
  return type(name) == "string" and game.forces[name]
end

local function in_range(x, site)
  local d = query.distance_squared(x.origin, site)
  return d >= x.min_distance ^ 2 and d <= x.max_distance ^ 2
end

function expansion.validate(p, options)
  if not query.plain(options) then
    return nil, "invalid_expansion"
  end
  for key in pairs(options) do
    if not ranges[key] and not fields[key] then
      return nil, "unknown_option"
    end
  end
  local x = {attempts = 0, built = 0}
  for key, range in pairs(ranges) do
    local n = options[key]
    if n == nil then
      n = range[3]
    end
    if not query.integer(n, range[1], range[2]) then
      return nil, "invalid_" .. key
    end
    x[key] = n
  end
  if x.min_population >= x.population_limit or x.min_distance > x.max_distance
    or x.min_units > x.max_units then
    return nil, "invalid_bounds"
  end
  x.origin = query.position(options.origin)
  if not x.origin then
    return nil, "invalid_position"
  end
  if not spawner(options.spawner) then
    return nil, "invalid_spawner"
  end
  x.spawner = options.spawner
  x.names = query.unit_names(options.names)
  if not x.names or #x.names == 0 then
    return nil, "invalid_names"
  end
  if options.allow_wander ~= nil and type(options.allow_wander) ~= "boolean" then
    return nil, "invalid_allow_wander"
  end
  x.allow_wander = options.allow_wander
  if options.sites ~= nil then
    x.sites = list(options.sites, query.position)
    if not x.sites then
      return nil, "invalid_sites"
    end
    for _, pos in ipairs(x.sites) do
      if not in_range(x, pos) then
        return nil, "site_out_of_range"
      end
    end
  end
  if options.avoid_forces ~= nil then
    x.avoid = list(options.avoid_forces, force)
    if not x.avoid then
      return nil, "invalid_avoid_forces"
    end
  end
  x.due = game.tick + x.interval
  x.policy = policy.get(p.force)
  if x.policy then
    local grant = x.policy
    if grant.owner ~= p.owner or not grant.allow_expansion or not grant.allow_automation then
      return nil, "expansion_denied"
    end
    local denied = policy.check{policy = grant, force = p.force, surface = p.surface}
    if denied then
      return nil, denied
    end
    if x.max_units > grant.max_units then
      return nil, "unit_limit"
    end
    if x.max_units > grant.max_reserved then
      return nil, "team_limit"
    end
  end
  return x
end

local function site_for(x)
  local n = x.attempts - 1
  if x.sites then
    return x.sites[n % #x.sites + 1]
  end
  local angle = n * 2.399963229728653
  local distance = x.min_distance + (x.max_distance - x.min_distance) * ((n * 7) % 17) / 16
  return {
    x = x.origin.x + distance * math.cos(angle),
    y = x.origin.y + distance * math.sin(angle),
  }
end

local function generated(surface, site, size)
  for dx = -1, 1, 2 do
    for dy = -1, 1, 2 do
      local cx = math.floor((site.x + size * dx) / 32)
      local cy = math.floor((site.y + size * dy) / 32)
      if not surface.is_chunk_generated({cx, cy}) then
        return false
      end
    end
  end
  return true
end

local function check_site(p, x, site)
  local s = p.surface
  if x.policy ~= policy.get(p.force) then
    return "policy_changed"
  end
  if not spawner(x.spawner) then
    return "prototype_removed"
  end
  for _, name in ipairs(x.names) do
    if not prototypes.entity[name] or prototypes.entity[name].type ~= "unit" then
      return "prototype_removed"
    end
  end
  if s.count_entities_filtered{
    force = p.force, type = "unit-spawner", position = x.origin, radius = 2, limit = 1,
  } == 0 then
    return "origin_lost"
  end
  if not generated(s, site, 8) then
    return "ungenerated_destination"
  end
  if x.avoid then
    for _, other in ipairs(x.avoid) do
      if not other.valid then
        return "force_removed"
      end
    end
    if s.count_entities_filtered{
      force = x.avoid, position = site, radius = x.clearance, limit = 1,
    } > 0 then
      return "protected_area"
    end
  end
  if s.count_entities_filtered{
    force = p.force, type = "unit-spawner", position = site, radius = x.limit_radius,
    limit = x.colony_limit,
  } >= x.colony_limit then
    return "colony_limit"
  end
  if (x.min_evolution or 0) > 100 * p.force.get_evolution_factor(s) then
    return "low_evolution"
  end
  if (x.min_pollution or 0) > 0 and s.get_pollution(x.origin) < x.min_pollution then
    return "low_pollution"
  end
  local count = s.count_entities_filtered{
    force = p.force, name = x.names, position = x.origin, radius = x.limit_radius,
    limit = x.population_limit,
  }
  if count < (x.min_population or 0) then
    return "low_population"
  elseif count >= x.population_limit then
    return "population_limit"
  end
  if s.count_entities_filtered{
    type = "unit-spawner", position = site, radius = x.spacing, limit = 1,
  } > 0 then
    return "nest_spacing"
  end
  if not s.can_place_entity{name = x.spawner, position = site, force = p.force} then
    return "site_blocked"
  end
end

local function start(p, x, site, api)
  local err = check_site(p, x, site)
  if err then
    return err
  end
  local result = api.reserve_swarm{
    owner = p.owner, surface = p.surface.name, force = p.force.name, position = x.origin,
    radius = x.radius, names = x.names, min_units = x.min_units, max_units = x.max_units,
    leave = x.leave, ttl = x.timeout, allow_wander = x.allow_wander, single_wander = x.allow_wander,
  }
  if not result.ok then
    return result.error
  end
  local id = result.operation.id
  local job = storage.swarm.active[id]
  local distance = math.sqrt(query.distance_squared(x.origin, site))
  local point = {
    x = site.x + 10 * (x.origin.x - site.x) / distance,
    y = site.y + 10 * (x.origin.y - site.y) / distance,
  }
  local reason = policy.command(job.spec, "expansion")
  local route, problem = movement.prepare(job, {destination = point, radius = 8})
  if reason or not route or not movement.has_slot() then
    api.cancel_operation(p.owner, id)
    return reason or problem or "movement_limit"
  end
  x.pending, x.site, job.expedition = id, site, x
  policy.charge(job.spec)
  local issue = movement.start(job, route)
  if issue then
    api.cancel_operation(p.owner, id)
    return issue
  end
end

function expansion.dispatch(p, x, api)
  x.attempts, x.due = x.attempts + 1, game.tick + x.interval
  x.reason = start(p, x, site_for(x), api)
end

local function settle(job, x)
  local spec = job.spec
  local err = check_site(spec, x, x.site)
  if err then
    return err
  end
  local nest = spec.surface.create_entity{
    name = x.spawner, force = spec.force, position = x.site, move_stuck_players = false,
    create_build_effect_smoke = false, snap_to_grid = false,
  }
  if not nest then
    return "site_blocked"
  end
  if not job.members[1].destroy() then
    nest.destroy()
    return "settler_unavailable"
  end
  x.built = x.built + 1
  script.raise_script_built{entity = nest}
end

function expansion.finish(job, state, reason)
  local x = job.expedition
  if state == "completed" then
    if job.route.home_index then
      reason = "recalled"
    else
      reason = settle(job, x)
      if reason then
        state = "failed"
      end
    end
  end
  x.pending, x.reason = nil, reason or state
  return state, reason
end

function expansion.summary(x)
  if x then
    return {
      attempts = x.attempts, built = x.built, pending = x.pending, next_attempt = x.due,
      site = x.site, reason = x.reason, interval = x.interval, spawner = x.spawner,
    }
  end
end

return expansion

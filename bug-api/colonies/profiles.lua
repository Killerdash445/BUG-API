local query = require("core.query")
local policy = require("permissions.policy")
local expansion = require("colonies.expansion")
local operations = require("core.operations")
local profiles = {api = {}}
local api = profiles.api
local failure = query.failure
local maximum = operations.limits.max_profiles

local rates = {
  minimum = {0, 1, 0}, maximum = {0, 1, 1}, per_minute = {-1, 1, 0},
  taper = {0, 1, 0}, per_pollution = {-1, 1, 0}, per_nest_lost = {-1, 1, 0},
}

local function evolution(profile, options)
  if not query.plain(options) then
    return nil, "invalid_evolution"
  end
  for key in pairs(options) do
    if not rates[key] and key ~= "position" and key ~= "initial" and key ~= "interval" then
      return nil, "unknown_option"
    end
  end
  local e = {last = game.tick, losses = 0}
  for key, range in pairs(rates) do
    local value = options[key]
    if value == nil then
      value = range[3]
    end
    if not query.number_in(value, range[1], range[2]) then
      return nil, "invalid_" .. key
    end
    e[key] = value
  end
  if e.minimum > e.maximum then
    return nil, "invalid_bounds"
  end
  if options.position ~= nil or e.per_pollution ~= 0 then
    e.position = query.position(options.position)
    if not e.position then
      return nil, "invalid_position"
    end
  end
  if options.interval ~= nil and not query.integer(options.interval, 60, 216000) then
    return nil, "invalid_interval"
  end
  e.interval = options.interval or 300
  local value = options.initial
  if value == nil then
    value = profile.force.get_evolution_factor(profile.surface)
  end
  if not query.number_in(value, 0, 1) then
    return nil, "invalid_initial"
  end
  e.value = math.max(e.minimum, math.min(e.maximum, value))
  return e
end

local function update(profile, e)
  local now = game.tick
  local minutes = (now - e.last) / 3600
  local pollution = e.position and profile.surface.get_pollution(e.position) or 0
  local delta = minutes * (e.per_minute + pollution * e.per_pollution)
  if (e.taper or 0) > 0 and e.maximum > e.minimum then
    local fraction = (e.value - e.minimum) / (e.maximum - e.minimum)
    delta = delta * (1 - e.taper * (delta < 0 and 1 - fraction or fraction))
  end
  local value = e.value + delta + e.losses * e.per_nest_lost
  e.value = math.max(e.minimum, math.min(e.maximum, value))
  e.last, e.losses = now, 0
  profile.force.set_evolution_factor(e.value, profile.surface)
end

local function died(event)
  local entity = event.entity
  if not entity.valid then
    return
  end
  for _, profile in ipairs(storage.management.profiles) do
    local e = profile.evolution
    if e and e.per_nest_lost ~= 0 and profile.force == entity.force
      and profile.surface == entity.surface then
      e.losses = e.losses + 1
      return
    end
  end
end

local function valid(p)
  return p.force.valid and p.surface.valid and policy.owner(p.owner)
    and p.force.index == p.force_id and p.surface.index == p.surface_id
end

local function tick()
  local state = storage.management
  local list = state.profiles
  local index = state.cursor <= #list and state.cursor or 1
  local p = list[index]
  if not p then
    return
  end
  if not valid(p) then
    table.remove(list, index)
    profiles.bind()
    return
  end
  state.cursor = index + 1
  local e = p.evolution
  if e and game.tick >= e.last + e.interval then
    update(p, e)
  end
  local x = p.expansion
  if x and not x.pending and game.tick >= x.due then
    expansion.dispatch(p, x, operations.api)
  end
end

function profiles.bind()
  local state = storage.management
  local active = state and state.profiles and #state.profiles > 0
  script.on_nth_tick(2, active and tick or nil)
  if active then
    for _, p in ipairs(state.profiles) do
      if p.evolution and p.evolution.per_nest_lost ~= 0 then
        script.on_event(defines.events.on_entity_died, died, {
          {filter = "type", type = "unit-spawner"},
        })
        return
      end
    end
  end
  script.on_event(defines.events.on_entity_died, nil)
end

function profiles.configure()
  local state = storage.management
  for i = #state.profiles, 1, -1 do
    if not valid(state.profiles[i]) then
      table.remove(state.profiles, i)
    end
  end
  for index, p in pairs(state.teams) do
    if not p.force.valid or p.force.index ~= index or not policy.owner(p.owner) then
      state.teams[index] = nil
    end
  end
  profiles.bind()
end

local function locate(owner, name, world)
  if not policy.owner(owner) then
    return nil, "invalid_owner"
  end
  local force = type(name) == "string" and game.forces[name]
  local surface = type(world) == "string" and game.get_surface(world)
  if not force then
    return nil, "invalid_force"
  elseif not surface then
    return nil, "invalid_surface"
  end
  for i, p in ipairs(storage.management.profiles) do
    if p.force == force and p.surface == surface then
      if p.owner ~= owner then
        return nil, "profile_owner"
      end
      return p, i
    end
  end
  return {
    owner = owner, force = force, surface = surface,
    force_id = force.index, surface_id = surface.index,
  }
end

local function status(p)
  return {
    ok = true, force = p.force.name, surface = p.surface.name,
    evolution = p.evolution, current = p.force.get_evolution_factor(p.surface),
    expansion = expansion.summary(p.expansion),
  }
end

local function set(owner, name, world, kind, options)
  local p, index = locate(owner, name, world)
  if not p then
    return failure(index)
  end
  local list = storage.management.profiles
  if kind == "expansion" and p.expansion and p.expansion.pending then
    return failure("expansion_busy")
  end
  if options == false then
    p[kind] = nil
    if index and not p.evolution and not p.expansion then
      table.remove(list, index)
    end
  else
    if not index and #list >= maximum then
      return failure("profile_limit")
    end
    local parse = kind == "evolution" and evolution or expansion.validate
    local value, err = parse(p, options)
    if not value then
      return failure(err)
    end
    p[kind] = value
    if not index then
      list[#list + 1] = p
    end
    if kind == "evolution" then
      update(p, value)
    end
  end
  profiles.bind()
  return status(p)
end

function api.set_evolution(owner, force, surface, options)
  return set(owner, force, surface, "evolution", options)
end

function api.set_expansion(owner, force, surface, options)
  return set(owner, force, surface, "expansion", options)
end

function api.get_profile(owner, force, surface)
  local p, err = locate(owner, force, surface)
  return p and status(p) or failure(err)
end

return profiles

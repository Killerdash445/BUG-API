local query = require("core.query")
local policy = {api = {}}
local api = policy.api
local failure = query.failure

local flags = {
  admins_only = true, allow_automation = false, allow_move = false, allow_attack = false,
  allow_expansion = false,
}
local ranges = {
  max_units = {1, 100, 100}, max_active = {1, 64, 64}, max_reserved = {1, 6400, 6400},
  cooldown = {0, 216000, 0}, global_cooldown = {0, 216000, 0},
  player_cooldown = {0, 216000, 0},
}
local lists = {
  teams = true, surfaces = true, protected_names = true, protected_ids = true,
}

function policy.owner(name)
  return type(name) == "string" and name ~= script.mod_name and name ~= "base"
    and script.active_mods[name] ~= nil
end

local function index_list(values, validate, maximum)
  if values == nil then
    return {}
  end
  if not query.plain(values) then
    return
  end
  local result, highest, count = {}, 0, 0
  for i, value in pairs(values) do
    if not query.integer(i, 1, maximum) then
      return
    end
    local item = validate(value)
    if not item or result[value] then
      return
    end
    result[value] = item
    count, highest = count + 1, math.max(highest, i)
  end
  if count == highest then
    return result
  end
end

local function force(name)
  return type(name) == "string" and game.forces[name]
end

local function surface(name)
  return type(name) == "string" and game.get_surface(name)
end

local function unit(name)
  local prototype = type(name) == "string" and prototypes.entity[name]
  return prototype and prototype.type == "unit"
end

local function id(value)
  return query.integer(value, 1, 9007199254740991)
end

local function parse(options)
  if not query.plain(options) then
    return nil, "invalid_policy"
  end
  for key in pairs(options) do
    if flags[key] == nil and not ranges[key] and not lists[key] then
      return nil, "unknown_option"
    end
  end
  local p = {}
  for key, default in pairs(flags) do
    local value = options[key]
    if value == nil then
      value = default
    end
    if type(value) ~= "boolean" then
      return nil, "invalid_" .. key
    end
    p[key] = value
  end
  for key, range in pairs(ranges) do
    local value = options[key]
    if value == nil then
      value = range[3]
    end
    if not query.integer(value, range[1], range[2]) then
      return nil, "invalid_" .. key
    end
    p[key] = value
  end
  p.teams = index_list(options.teams, force, 64)
  p.surfaces = index_list(options.surfaces, surface, 64)
  p.names = index_list(options.protected_names, unit, 64)
  p.ids = index_list(options.protected_ids, id, 256)
  if not p.teams or not p.surfaces or not p.names or not p.ids then
    return nil, "invalid_policy_list"
  end
  return p
end

function policy.get(source)
  local p = storage.management.teams[source.index]
  if p and p.force.valid and p.force == source then
    return p
  end
end

local function totals(source)
  local active, reserved = 0, 0
  for _, job in pairs(storage.swarm.active) do
    if job.spec.force == source then
      active = active + 1
      reserved = reserved + (job.spec.capacity or #job.members)
    end
  end
  return active, reserved
end

local function ready(p, player)
  local global = p.global_cooldown > 0 and storage.management.global_ready or 0
  local personal = player and p.players[player.index] or 0
  return math.max(p.ready, global, personal)
end

function api.get_team_status(owner, name, player_index)
  local source = force(name)
  if not source then
    return failure("invalid_force")
  end
  local p = policy.get(source)
  if not policy.owner(owner) or (p and p.owner ~= owner) then
    return failure("policy_owner")
  end
  local player
  if player_index ~= nil then
    player = query.integer(player_index, 1, 65535) and game.get_player(player_index)
    if not player then
      return failure("invalid_player")
    end
  end
  local active, reserved = totals(source)
  return {
    ok = true, managed = p ~= nil, operations = active, capacity = reserved,
    ready_tick = p and ready(p, player) or 0, tick = game.tick,
    max_units = p and p.max_units, max_active = p and p.max_active,
    max_reserved = p and p.max_reserved, admins_only = p and p.admins_only,
    allow_automation = p and p.allow_automation, allow_move = p and p.allow_move,
    allow_attack = p and p.allow_attack, allow_expansion = p and p.allow_expansion,
  }
end

local function has_surface(surfaces, current)
  if surfaces[current.name] == current then
    return true
  end
  for _, surface in pairs(surfaces) do
    if surface == current then
      return true
    end
  end
  return false
end

local function unchanged(old, p)
  for key in pairs(flags) do
    if p[key] ~= old[key] then
      return false
    end
  end
  for key in pairs(ranges) do
    if p[key] ~= old[key] then
      return false
    end
  end
  for _, key in ipairs{"teams", "surfaces", "names", "ids"} do
    if table_size(p[key]) ~= table_size(old[key]) then
      return false
    end
    for name, value in pairs(p[key]) do
      if old[key][name] ~= value
        and (key ~= "surfaces" or not has_surface(old.surfaces, value)) then
        return false
      end
    end
  end
  return true
end

function api.set_team_policy(owner, name, options)
  if not policy.owner(owner) then
    return failure("invalid_owner")
  end
  local source = force(name)
  if not source then
    return failure("invalid_force")
  end
  local old = policy.get(source)
  if old and old.owner ~= owner then
    return failure("policy_owner")
  end
  for _, job in pairs(storage.swarm.active) do
    if job.spec.force == source and (not old or job.launching) then
      return failure("team_busy")
    end
  end
  local p
  if options ~= false then
    local err
    p, err = parse(options)
    if not p then
      return failure(err)
    end
    if old and unchanged(old, p) then
      return api.get_team_status(owner, name)
    end
    p.owner, p.force = owner, source
    p.ready, p.players = old and old.ready or 0, old and old.players or {}
  end
  storage.management.teams[source.index] = p
  return api.get_team_status(owner, name)
end

function policy.check(spec)
  local p = spec.policy
  if not p then
    return
  end
  if policy.get(spec.force) ~= p then
    return "policy_changed"
  end
  if next(p.surfaces) and not has_surface(p.surfaces, spec.surface) then
    return "surface_denied"
  end
  local player = spec.player
  if not player then
    if not p.allow_automation then
      return "automation_denied"
    end
  elseif not player.valid or not player.connected or player.force ~= spec.actor_force
    or p.teams[player.force.name] ~= player.force or (p.admins_only and not player.admin) then
    return "player_denied"
  end
end

function policy.attach(spec, index)
  local p = policy.get(spec.force)
  if not p then
    if index ~= nil then
      return "policy_required"
    end
    return
  end
  if p.owner ~= spec.owner then
    return "policy_owner"
  end
  spec.policy = p
  if index ~= nil then
    local player = query.integer(index, 1, 65535) and game.get_player(index)
    if not player then
      return "invalid_player"
    end
    spec.player, spec.actor_force = player, player.force
  end
  local err = policy.check(spec)
  if err then
    return err
  end
  if game.tick < ready(p, spec.player) then
    return "cooldown"
  end
  spec.capacity = spec.ids and #spec.ids or spec.max_units
  if spec.capacity > p.max_units then
    return "unit_limit"
  end
  local active, reserved = totals(spec.force)
  if active >= p.max_active or reserved + spec.capacity > p.max_reserved then
    return "team_limit"
  end
end

function policy.protected(spec, entity)
  local p = spec.policy
  return p and (p.names[entity.name] or p.ids[entity.unit_number])
end

function policy.can_split(spec)
  local p = spec.policy
  return not p or totals(spec.force) < p.max_active
end

function policy.command(spec, action, pending)
  local p = spec.policy
  if not p then
    return
  end
  local player = spec.player
  if action == "expansion" then
    if not p.allow_expansion then
      return "expansion_denied"
    end
  elseif not p.allow_move or (action == "attack_area" and not p.allow_attack) then
    return "command_denied"
  end
  if game.tick < ready(p, player) then
    return "cooldown"
  end
  if pending then
    local key = player and player.index .. "/" .. spec.force.index
    if pending[p] or (key and pending[key]) or (p.global_cooldown > 0 and pending.global) then
      return "cooldown"
    end
    if p.cooldown > 0 then
      pending[p] = true
    end
    if p.global_cooldown > 0 then
      pending.global = true
    end
    if key and p.player_cooldown > 0 then
      pending[key] = true
    end
  end
end

function policy.charge(spec, start)
  local p, player = spec.policy, spec.player
  if not p then
    return
  end
  local tick = start or game.tick
  p.ready = p.cooldown > 0 and tick + p.cooldown or 0
  if p.global_cooldown > 0 then
    storage.management.global_ready = tick + p.global_cooldown
  end
  if player and p.player_cooldown > 0 then
    p.players[player.index] = tick + p.player_cooldown
  end
end

return policy

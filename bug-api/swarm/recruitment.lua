local query = require("core.query")
local registry = require("core.registry")
local policy = require("permissions.policy")
local recruitment = {}
local limits = {
  max_units = 100,
  max_operations = 64,
  max_profiles = 30,
  max_ttl = 216000,
  history = 64,
  interval = 10,
  queue_budget = 4,
  max_waypoints = 8,
  max_steps = 12,
  max_cycles = 16,
  max_batch = 16,
  attack_interval = 60,
  max_retries = 3,
  max_starts_per_tick = 4,
  max_scheduled_members_per_tick = 160,
  max_replacements = 100,
  replacement_interval = 60,
  replacement_batch = 8,
}
recruitment.limits = limits

local defaults = {min_units = 1, max_units = 10, leave = 0, ttl = 1800, priority = 0}
local options = {owner = true, allow_wander = true, player_index = true, single_wander = true}

recruitment.owner = policy.owner

function recruitment.exact_ids(ids)
  if not query.plain(ids) then
    return
  end
  local result, seen = {}, {}
  local highest = 0
  for index, id in pairs(ids) do
    if not query.integer(index, 1, limits.max_units)
      or not query.integer(id, 1, 9007199254740991) or seen[id] then
      return
    end
    seen[id] = true
    highest = math.max(highest, index)
    result[#result + 1] = id
  end
  if highest > 0 and highest == #result then
    table.sort(result)
    return result
  end
end

function recruitment.validate(request)
  if not query.plain(request) then
    return nil, "invalid_query"
  end
  if not recruitment.owner(request.owner) then
    return nil, "invalid_owner"
  end
  local params = {}
  for key, value in pairs(request) do
    if key ~= "ids" and not options[key] and defaults[key] == nil then
      params[key] = value
    end
  end
  if params.limit ~= nil then
    return nil, "unknown_option"
  end
  local exact = request.ids ~= nil
  if exact then
    if params.radius ~= nil or params.position ~= nil or params.names ~= nil
      or request.min_units ~= nil or request.max_units ~= nil or request.leave ~= nil then
      return nil, "conflicting_options"
    end
  else
    params.limit = query.max_results
  end
  local surface, filter = query.validate(params, not exact)
  if not surface then
    return nil, filter
  end

  local spec = {owner = request.owner, force = filter.force, surface = surface, filter = filter}
  if exact then
    spec.ids = recruitment.exact_ids(request.ids)
    if not spec.ids then
      return nil, "invalid_ids"
    end
    spec.filter = nil
  end
  for key, default in pairs(defaults) do
    spec[key] = request[key]
    if spec[key] == nil then
      spec[key] = default
    end
  end
  if not query.integer(spec.max_units, 1, limits.max_units)
    or not query.integer(spec.min_units, 1, spec.max_units) then
    return nil, "invalid_size"
  end
  if not query.integer(spec.leave, 0, query.max_results - spec.min_units) then
    return nil, "invalid_leave"
  end
  if not query.integer(spec.ttl, 1, limits.max_ttl) then
    return nil, "invalid_ttl"
  end
  if not query.integer(spec.priority, 0, 9) then
    return nil, "invalid_priority"
  end
  if request.allow_wander ~= nil and type(request.allow_wander) ~= "boolean" then
    return nil, "invalid_allow_wander"
  end
  spec.allow_wander = request.allow_wander == true
  if request.single_wander ~= nil and (type(request.single_wander) ~= "boolean"
    or (request.single_wander and not spec.allow_wander)) then
    return nil, "invalid_allow_wander"
  end
  spec.single_wander = request.single_wander == true or nil
  spec.force_name = spec.force.name
  spec.surface_name = surface.name
  local denied = policy.attach(spec, request.player_index)
  if denied then
    return nil, denied
  end
  return spec
end

function recruitment.scope_error(spec)
  if not spec.force.valid then
    return "force_removed"
  elseif not spec.surface.valid then
    return "surface_removed"
  end
  return policy.check(spec)
end

function recruitment.configuration_error(spec)
  if not recruitment.owner(spec.owner) then
    return "owner_removed"
  end
  if spec.ids then
    return
  end
  for _, name in ipairs(spec.filter.name) do
    local prototype = prototypes.entity[name]
    if not prototype or prototype.type ~= "unit" then
      return "prototype_removed"
    end
  end
end

local function eligible(unit, spec)
  if not unit.valid or not unit.active then
    return false
  end
  local controller = unit.commandable
  local activity = query.activity(unit, controller)
  if activity == "idle" then
    return true
  end
  if not spec.allow_wander or activity ~= "commanded" then
    return false
  end
  local order = controller.command
  if spec.single_wander and order and order.type == defines.command.compound
    and order.commands and #order.commands == 1 then
    order = order.commands[1]
  end
  return order and order.type == defines.command.wander and order.radius == 10
    and order.distraction == defines.distraction.by_enemy and not order.wander_in_group
    and not order.ticks_to_wait and not order.destination
end

local function by_id(spec)
  local selected = {}
  for _, id in ipairs(spec.ids) do
    local unit = registry.get(id)
    if not unit then
      return {}, 0, false, "unit_not_found"
    end
    if unit.force ~= spec.force or unit.surface ~= spec.surface then
      return {}, 0, false, "scope_changed"
    end
    if policy.protected(spec, unit) then
      return {}, 0, false, "unit_protected"
    end
    if not storage.swarm.locks[id] and eligible(unit, spec) then
      selected[#selected + 1] = {id = id, unit = unit}
    end
  end
  return #selected == #spec.ids and selected or {}, #selected, false
end

function recruitment.nearest(a, b)
  if a.distance == b.distance then
    return a.id < b.id
  end
  return a.distance < b.distance
end

function recruitment.available(spec, skip_count)
  if spec.ids then
    return by_id(spec)
  end
  local filter = spec.filter
  local matches = #filter.name > 0 and spec.surface.find_entities_filtered(filter) or {}
  local candidates = {}
  local locks = storage.swarm.locks
  local size = math.min(query.max_results, #matches)
  local required = spec.min_units + spec.leave
  for i = 1, size do
    if skip_count and #candidates + size - i + 1 < required then
      return {}, nil, #matches > query.max_results
    end
    local unit = matches[i]
    local id = unit.unit_number
    if not locks[id] and not policy.protected(spec, unit) and eligible(unit, spec) then
      candidates[#candidates + 1] = {
        id = id, unit = unit, distance = query.distance_squared(unit.position, filter.position),
      }
    end
  end
  local count = math.min(#candidates - spec.leave, spec.max_units)
  local selected = {}
  if count >= spec.min_units then
    table.sort(candidates, recruitment.nearest)
    for i = 1, count do
      selected[i] = candidates[i]
    end
  end
  return selected, #candidates, #matches > query.max_results
end

function recruitment.member_issue(unit, spec)
  if not unit.valid then
    return "unit_removed"
  elseif unit.force ~= spec.force or unit.surface ~= spec.surface then
    return "scope_changed"
  elseif not eligible(unit, spec) then
    return "unit_busy"
  end
end

function recruitment.member_error(job)
  for _, unit in ipairs(job.members) do
    local issue = recruitment.member_issue(unit, job.spec)
    if issue then
      return issue
    end
  end
end

return recruitment

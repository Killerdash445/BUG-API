local registry = require("core.registry")
local query = require("core.query")
local operations = require("core.operations")
local api = {classify_unit = require("combat.creatures").classify}

local function snapshot(unit)
  return {
    id = unit.unit_number,
    name = unit.name,
    force = unit.force.name,
    surface = unit.surface.name,
    position = unit.position,
    activity = query.activity(unit),
    reserved = storage.swarm.locks[unit.unit_number] ~= nil,
  }
end

function api.get_capabilities(requested)
  if requested ~= nil and requested ~= 1 then
    return query.failure("unsupported_api_version")
  end
  local features = {}
  for method in pairs(api) do
    features[method] = true
  end
  return {
    ok = true,
    version = script.active_mods[script.mod_name], api_version = 1,
    supported_api_versions = {1},
    max_radius = query.max_radius,
    max_results = query.max_results,
    max_names = query.max_names,
    features = features,
    release_stragglers = true,
    adaptive_travel = true,
    objectives = {priority = true, area = true, escort = true},
    recruitment_breakdown = true, visible_previews = true,
    squad_departure = true,
    tactical_combat = true, objective_combat = true,
    regional_memory = true,
    operation_event = "bug-api-operation-changed",
    local_path = true,
    navigation_modes = {native = true, adaptive = true, wide = true, regional = true},
    movement_diagnostics = true,
    limits = operations.limits,
  }
end

function api.count_units(options)
  local surface, filter = query.validate(options, false)
  if not surface then
    return query.failure(filter)
  end
  local count = #filter.name > 0 and surface.count_entities_filtered(filter) or 0
  return {ok = true, count = count}
end

function api.find_units(options)
  local surface, filter = query.validate(options, true)
  if not surface then
    return query.failure(filter)
  end

  local matches = #filter.name > 0 and surface.find_entities_filtered(filter) or {}
  local truncated = #matches == filter.limit
  if truncated then
    matches[#matches] = nil
  end
  local units = {}
  for _, unit in ipairs(matches) do
    registry.remember(unit)
    units[#units + 1] = snapshot(unit)
  end
  table.sort(units, function(a, b)
    return a.id < b.id
  end)
  return {ok = true, units = units, truncated = truncated}
end

function api.get_unit(id)
  if not query.integer(id, 1, 9007199254740991) then
    return query.failure("invalid_id")
  end
  local unit = registry.get(id)
  if not unit then
    return query.failure("unit_not_found")
  end
  return {ok = true, unit = snapshot(unit)}
end

return api

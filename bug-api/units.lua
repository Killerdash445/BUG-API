local registry = require("registry")
local api = {}
local max_radius, max_results, max_names = 256, 256, 64
local defaults = {
  "small-biter", "medium-biter", "big-biter", "behemoth-biter",
  "small-spitter", "medium-spitter", "big-spitter", "behemoth-spitter",
}
local fields = {surface = true, force = true, position = true, radius = true, names = true}

local function failure(code)
  return {ok = false, error = code}
end

local function number_in(value, minimum, maximum)
  return type(value) == "number" and value >= minimum and value <= maximum
end

local function plain(value)
  return type(value) == "table" and not value.object_name
end

local function unit_names(names)
  if names ~= nil and not plain(names) then
    return
  end

  local result, seen = {}, {}
  local count, highest = 0, 0
  for index, name in pairs(names or defaults) do
    count = count + 1
    if not number_in(index, 1, max_names) or index % 1 ~= 0 or type(name) ~= "string" then
      return
    end
    highest = math.max(highest, index)
    local prototype = prototypes.entity[name]
    if prototype and prototype.type == "unit" then
      if not seen[name] then
        seen[name] = true
        result[#result + 1] = name
      end
    elseif names then
      return
    end
  end
  if names and (count == 0 or count ~= highest) then
    return
  end
  return result
end

local function validate(query, search)
  if not plain(query) then
    return nil, "invalid_query"
  end
  for key in pairs(query) do
    if not fields[key] and not (search and key == "limit") then
      return nil, "unknown_option"
    end
  end

  local surface = type(query.surface) == "string" and game.get_surface(query.surface)
  if not surface then
    return nil, "invalid_surface"
  end
  local force = type(query.force) == "string" and game.forces[query.force]
  if not force then
    return nil, "invalid_force"
  end

  local names = unit_names(query.names)
  if not names then
    return nil, "invalid_names"
  end
  local filter = {type = "unit", force = force, name = names}
  if search or query.position ~= nil or query.radius ~= nil then
    local p = query.position
    if not plain(p) or not number_in(p.x, -1000000, 1000000)
      or not number_in(p.y, -1000000, 1000000) then
      return nil, "invalid_position"
    end
    if not number_in(query.radius, 0.01, max_radius) then
      return nil, "invalid_radius"
    end
    filter.position = {x = p.x, y = p.y}
    filter.radius = query.radius
  end
  if search then
    local limit = query.limit
    if limit == nil then
      limit = 64
    end
    if not number_in(limit, 1, max_results) or limit % 1 ~= 0 then
      return nil, "invalid_limit"
    end
    filter.limit = limit + 1
  end
  return surface, filter
end

local function activity(unit)
  local controller = unit.commandable
  if not controller then
    return "unknown"
  elseif controller.parent_group then
    return "grouped"
  elseif controller.distraction_command then
    return "distracted"
  elseif controller.has_command then
    return "commanded"
  end
  return "idle"
end

local function snapshot(unit)
  return {
    id = unit.unit_number,
    name = unit.name,
    force = unit.force.name,
    surface = unit.surface.name,
    position = unit.position,
    activity = activity(unit),
  }
end

function api.get_capabilities()
  return {
    ok = true,
    version = script.active_mods[script.mod_name],
    max_radius = max_radius,
    max_results = max_results,
    max_names = max_names,
    features = {find_units = true, count_units = true, get_unit = true},
  }
end

function api.count_units(query)
  local surface, filter = validate(query, false)
  if not surface then
    return failure(filter)
  end
  local count = #filter.name > 0 and surface.count_entities_filtered(filter) or 0
  return {ok = true, count = count}
end

function api.find_units(query)
  local surface, filter = validate(query, true)
  if not surface then
    return failure(filter)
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
  if not number_in(id, 1, 9007199254740991) or id % 1 ~= 0 then
    return failure("invalid_id")
  end
  local unit = registry.get(id)
  if not unit then
    return failure("unit_not_found")
  end
  return {ok = true, unit = snapshot(unit)}
end

return api

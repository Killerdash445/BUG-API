local helpers = {}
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

function helpers.position(p)
  if plain(p) and number_in(p.x, -1000000, 1000000) and number_in(p.y, -1000000, 1000000) then
    return {x = p.x, y = p.y}
  end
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
    local p = helpers.position(query.position)
    if not p then
      return nil, "invalid_position"
    end
    if not number_in(query.radius, 0.01, max_radius) then
      return nil, "invalid_radius"
    end
    filter.position = p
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

function helpers.integer(value, minimum, maximum)
  return number_in(value, minimum, maximum) and value % 1 == 0
end

function helpers.distance_squared(a, b)
  return (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2
end

helpers.unit_names = unit_names
helpers.validate = validate
helpers.activity = activity
helpers.failure = failure
helpers.number_in = number_in
helpers.plain = plain
helpers.max_radius = max_radius
helpers.max_results = max_results
helpers.max_names = max_names

return helpers

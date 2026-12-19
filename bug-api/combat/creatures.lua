local query = require("core.query")
local creatures = {}

local options = {
  role = {
    frontline = true, ranged = true, tank = true, flanker = true, scout = true,
    guard = true, siege = true, reserve = true, support = true, commander = true,
  },
  kind = {biological = true, mechanical = true, hybrid = true, unknown = true},
  movement = {ground = true, flying = true, amphibious = true, special = true, unknown = true},
  size = {small = true, medium = true, large = true, massive = true},
  defence = {light = true, armoured = true, resistant = true},
  intelligence = {instinctive = true, coordinated = true, tactical = true},
  behaviour = {passive = true, territorial = true, aggressive = true, protective = true},
}

function creatures.valid(overrides)
  if not query.plain(overrides) then
    return false
  end
  for key, value in pairs(overrides) do
    if key == "species" then
      if type(value) ~= "string" or #value > 64 or not value:match("^[%w_%-%.]+$") then
        return false
      end
    elseif not options[key] or not options[key][value] then
      return false
    end
  end
  return true
end

local function kind(mask)
  if mask.biological then
    return mask.mechanical and "hybrid" or "biological"
  end
  return mask.mechanical and "mechanical" or "unknown"
end

local function movement(mask, layers)
  if mask.flying then
    return "flying"
  elseif mask["ground-unit"] or layers.water_tile or layers.player then
    return "ground"
  end
  return "unknown"
end

local function size(box)
  local a, b = box.left_top, box.right_bottom
  local span = math.max(b.x - a.x, b.y - a.y)
  if span <= 0.5 then return "small" end
  if span <= 1 then return "medium" end
  if span <= 2 then return "large" end
  return "massive"
end

local function defence(resistances)
  local armour = false
  for _, value in pairs(resistances or {}) do
    if value.percent >= 0.5 then return "resistant" end
    if value.decrease > 0 or value.percent > 0 then armour = true end
  end
  return armour and "armoured" or "light"
end

function creatures.read(prototype, overrides)
  local mask = prototype.trigger_target_mask
  local layers = prototype.collision_mask.layers
  local attack = prototype.attack_parameters
  local range = attack and attack.range or 0
  local result = {
    ok = true, name = prototype.name, species = prototype.name,
    size = size(prototype.collision_box), defence = defence(prototype.resistances),
    intelligence = "instinctive", behaviour = attack and "aggressive" or "passive",
    kind = kind(mask), movement = movement(mask, layers),
    health = prototype.get_max_health(), speed = prototype.speed,
    range = range, minimum = attack and attack.min_range or 0,
    weapon = attack and attack.type,
    role = not attack and "reserve" or range > 3 and "ranged" or "frontline",
  }
  if overrides then
    for key, value in pairs(overrides) do
      result[key] = value
    end
  end
  return result, attack
end

function creatures.classify(name, overrides)
  local prototype = type(name) == "string" and prototypes.entity[name]
  if not prototype or prototype.type ~= "unit" then
    return query.failure("invalid_unit")
  elseif overrides ~= nil and not creatures.valid(overrides) then
    return query.failure("invalid_classification")
  end
  local result = creatures.read(prototype, overrides)
  return result
end

return creatures

local query = require("core.query")
local targets = {}

local categories = {
  ["ammo-turret"] = "turret", ["electric-turret"] = "turret", turret = "turret",
  ["fluid-turret"] = "turret", ["artillery-turret"] = "turret",
  unit = "unit", character = "unit", ["spider-vehicle"] = "unit", car = "unit",
  ["unit-spawner"] = "spawner", ["assembling-machine"] = "production",
  ["mining-drill"] = "production", furnace = "production",
}
local types = {}
for name in pairs(categories) do
  types[#types + 1] = name
end
table.sort(types)

local defaults = {
  attack = {turret = 100, unit = 75, spawner = 80, production = 20},
  defend = {turret = 55, unit = 100, spawner = 30, production = 0},
  escort = {turret = 60, unit = 100, spawner = 0, production = 0},
}

function targets.validate(options)
  if not defaults[options.mission] then return false end
  if options.priorities ~= nil then
    if not query.plain(options.priorities) then return false end
    for key, weight in pairs(options.priorities) do
      if not defaults.attack[key] or not query.integer(weight, 0, 100) then return false end
    end
  end
  return true
end

local function hostile(a, b)
  return a ~= b and b ~= game.forces.neutral and not a.get_friend(b) and not b.get_friend(a)
    and not a.get_cease_fire(b) and not b.get_cease_fire(a)
end

local function inside(job, step, entity)
  return entity.valid and entity.surface == job.spec.surface
    and entity.destructible and (entity.health or 0) > 0
    and query.distance_squared(entity.position, step.route.destination) <= step.attack_radius ^ 2
    and query.distance_squared(entity.position, job.route.group.position) <= 24 ^ 2
end

local function compatible(job, entity)
  local allowed = job.route.composition.allowed
  return not allowed or allowed[entity.name] == true
end

function targets.allowed(job, step, entity)
  return inside(job, step, entity) and hostile(job.spec.force, entity.force)
    and compatible(job, entity)
end

local function score(context, target, kind, weight)
  local opts = context.options
  local point = target.position
  local distance = math.sqrt(query.distance_squared(context.center, point))
  local offset = math.sqrt(query.distance_squared(context.anchor, point))
  local health = target.health / math.max(1, target.max_health)
  local rating = weight - distance * context.style.distance + (1 - health) * 12
  if opts.mission == "escort" then
    rating = rating - offset * 6
  elseif opts.mission == "defend" then
    rating = rating - offset * 3
  end
  if kind == "turret" and target.active then
    rating = rating + 8
  elseif kind == "unit" then
    rating = rating + context.style.intercept
  end
  if target == context.previous then rating = rating + 8 end
  return rating
end

function targets.choose(job, step, style)
  local forces = {}
  for _, other in pairs(game.forces) do
    if hostile(job.spec.force, other) then forces[#forces + 1] = other end
  end
  if #forces == 0 then return nil, 0 end
  local opts = step.tactics
  local context = {
    options = opts, center = job.route.group.position, anchor = step.route.destination,
    previous = job.route.focus, style = style,
  }
  local candidates = job.spec.surface.find_entities_filtered{
    position = context.anchor, radius = step.attack_radius, type = types,
    limit = 48, force = forces,
  }
  local threat, highest, best = 0, -math.huge
  for _, entity in ipairs(candidates) do
    if inside(job, step, entity) then
      local kind = categories[entity.type]
      if kind == "turret" then
        threat = threat + (entity.active and 4 or 1)
      elseif kind == "unit" then
        threat = threat + 1
      end
      local weight = opts.priorities and opts.priorities[kind] or defaults[opts.mission][kind]
      local within = not style.tether or query.distance_squared(entity.position, context.anchor)
        <= (step.attack_radius * style.tether) ^ 2
      if within and weight > 0 and (kind ~= "production" or opts.mission == "attack")
        and compatible(job, entity) then
        local rating = score(context, entity, kind, weight)
        local tie = rating == highest and (entity.unit_number or 0) < (best.unit_number or 0)
        if rating > highest or tie then
          best, highest = entity, rating
        end
      end
    end
  end
  return best, threat, best and categories[best.type]
end

targets.hostile = hostile
targets.categories = categories
targets.types = types

return targets

local query = require("core.query")
local recruitment = require("swarm.recruitment")
local creatures = require("combat.creatures")
local intel = require("objectives.intel")
local memory = require("intelligence.memory")
local tactics = require("combat.tactics")
local assembly = {}
local min, max, ceil = math.min, math.max, math.ceil

local function classify(o, cache, candidate)
  local unit = candidate.unit
  local name = unit.name
  local info = cache[name]
  if not info then
    local attack
    info, attack = creatures.read(unit.prototype)
    if o.roles and o.roles[name] then info.role = o.roles[name] end
    info.excluded = not attack or not info.speed or info.speed <= 0
    local filter = attack and attack.ammo_type and attack.ammo_type.target_filter
    if o.target_name and filter and #filter > 0 then
      info.excluded = true
      for _, target in ipairs(filter) do
        if target == o.target_name then info.excluded = false end
      end
    end
    cache[name] = info
  end
  if info.excluded then return "incompatible" end
  local guarded = o.kind == "escort"
  local health = unit.health / max(1, unit.max_health)
  local durability = min(10, math.sqrt(unit.health) * 0.3)
  local speed = min(10, info.speed * (guarded and 90 or 45))
  local penalty = guarded and info.size == "massive" and 8 or 0
  local rank = health * 12 + durability + speed + min(8, info.range / 2) - penalty
  candidate.role = info.role
  candidate.distance = math.sqrt(candidate.distance) - rank
end

local function size(o, spec)
  local distance = math.sqrt(query.distance_squared(o.destination, o.origin))
  local base = o.kind == "escort" and 4 or 6
  local weight = o.durability and min(32, ceil(o.durability / 80)) or 0
  if o.sectors then weight = min(32, ceil(math.sqrt(o.sectors) * 3)) end
  if intel.visible(o, o.destination, true) then
    local _, threat, truncated, count = intel.scan(o, o.destination, nil)
    o.threat, o.observed, o.partial = threat, count, truncated
    weight = weight + min(30, threat)
  end
  local desired = base + weight + min(10, math.floor(distance / 128))
  o.distance = ceil(distance)
  o.recommended = max(spec.min_units, min(desired, spec.max_units))
  return o.quantity or o.auto and o.recommended or spec.max_units
end

local function mix(choices, count)
  local ranged, front, result = {}, {}, {}
  for _, candidate in ipairs(choices) do
    local row = candidate.role == "ranged" and ranged or front
    row[#row + 1] = candidate
  end
  local ri, fi = 1, 1
  for i = 1, count do
    if ranged[ri] and (not front[fi] or i % 3 == 0) then
      result[i], ri = ranged[ri], ri + 1
    else
      result[i], fi = front[fi], fi + 1
    end
  end
  return result
end

function assembly.recruit(job, o)
  local spec = job.spec
  if o.quantity and not query.integer(o.quantity, spec.min_units, spec.max_units) then
    return "invalid_quantity"
  end
  local count = size(o, spec)
  spec.observer = o.observer
  local cache, report = {}, {}
  local choices, _, truncated = recruitment.available(spec, false, report, function(candidate)
    return classify(o, cache, candidate)
  end)
  o.recruitment = report
  job.truncated = truncated
  if o.quantity and #choices < count or #choices < spec.min_units then
    return "insufficient_units"
  end
  local selected = mix(choices, min(count, #choices))
  o.roster = {}
  for i, choice in ipairs(selected) do
    job.members[i], job.unit_ids[i] = choice.unit, choice.id
    o.roster[choice.role] = (o.roster[choice.role] or 0) + 1
  end
end

local function point(o, pos, dx, dy, radius)
  local p = {x = pos.x + dx * radius, y = pos.y + dy * radius}
  if not intel.visible(o, p) or query.distance_squared(o.origin, p) > o.max_range ^ 2 then
    return
  end
  local free = o.surface.find_non_colliding_position(o.prototype, p, 4, 1)
  if free and intel.visible(o, free) and query.distance_squared(o.origin, free) <= o.max_range ^ 2
    then return free end
end

function assembly.approach(o, pos, from, radius, attempt)
  local dx, dy = from.x - pos.x, from.y - pos.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length < 1 then dx, dy, length = -1, 0, 1 end
  dx, dy = dx / length, dy / length
  local offsets = {{dx, dy}, {dy, -dx}, {-dy, dx}, {-dx, -dy}}
  local best, score
  for i = 0, 3 do
    local offset = offsets[(attempt + i) % 4 + 1]
    local p = point(o, pos, offset[1], offset[2], radius)
    if p and (not o.failed_point or query.distance_squared(o.failed_point, p) >= 4 ^ 2) then
      local pressure = memory.pressure(o.channel, p)
      if pressure == 0 and not best then return p end
      local cost = pressure * 8 + math.sqrt(query.distance_squared(from, p)) + i
      if not best or cost < score then best, score = p, cost end
    end
  end
  return best
end

function assembly.destination(o)
  if o.kind == "escort" then
    return assembly.approach(o, o.destination, o.origin, o.follow, 0)
  end
  local pos = o.destination
  if o.area then
    local _, first = intel.sector(o)
    pos = first
  end
  local stage = o.target and o.profile ~= "basic" and o.distance >= 28
  local radius = stage and min(24, 13 + (o.threat or 0)) or o.area and 1 or 5
  local side = stage and tactics.style(o.personality).flank and 1 or 0
  local landing = assembly.approach(o, pos, o.origin, radius, side)
  if stage then o.staging = landing end
  return landing
end

return assembly

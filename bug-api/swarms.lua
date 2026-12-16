local query = require("query")
local recruitment = require("recruitment")
local limits = recruitment.limits
local policy = require("policy")
local swarms = {}

function swarms.center(job)
  local x, y = 0, 0
  for _, unit in ipairs(job.members) do
    local p = unit.position
    x, y = x + p.x, y + p.y
  end
  return {x = x / #job.members, y = y / #job.members}
end

local function outermost(job, center)
  local farthest, distance = nil, -1
  for i, unit in ipairs(job.members) do
    local d = query.distance_squared(unit.position, center)
    if d > distance or (d == distance and job.unit_ids[i] < job.unit_ids[farthest]) then
      farthest, distance = i, d
    end
  end
  return farthest, math.sqrt(distance)
end

function swarms.inspect(job)
  local center = swarms.center(job)
  local farthest, radius = outermost(job, center)
  local counts = {}
  for _, unit in ipairs(job.members) do
    counts[unit.name] = (counts[unit.name] or 0) + 1
  end
  return {
    center = center, radius = radius, counts = counts, farthest_id = job.unit_ids[farthest],
  }
end

local function cluster(job, size)
  local anchor = job.members[outermost(job, swarms.center(job))].position
  local ranked = {}
  for i, unit in ipairs(job.members) do
    ranked[i] = {id = job.unit_ids[i], distance = query.distance_squared(anchor, unit.position)}
  end
  table.sort(ranked, recruitment.nearest)
  local ids = {}
  for i = 1, size do
    ids[i] = ranked[i].id
  end
  return ids
end

-- After editing a roster, resume must never replay the old area search.
function swarms.pin(job)
  job.spec.filter = nil
  job.spec.ids = job.unit_ids
  if job.spec.policy then
    job.spec.capacity = #job.unit_ids
  end
end

local function append(job, unit, id)
  job.members[#job.members + 1] = unit
  job.unit_ids[#job.unit_ids + 1] = id
  storage.swarm.locks[id] = job.id
end

function swarms.split(job, selection)
  local swarm = storage.swarm
  if table_size(swarm.active) >= limits.max_operations then
    return nil, "operation_limit"
  end
  if not policy.can_split(job.spec) then
    return nil, "team_limit"
  end
  local ids
  if query.integer(selection, 1, #job.members - 1) then
    ids = cluster(job, selection)
  else
    ids = recruitment.exact_ids(selection)
  end
  if not ids or #ids >= #job.members then
    return nil, "invalid_split"
  end
  local chosen = {}
  for _, id in ipairs(ids) do
    if swarm.locks[id] ~= job.id then
      return nil, "invalid_split"
    end
    chosen[id] = true
  end

  local spec = {}
  for key, value in pairs(job.spec) do
    spec[key] = value
  end
  local child = {
    id = swarm.serial + 1, state = "reserved", spec = spec, created = game.tick,
    expires = job.expires, members = {}, unit_ids = {}, truncated = false,
  }
  local members, original = job.members, job.unit_ids
  job.members, job.unit_ids = {}, {}
  for i, unit in ipairs(members) do
    local id = original[i]
    append(chosen[id] and child or job, unit, id)
  end
  swarms.pin(job)
  swarms.pin(child)
  swarm.serial = child.id
  swarm.active[child.id] = child
  return child
end

function swarms.merge(job, donor, distance)
  local a, b = job.spec, donor.spec
  if job == donor or a.surface ~= b.surface or a.force ~= b.force
    or a.player ~= b.player or a.policy ~= b.policy or a.allow_wander ~= b.allow_wander
    or a.single_wander ~= b.single_wander then
    return "incompatible_swarms"
  end
  if #job.members + #donor.members > (a.policy and a.policy.max_units or limits.max_units) then
    return "invalid_size"
  end
  if distance ~= nil then
    if not query.number_in(distance, 0, query.max_radius) then
      return "invalid_radius"
    end
    if query.distance_squared(swarms.center(job), swarms.center(donor)) > distance ^ 2 then
      return "too_far"
    end
  end
  for i, unit in ipairs(donor.members) do
    append(job, unit, donor.unit_ids[i])
  end
  job.expires = math.min(job.expires, donor.expires)
  a.leave = math.max(a.leave, b.leave)
  swarms.pin(job)
  donor.merged_into = job.id
end

return swarms

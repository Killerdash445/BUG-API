local query = require("core.query")
local movement = require("navigation.movement")
local intel = require("objectives.intel")
local assembly = require("objectives.assembly")
local director = require("objectives.director")
local assault = {}
local distance = query.distance_squared

local function pursuit(job, target)
  local o = job.objective
  if o.area and not intel.inside(o.area, target.position, o.pursuit) then return false end
  return distance(job.route.group.position, target.position) <= 36 ^ 2
end

function assault.priority(job)
  local o = job.objective
  if not o.target.valid then
    if o.destroyed then return director.end_trip(job, "completed", "destroyed") end
    return "failed", "target_lost"
  end
  local kind, err = intel.valid(o, o.target)
  if not kind then return "failed", err end
  local target, center = o.target.position, job.route.group.position
  if distance(o.destination, target) > 14 ^ 2 and not pursuit(job, o.target)
    and game.tick - o.last_route >= math.max(120, o.interval) and movement.has_slot() then
    o.destination = target
    o.staging = assembly.approach(o, target, center, 9, 0)
    return director.travel(job, o.staging, "travelling", "target_moved")
  end
  local ready, state, reason = director.advance(job)
  if not ready then return state, reason end
  if not director.due(job) then return end
  local allowed = director.composition(job)
  if allowed and not allowed[o.target_name] then return "failed", "incompatible_target" end
  local _, threat = intel.scan(o, target, nil, allowed)
  o.destination = target
  return director.engage(job, o.target, threat)
end

local function view(o, box)
  local a, b = box.left_top, box.right_bottom
  return intel.visible(o, a, true) and intel.visible(o, b, true)
    and intel.visible(o, {x = a.x, y = b.y}, true) and intel.visible(o, {x = b.x, y = a.y}, true)
end

local function next_sector(job)
  local o = job.objective
  if not movement.has_slot() then return end
  if o.sector == o.sectors then
    o.passes = o.passes + 1
    if not o.contested then
      if o.clear_since and game.tick - o.clear_since >= o.clear_ticks then
        return director.end_trip(job, "completed", "area_clear")
      end
      o.clear_since = o.clear_since or game.tick
    end
    o.sector, o.contested = 1, nil
  else
    o.sector = o.sector + 1
  end
  local _, center = intel.sector(o)
  if distance(job.route.group.position, center) <= 12 ^ 2 then
    return director.stop(job, "scanning")
  end
  local point = assembly.approach(o, center, job.route.group.position, 1, 0)
  return director.travel(job, point, "travelling", "next_sector")
end

function assault.area(job)
  local o = job.objective
  local box, center = intel.sector(o)
  if not intel.visible(o, center) then return "failed", "area_hidden" end
  if o.focus then
    local kind = intel.valid(o, o.focus, o.area, o.pursuit)
    if not kind or not pursuit(job, o.focus) then
      o.next_scan = nil
      return director.stop(job, "scanning")
    end
  end
  local ready, state, reason = director.advance(job)
  if not ready then return state, reason end
  if not director.due(job) then return end
  if not view(o, box) then return "failed", "area_hidden" end
  local target, threat, partial, found = director.scan(job, center, box)
  o.observed, o.partial = found, partial
  if not target and o.focus and intel.valid(o, o.focus, o.area, o.pursuit) then
    local allowed = director.composition(job)
    if not allowed or allowed[o.focus.name] then target = o.focus end
  end
  if target then
    o.contested, o.clear_since = true, nil
    return director.engage(job, target, threat)
  end
  if found > 0 then return "failed", "incompatible_target" end
  if partial then return "failed", "scan_limit" end
  return next_sector(job)
end

return assault

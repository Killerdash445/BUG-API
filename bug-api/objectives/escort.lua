local intel = require("objectives.intel")
local assembly = require("objectives.assembly")
local director = require("objectives.director")
local distance = require("core.query").distance_squared
local tactics = require("combat.tactics")
local escort = {}

local function wait(job, reason)
  local o = job.objective
  if reason == "player_denied" or reason == "diplomacy_changed" or reason == "out_of_range" then
    return "failed", reason
  end
  o.resume_by = o.resume_by or game.tick + o.grace_ticks
  if game.tick >= o.resume_by then return "failed", reason end
  if job.orders.phase ~= "waiting" then
    o.ready = true
    return director.stop(job, "waiting", reason)
  end
end

local function trail(o, pos, group, count)
  local previous = o.sample or group
  local moved = distance(previous, pos) > 2 ^ 2
  local vehicle = o.player.physical_vehicle
  local spacing = math.max(o.follow, 2 + math.ceil(math.sqrt(count))) + (vehicle and 5 or 0)
  local behind = moved and previous or group
  o.sample, o.driving = pos, vehicle ~= nil
  local point = assembly.approach(o, pos, behind, spacing, 0)
  if not point then return end
  local d = distance(pos, group)
  local far = d > (spacing + 6) ^ 2
  local crowding = d < (spacing * 0.45) ^ 2 and distance(group, point) > 3 ^ 2
  if far or crowding or moved and distance(group, point) > spacing ^ 2 then
    return point
  end
end

local function guard(job, pos, group)
  local o = job.objective
  if o.passive or o.ignore_until and game.tick < o.ignore_until then return end
  if distance(pos, group) > (o.follow + 18) ^ 2 then return end
  local target, threat = director.scan(job, pos)
  local tether = tactics.style(o.personality).tether or 1
  if target and distance(target.position, pos) <= ((o.follow + 8) * tether) ^ 2 then
    return target, threat
  end
end

function escort.step(job)
  local o, phase = job.objective, job.orders.phase
  local pos, reason = intel.character(o)
  if not pos then return wait(job, reason) end
  if o.resume_by then o.sample, o.next_scan = nil, nil end
  o.resume_by, o.destination = nil, pos
  if o.hold then
    if phase ~= "holding" then
      o.ready = true
      return director.stop(job, "holding")
    end
    return
  end
  local center = job.route.group.position
  local tether = tactics.style(o.personality).tether or 1
  local leash = ((o.follow + 12) * tether) ^ 2
  if o.focus and (not intel.valid(o, o.focus) or distance(o.focus.position, pos) > leash
    or distance(center, pos) > leash) then
    o.next_scan = nil
    return director.stop(job, "regrouping", "pursuit_ended")
  end
  if director.due(job) then
    local target, threat = guard(job, pos, center)
    if target then
      o.ready = true
      return director.engage(job, target, threat)
    end
    local point = trail(o, pos, center, #job.members)
    if point and (o.ready or distance(job.route.target, point) > 6 ^ 2)
      and game.tick - o.last_route >= 60 then
      return director.travel(job, point, "travelling", "following")
    end
    if o.ready and phase ~= "escorting" then return director.stop(job, "escorting") end
  end
  if not o.ready then
    local ready, state, err = director.advance(job)
    if ready then return director.stop(job, "escorting") end
    return state, err
  end
end

return escort

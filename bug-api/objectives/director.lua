local movement = require("navigation.movement")
local routes = require("navigation.routes")
local memory = require("intelligence.memory")
local orders = require("swarm.orders")
local tactics = require("combat.tactics")
local assembly = require("objectives.assembly")
local intel = require("objectives.intel")
local position = require("combat.position")
local director = {}

function director.note(job, phase, reason)
  local o, plan = job.objective, job.orders
  if phase == plan.phase and o.reason == reason then return end
  plan.phase, o.reason = phase, reason
  if #o.events == 6 then table.remove(o.events, 1) end
  o.events[#o.events + 1] = {phase = phase, reason = reason, tick = game.tick}
end

function director.leg(o, point, count)
  local radius = 4 + math.ceil(math.sqrt(count))
  if o.kind == "escort" then
    local spread = math.ceil(math.sqrt(count) * 0.85)
    radius = math.min(radius, math.max(3, spread, math.ceil(o.follow / 2)))
  end
  return {
    destination = point, radius = radius,
    retries = o.retries, stall_ticks = o.stall_ticks, fallback_radius = 8,
  }
end

function director.travel(job, point, phase, reason)
  if not point then return "failed", "blocked_destination" end
  local o, plan = job.objective, job.orders
  local leg = director.leg(o, point, #job.members)
  local route, err = movement.prepare(job, leg, true)
  if not route then return "failed", err end
  route.arrival_percent, route.deadline = o.arrival, plan.deadline
  route.navigation, route.local_path = o.navigation, o.navigation ~= "native"
  local problem = movement.redirect(job, route)
  if problem == "movement_limit" then return end
  if problem then return "failed", problem end
  plan.steps[1].route = leg
  o.changes = (o.changes or 0) + 1
  o.ready, o.focus, o.health, o.last_route = false, nil, nil, game.tick
  director.note(job, phase, reason)
end

function director.stop(job, phase, reason)
  local ok, err = movement.focus(job)
  if err then return "failed", err end
  if not ok then return end
  local o = job.objective
  o.focus, o.health = nil, nil
  director.note(job, phase, reason)
end

function director.end_trip(job, state, reason)
  local o = job.objective
  if not o.return_home and state == "completed" then return state, reason end
  if state == "cancelled" then return state, reason end
  local problem = orders.recall(job, reason)
  if problem == "movement_limit" then
    o.withdraw = {state = state, reason = reason}
    return
  end
  if problem then return "failed", problem end
  job.policy.due = nil
  o.outcome, o.withdraw, o.focus = state, nil, nil
  director.note(job, "returning", reason)
end

function director.retry(job, reason, position)
  local o = job.objective
  if o.attempts_used >= o.attempts then return director.end_trip(job, "failed", reason) end
  if not movement.has_slot() then return end
  memory.record(job, "blocked")
  o.attempts_used = o.attempts_used + 1
  o.failed_point = job.route.target
  local center = job.route.center or job.route.group.position
  local radius = reason == "blocked_destination" and 14 or 9
  local point = assembly.approach(o, position, center, radius, o.attempts_used)
  if not point then return director.end_trip(job, "failed", "blocked_destination") end
  o.staging = point
  return director.travel(job, point, "replanning", reason)
end

function director.advance(job)
  local o = job.objective
  if o.ready then return true end
  local state, reason = movement.step(job)
  if state == "completed" then
    o.ready, o.failed_point = true, nil
    memory.record(job, "arrived")
    return true
  end
  if state == "failed" and (reason == "stalled" or reason == "blocked_destination") then
    return false, director.retry(job, reason, job.route.target)
  end
  return false, state, reason
end

function director.due(job)
  local o, swarm = job.objective, storage.swarm
  if o.next_scan and game.tick < o.next_scan then return false end
  if swarm.scan_tick ~= game.tick then
    swarm.scan_tick, swarm.scans = game.tick, 0
  end
  if swarm.scans >= 3 then
    o.waits = (o.waits or 0) + 1
    return false
  end
  swarm.scans = swarm.scans + 1
  o.limited = table_size(swarm.active) > 32
  local extra = o.limited and 30 or 0
  o.next_scan = game.tick + o.interval + extra
  return true
end

function director.composition(job)
  local o = job.objective
  local roster = tactics.composition(job, o.roles)
  o.roster = roster.roles
  return roster.allowed
end

local function barrier(job, target)
  local o = job.objective
  if not o.breach or o.weights.structure == 0 or target.type == "wall" then return end
  local center = job.route.group.position
  if not intel.visible(o, center, true) then return end
  local wall = position.obstacle(o.surface, center, target.position)
  if not wall or not intel.valid(o, wall, o.area) then return end
  local allowed = director.composition(job)
  if not allowed or allowed[wall.name] then return wall end
end

function director.engage(job, target, threat)
  local o = job.objective
  o.threat = threat
  if o.risk > 0 and threat > o.risk * #job.members and o.kind ~= "escort" then
    return director.end_trip(job, "failed", "risk")
  end
  local raid = tactics.style(o.personality).raid
  if raid and o.kind ~= "escort" and o.engaged and game.tick - o.engaged >= raid then
    return director.end_trip(job, "failed", "raid_ended")
  end
  local wall = barrier(job, target)
  target = wall or target
  if o.kind ~= "escort" and o.profile ~= "basic" then
    local reachable = routes.contact(job, target)
    if reachable == nil then
      director.note(job, "replanning", "checking_path")
      return
    elseif not reachable then
      return director.retry(job, "blocked_destination", target.position)
    end
  end
  local ok, err = movement.focus(job, target)
  if err then return "failed", err end
  if not ok then return end
  movement.observe(job)
  o.engaged = o.engaged or game.tick
  if target ~= o.focus or target.health < o.health then
    o.hurt, o.health, o.focus = game.tick, target.health, target
  elseif game.tick - o.hurt >= math.max(420, o.stall_ticks * 2) then
    if o.kind == "escort" then
      o.ignore_until = game.tick + o.interval * 3
      return director.stop(job, "regrouping", "pursuit_ended")
    end
    return director.retry(job, "engagement_stalled", target.position)
  end
  local plan = job.orders
  local summary = plan.combat or {choices = 0, since = game.tick}
  summary.decision = (wall or target.type == "wall") and "breach" or "engage"
  summary.personality, summary.threat, summary.roles = o.personality, threat, o.roster
  summary.tick, summary.choices = game.tick, summary.choices + 1
  plan.combat = summary
  director.note(job, "engaging")
end

function director.scan(job, center, box)
  local o = job.objective
  local allowed = director.composition(job)
  return intel.scan(o, center, box, allowed)
end

return director

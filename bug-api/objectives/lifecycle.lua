local recruitment = require("swarm.recruitment")
local policy = require("permissions.policy")
local resilience = require("swarm.resilience")
local orders = require("swarm.orders")
local routes = require("navigation.routes")
local movement = require("navigation.movement")
local profile = require("objectives.profile")
local intel = require("objectives.intel")
local assembly = require("objectives.assembly")
local director = require("objectives.director")
local assault = require("objectives.assault")
local escort = require("objectives.escort")
local events = require("behaviour.events")
local memory = require("intelligence.memory")
local objectives = {}

local function configure(job, o)
  local settings = {
    min_survivors = 1, release_stragglers = true, manual = o.manual,
    replacements = math.min(o.replacements, #job.members),
  }
  if o.replacements > 0 then
    settings.radius = job.spec.filter.radius
    settings.visible_to = o.observer and o.observer.name
  end
  return resilience.configure(job, settings)
end

local function approach(job, o)
  o.prototype = routes.representative(job.members)
  local channel
  if o.memory then
    channel = {scope = "team", visible_to = o.observer and o.observer.name}
    o.channel = memory.prepare(job, channel)
  end
  local point = assembly.destination(o)
  if not point then return "blocked_destination" end
  local step = director.leg(o, point, #job.members)
  step.action, step.arrival_percent = "move", o.arrival
  step.navigation = o.navigation
  if (o.formation or o.profile ~= "basic") and #job.members > o.squad_size then
    step.navigation = "native"
    step.squad = {formation = o.formation or "front", preferred_size = o.squad_size, spacing = 15}
  end
  local plan = {steps = {step}, timeout = o.timeout, notify = o.notify, home_radius = 14}
  plan.intelligence = channel
  local prepared, route = orders.plan(job, plan, game.tick)
  if not prepared then return route end
  if o.channel then prepared.memory = o.channel end
  prepared.id, job.orders = job.id, prepared
  o.last_route = game.tick
  return nil, route
end

function objectives.prepare(request, options)
  local spec, err = recruitment.validate(request)
  if not spec then return nil, err end
  if spec.ids then return nil, "radius_required" end
  local o, invalid = profile.parse(options)
  if not o then return nil, invalid end
  local passive = o.kind == "escort" and o.passive
  local denied = policy.command(spec, passive and "move" or "attack_area")
  if denied then return nil, denied end
  local job = {
    id = storage.swarm.serial + 1, spec = spec, objective = o, created = game.tick,
    state = "reserved", expires = game.tick + spec.ttl, members = {}, unit_ids = {},
  }
  local reason = intel.resolve(o, spec, options) or assembly.recruit(job, o) or configure(job, o)
  if reason then return nil, reason, o.recruitment, job.truncated end
  local problem, route = approach(job, o)
  if problem then return nil, problem end
  return job, nil, route
end

function objectives.summary(job)
  local o = job.objective
  if not o then return end
  local focus = o.focus
  return {
    kind = o.kind, profile = o.profile, status = job.orders.phase, reason = o.reason,
    personality = o.personality, breach = o.breach, risk = o.risk,
    target = o.target_name, destination = o.destination, area = o.area, staging = o.staging,
    threat = o.threat, observed = o.observed, partial = o.partial, distance = o.distance,
    focus = focus and focus.valid and intel.visible(o, focus.position, true) and focus.name or nil,
    sector = o.sector, sectors = o.sectors, passes = o.passes, recommended = o.recommended,
    roles = o.roster, recruitment = o.recruitment, retries = o.attempts_used, waits = o.waits,
    follow = o.kind == "escort" and o.follow or nil, passive = o.passive, holding = o.hold,
    player_index = o.player and o.player.valid and o.player.index or nil,
    driving = o.driving, resume_by = o.resume_by, events = o.events,
    approach_changes = o.changes or 0, limited = o.limited,
  }
end

function objectives.begin(job)
  local reason = orders.depart(job)
  if reason then return reason end
  local route = job.route
  local phase = (route.parts or route.depart_at) and "assembling" or "travelling"
  director.note(job, phase, job.objective.staging and "staging" or "departed")
end

function objectives.step(job)
  local o, p = job.objective, job.orders
  if not o then return orders.step(job) end
  if p.phase == "returning" then
    local state, reason = movement.step(job)
    if state == "completed" then return o.outcome or state, p.recall_reason end
    return state, reason
  end
  if o.observer and (not o.observer.valid or o.observer.get_surface_hidden(o.surface)) then
    return "failed", "observer_lost"
  end
  if o.withdraw then return director.end_trip(job, o.withdraw.state, o.withdraw.reason) end
  if resilience.withdrawing(job) then
    return director.end_trip(job, "failed", "losses")
  end
  if p.phase == "assembling" and not job.route.depart_at and not job.route.parts then
    director.note(job, "travelling")
  end
  if o.kind == "priority" then return assault.priority(job) end
  if o.kind == "area" then return assault.area(job) end
  return escort.step(job)
end

function objectives.hold(job, value)
  local o = job.objective
  if not o or o.kind ~= "escort" or job.orders.phase == "returning" then return "not_escort" end
  if type(value) ~= "boolean" then return "invalid_hold" end
  o.hold, o.next_scan = value, nil
end

function objectives.track(job, enabled)
  local id = job.objective and job.objective.target_id
  if not id then return end
  local swarm = storage.swarm
  local targets = swarm.targets or {}
  local bucket = targets[id] or {}
  bucket[job.id] = enabled and job.objective.target_type or nil
  targets[id] = next(bucket) and bucket or nil
  swarm.targets = next(targets) and targets or nil
  events.bind_deaths()
end

return objectives

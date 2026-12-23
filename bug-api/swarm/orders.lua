local query = require("core.query")
local routes = require("navigation.routes")
local movement = require("navigation.movement")
local squads = require("swarm.squads")
local tactics = require("combat.tactics")
local library = require("behaviour.library")
local memory = require("intelligence.memory")
local limits = require("swarm.recruitment").limits
local orders = {}

local fields = {
  steps = true, cycles = true, timeout = true, return_home = true, recall_after = true,
  home_radius = true,
  recall_below = true, on_failure = true,
  behaviour = true, notify = true, intelligence = true,
}
local step_fields = {
  action = true, duration = true, attack_radius = true, arrival_percent = true,
  travel_timeout = true, destination = true, radius = true, fallback_radius = true, squad = true,
  stall_ticks = true, retries = true, local_path = true, navigation = true, tactics = true,
}

function orders.length(list, maximum)
  if not query.plain(list) then
    return
  end
  local count, highest = 0, 0
  for i in pairs(list) do
    if not query.integer(i, 1, maximum) then
      return
    end
    count, highest = count + 1, math.max(highest, i)
  end
  if count > 0 and count == highest then
    return count
  end
end

function orders.valid_fields(options, allowed)
  if not query.plain(options) then
    return false
  end
  for key in pairs(options) do
    if not allowed[key] then
      return false
    end
  end
  return true
end

local function ticks(value)
  return query.integer(value, 1, limits.max_ttl)
end

local travel_fields = {minimum = true, maximum = true}

local function valid_travel_timeout(value)
  return ticks(value) or (orders.valid_fields(value, travel_fields)
    and ticks(value.minimum) and query.integer(value.maximum, value.minimum, limits.max_ttl))
end

local function parse_step(surface, entry)
  if not orders.valid_fields(entry, step_fields) then
    return nil, "invalid_step"
  end
  local action = entry.action
  if action ~= "move" and action ~= "hold" and action ~= "attack_area" then
    return nil, "invalid_action"
  end
  if action == "move" then
    if entry.duration ~= nil then
      return nil, "conflicting_options"
    end
  elseif not ticks(entry.duration) then
    return nil, "invalid_duration"
  end
  if entry.tactics ~= nil and (action ~= "attack_area" or not tactics.valid(entry.tactics)) then
    return nil, "invalid_tactics"
  end
  if action == "attack_area" then
    if not query.integer(entry.attack_radius, 1, 64) then
      return nil, "invalid_attack_radius"
    end
  elseif entry.attack_radius ~= nil then
    return nil, "conflicting_options"
  end
  if entry.arrival_percent ~= nil and not query.integer(entry.arrival_percent, 1, 100) then
    return nil, "invalid_arrival"
  end
  if entry.travel_timeout ~= nil and not valid_travel_timeout(entry.travel_timeout) then
    return nil, "invalid_timeout"
  end
  if entry.local_path ~= nil and type(entry.local_path) ~= "boolean" then
    return nil, "invalid_step"
  end
  local mode = entry.navigation
  if mode ~= nil then
    if mode ~= "native" and mode ~= "adaptive" and mode ~= "wide" and mode ~= "regional" then
      return nil, "invalid_navigation"
    end
    if entry.local_path ~= nil then
      return nil, "conflicting_options"
    end
  end
  local options = {
    destination = query.position(entry.destination), radius = entry.radius,
    fallback_radius = entry.fallback_radius, stall_ticks = entry.stall_ticks,
    retries = entry.retries,
  }
  local valid, reason = routes.validate(surface, options)
  if not valid then
    return nil, reason
  end
  return {
    action = action, route = options, duration = entry.duration, squad = entry.squad,
    attack_radius = entry.attack_radius, navigation = mode, tactics = entry.tactics,
    local_path = mode == "adaptive" or mode == "wide" or mode == "regional" or entry.local_path,
    arrival_percent = entry.arrival_percent or 100, travel_timeout = entry.travel_timeout,
  }
end

function orders.plan(job, options, start)
  if not orders.valid_fields(options, fields) then
    return nil, "invalid_orders"
  end
  local count = orders.length(options.steps, limits.max_steps)
  if not count then
    return nil, "invalid_steps"
  end
  if not query.integer(start, game.tick, job.expires - 1) then
    return nil, "invalid_start"
  end
  if options.cycles ~= nil and not query.integer(options.cycles, 1, limits.max_cycles) then
    return nil, "invalid_cycles"
  end
  if options.return_home ~= nil and type(options.return_home) ~= "boolean" then
    return nil, "invalid_return_home"
  end
  if options.home_radius ~= nil and not query.integer(options.home_radius, 2, 64) then
    return nil, "invalid_radius"
  end
  if options.timeout ~= nil and not ticks(options.timeout) then
    return nil, "invalid_timeout"
  end
  local deadline = math.min(job.expires, start + (options.timeout or limits.max_ttl))
  local after, below = options.recall_after, options.recall_below
  if after ~= nil and (not ticks(after) or start + after >= deadline) then
    return nil, "invalid_recall"
  end
  if below ~= nil and not query.integer(below, 1, #job.members) then
    return nil, "invalid_recall"
  end
  local failure = options.on_failure
  if failure ~= nil and failure ~= "fail" and failure ~= "return" then
    return nil, "invalid_on_failure"
  end
  if options.notify ~= nil and type(options.notify) ~= "boolean" then
    return nil, "invalid_notify"
  end
  local profile, err, knowledge
  if options.behaviour ~= nil then
    profile, err = library.resolve(job, options.behaviour)
    if not profile then return nil, err end
  end
  if options.intelligence ~= nil then
    knowledge = memory.prepare(job, options.intelligence)
    if not knowledge then return nil, "invalid_intelligence" end
  end
  local steps = {}
  for i = 1, count do
    local entry = options.steps[i]
    if profile then entry = library.apply(profile, entry, i) end
    local step, reason = parse_step(job.spec.surface, entry)
    if not step then
      return nil, reason, i
    end
    if step.squad ~= nil and (i ~= 1 or step.local_path or not squads.validate(step.squad)) then
      return nil, "invalid_squad", i
    end
    steps[i] = step
  end
  local route, err = movement.prepare(job, steps[1].route)
  if not route then
    return nil, err, 1
  end
  route.deadline = deadline
  route.squad = steps[1].squad
  return {
    steps = steps, index = 1, cycle = 1, cycles = options.cycles or 1, completed = 0,
    home_radius = options.home_radius,
    behaviour = options.behaviour, notify = options.notify, memory = knowledge,
    phase = "scheduled", start = start, deadline = deadline, return_home = options.return_home,
    recall_tick = after and start + after, recall_below = below, on_failure = failure or "fail",
  }, route
end

function orders.summary(plan)
  if not plan then
    return
  end
  local step = plan.steps[plan.index]
  return {
    home_radius = plan.home_radius, wait_for_combat = plan.wait_for_combat,
    behaviour = plan.behaviour, intelligence = memory.summary(plan.memory),
    phase = plan.phase, start = plan.start, started = plan.started, deadline = plan.deadline,
    step = plan.index, steps = #plan.steps, cycle = plan.cycle, cycles = plan.cycles,
    action = step.action, destination = step.route.destination,
    adaptive_travel = type(step.travel_timeout) == "table",
    local_path = step.local_path,
    navigation = step.navigation or (step.local_path and "legacy" or "native"),
    arrival_percent = step.arrival_percent,
    until_tick = plan.until_tick, completed = plan.completed, recall_tick = plan.recall_tick,
    recall_below = plan.recall_below, return_home = plan.return_home == true,
    recall_reason = plan.recall_reason, on_failure = plan.on_failure,
    failure = plan.failure, combat = plan.combat,
  }
end

local function travel_deadline(plan, route, timeout)
  if type(timeout) ~= "table" then
    return timeout and game.tick + timeout
  end
  local distance = math.sqrt(query.distance_squared(route.center, route.target))
  local speed = route.slowest_speed
  local estimate = speed and math.ceil(1.5 * distance / speed) + 600 or timeout.maximum
  if route.parts then
    estimate = estimate + (#route.parts - 1) * ((route.squad.spacing or 30) + 60)
  end
  local duration = math.min(timeout.maximum, math.max(timeout.minimum, estimate))
  return math.min(game.tick + duration, plan.deadline, plan.recall_tick or plan.deadline)
end

local function travel(job, index, cycle)
  local p = job.orders
  local step = p.steps[index]
  local adaptive = type(step.travel_timeout) == "table"
  local route, err = movement.prepare(job, step.route, adaptive)
  if not route then
    return err
  end
  route.arrival_percent, route.deadline = step.arrival_percent, p.deadline
  route.local_path = step.local_path
  route.navigation = step.navigation
  route.squad = step.squad
  if job.route then
    err = movement.redirect(job, route)
  else
    err = movement.start(job, route)
  end
  if err then
    return err
  end
  p.started = p.started or game.tick
  p.combat = nil
  p.phase, p.index, p.cycle = "travelling", index, cycle
  p.until_tick = travel_deadline(p, route, step.travel_timeout)
end

function orders.redirect_guard(job, destination)
  local p = job.orders
  if not p or not p.recall_tick or p.recall_tick <= game.tick or p.cycles ~= 1
    or #p.steps ~= 1 or p.steps[1].action ~= "attack_area"
    or (p.phase ~= "travelling" and p.phase ~= "attacking") then
    return "not_guarding"
  end
  if p.redirected and game.tick - p.redirected < 120 then
    return "redirect_cooldown"
  end
  local target = query.position(destination)
  if not target then
    return "invalid_destination"
  end
  local options = p.steps[1].route
  local old = options.destination
  options.destination = target
  local reason = travel(job, 1, 1)
  if reason then
    options.destination = old
    return reason
  end
  p.redirected = game.tick
end

function orders.depart(job)
  local p = job.orders
  if p.recall_tick and game.tick >= p.recall_tick then
    return "recall_due"
  end
  if p.recall_below and #job.members < p.recall_below then
    return "below_recall"
  end
  return travel(job, 1, 1)
end

function orders.recall(job, reason)
  local err = movement.recall(job)
  if not err and job.orders then
    local p = job.orders
    p.phase, p.recall_reason, p.until_tick = "returning", reason, nil
  end
  return err
end

local function recall(job, reason)
  local err = orders.recall(job, reason)
  if err and err ~= "movement_limit" then
    return "failed", err
  end
end

local function recover(job, reason, index, cycle)
  if not index then memory.record(job, "blocked") end
  local plan = job.orders
  local failure = {
    reason = reason, tick = game.tick, step = index or plan.index, cycle = cycle or plan.cycle,
  }
  if not index then
    local r = job.route
    failure.leg_started, failure.sampled_tick = r.leg_started, r.sampled_tick
    failure.last_motion_tick = r.last_motion_tick
    failure.arrived, failure.count, failure.retries = r.arrived, #job.members, r.used
  end
  if plan.on_failure == "return" then
    local state, problem = recall(job, reason)
    if state or plan.phase == "returning" then
      plan.failure = failure
    end
    return state, problem
  end
  plan.failure = failure
  return "failed", reason
end

local function advance(job)
  local p = job.orders
  local index, cycle = p.index + 1, p.cycle
  if index > #p.steps then
    index, cycle = 1, cycle + 1
  end
  if cycle > p.cycles then
    if p.return_home then
      return recall(job, "finished")
    end
    return "completed"
  end
  if not movement.has_slot() then
    return
  end
  local err = travel(job, index, cycle)
  if err and err ~= "movement_limit" then
    return recover(job, err, index, cycle)
  end
end

local recoverable = {
  stalled = true, blocked_destination = true, ungenerated_destination = true,
}

function orders.step(job)
  local p = job.orders
  if not p or p.phase == "returning" then
    return movement.step(job)
  end
  if p.combat and p.combat.decision == "withdraw" then
    return recall(job, "risk")
  elseif p.recall_tick and game.tick >= p.recall_tick then
    return recall(job, "timer")
  elseif p.recall_below and #job.members < p.recall_below then
    return recall(job, "losses")
  elseif p.phase == "advancing" then
    return advance(job)
  end

  local step = p.steps[p.index]
  if p.phase == "travelling" then
    if p.until_tick and game.tick >= p.until_tick then
      return recover(job, "travel_timeout")
    end
    local state, reason = movement.step(job)
    if state == "failed" and recoverable[reason] then
      return recover(job, reason)
    elseif state ~= "completed" then
      return state, reason
    end
    memory.record(job, "arrived")
    if step.action ~= "move" then
      if movement.activity(job, step) then
        p.phase = step.action == "hold" and "holding" or "attacking"
        p.until_tick, p.last_command = game.tick + step.duration, game.tick
      end
      return
    end
  elseif game.tick < p.until_tick then
    if step.tactics then
      if tactics.due(job, step) then movement.activity(job, step) end
    elseif p.phase == "attacking" and game.tick - p.last_command >= limits.attack_interval
      and job.route.group.state == defines.group_state.finished
      and movement.activity(job, step) then
      p.last_command = game.tick
    end
    return
  end
  p.completed, p.phase, p.until_tick = p.completed + 1, "advancing", nil
  return advance(job)
end

return orders

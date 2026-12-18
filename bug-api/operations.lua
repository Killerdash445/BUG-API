local registry = require("registry")
local query = require("query")
local recruitment = require("recruitment")
local movement = require("movement")
local local_path = require("navigation.local-path")
local regional = require("navigation.regional")
local routes = require("routes")
local swarms = require("swarms")
local resilience = require("resilience")
local orders = require("orders")
local policy = require("policy")
local expansion = require("expansion")
local limits = recruitment.limits
local api = {}
local operations = {api = api, limits = limits}
local failure = query.failure

local function snapshot(job)
  local spec = job.spec
  return {
    id = job.id, owner = spec.owner, state = job.state, priority = spec.priority,
    player_index = spec.player and spec.player.valid and spec.player.index or nil,
    force = spec.force_name, created = job.created,
    surface = spec.surface.valid and spec.surface.name or spec.surface_name,
    expires = job.expires, unit_ids = job.unit_ids, count = #job.unit_ids,
    orders = orders.summary(job.orders),
    settlement = job.expedition and job.expedition.site,
    merged_into = job.merged_into, resilience = resilience.summary(job.policy),
    truncated = job.truncated, movement = movement.summary(job.route),
  }
end

local function response(job)
  return {ok = true, operation = snapshot(job)}
end

local function unlock(job)
  local locks = storage.swarm.locks
  for _, id in ipairs(job.unit_ids) do
    if locks[id] == job.id then
      locks[id] = nil
    end
  end
  job.members = {}
  job.unit_ids = {}
end

local function finish(job, state, reason)
  local swarm = storage.swarm
  local_path.cancel(job.route)
  regional.cancel(job.route)
  local record = snapshot(job)
  job.launching = true
  if job.expedition then
    state, reason = expansion.finish(job, state, reason)
  end
  record.state, record.reason, record.finished = state, reason, game.tick
  movement.release(job)
  unlock(job)
  swarm.active[job.id] = nil
  if #swarm.history == limits.history then
    table.remove(swarm.history, 1)
  end
  swarm.history[#swarm.history + 1] = record
  if not next(swarm.active) then
    swarm.corridors = nil
    operations.bind()
  end
  return {ok = true, operation = record}
end

local function expired(job)
  local plan = job.orders or job.route
  return game.tick >= job.expires or (plan and game.tick >= plan.deadline)
end

local function check(job)
  if expired(job) then
    return finish(job, "expired", "timeout")
  end
  local reason = recruitment.scope_error(job.spec)
  if not reason and job.policy then
    reason = resilience.reconcile(job)
  end
  if not reason then
    if job.route then
      reason = movement.error(job)
    else
      reason = recruitment.member_error(job)
    end
  end
  if reason == "unit_busy" or reason == "member_detached" then
    reason = resilience.release_stragglers(job, reason)
  end
  if reason then
    return finish(job, "failed", reason)
  end
end

local function claim(job, selected, truncated)
  for i, member in ipairs(selected) do
    registry.remember(member.unit)
    storage.swarm.locks[member.id] = job.id
    job.members[i] = member.unit
    job.unit_ids[i] = member.id
  end
  job.state = "reserved"
  job.truncated = truncated
end

local function earlier(a, b)
  if a.last_attempt ~= b.last_attempt then
    return a.last_attempt < b.last_attempt
  end
  if a.spec.priority ~= b.spec.priority then
    return a.spec.priority > b.spec.priority
  end
  return a.id < b.id
end

local function attempt(job)
  local selected, _, truncated, err = recruitment.available(job.spec, true)
  job.last_attempt = game.tick
  job.truncated = truncated
  if err then
    finish(job, "failed", err)
  elseif #selected > 0 then
    claim(job, selected, truncated)
  end
end

local function reinforce(first)
  if storage.swarm.active[first.id] and first.policy and first.policy.due
    and first.policy.due <= game.tick and not check(first) then
    first.launching = true
    local reason = resilience.refill(first)
    first.launching = nil
    if reason then
      finish(first, "failed", reason)
    end
  end
end

local function launch(due)
  local budget = limits.max_scheduled_members_per_tick
  table.sort(due, function(a, b)
    if a.start ~= b.start then
      return a.start < b.start
    end
    return a.id < b.id
  end)
  for i = 1, math.min(#due, limits.max_starts_per_tick) do
    if not movement.has_slot() then
      break
    end
    local entry = due[i]
    local job = storage.swarm.active[entry.id]
    if job and job.orders == entry then
      if #job.members > budget then
        break
      end
      budget = budget - #job.members
      if not check(job) then
        local err = orders.depart(job)
        if err == "movement_limit" then
          break
        elseif err then
          finish(job, "failed", err)
        end
      end
    end
  end
end

local function tick(event)
  regional.tick(storage.swarm)
  if storage.swarm.local_job then
    local_path.tick(storage.swarm)
  end
  local phase = event.tick % limits.interval
  local waiting, first, due, starts
  for _, job in pairs(storage.swarm.active) do
    if expired(job) then
      finish(job, "expired", "timeout")
    elseif job.state == "scheduled" and job.orders.start <= event.tick then
      starts = starts or {}
      starts[#starts + 1] = job.orders
    elseif job.state == "queued" and phase == 0 then
      waiting = waiting or {}
      waiting[#waiting + 1] = job
    elseif job.id % limits.interval == phase then
      if not check(job) and job.route then
        local state, reason = orders.step(job)
        if state then
          finish(job, state, reason)
        end
      end
    end
    local time = job.policy and job.policy.due
    if time and time <= event.tick and storage.swarm.active[job.id]
      and (not first or time < due or (time == due and job.id < first.id)) then
      first, due = job, time
    end
  end
  if starts then
    launch(starts)
  end
  if waiting then
    table.sort(waiting, earlier)
    for i = 1, math.min(#waiting, limits.queue_budget) do
      local job = waiting[i]
      if storage.swarm.active[job.id] and job.state == "queued" and not check(job) then
        attempt(job)
      end
    end
  end
  if first then
    reinforce(first)
  end
end

function operations.bind()
  local active = storage.swarm and storage.swarm.active and next(storage.swarm.active)
  script.on_event(defines.events.on_tick, active and tick or nil)
  script.on_event(defines.events.on_script_path_request_finished, active and routes.path_finished)
end

function operations.configure()
  storage.swarm.regional_job, storage.swarm.corridors = nil, nil
  storage.swarm.local_job = nil
  for _, job in pairs(storage.swarm.active) do
    local_path.cancel(job.route)
    regional.cancel(job.route)
    job.commandable_ids = nil
    local reason = recruitment.configuration_error(job.spec)
    if reason then
      finish(job, "failed", reason)
    else
      check(job)
    end
  end
  operations.bind()
end

function api.preview_swarm(request)
  local spec, err = recruitment.validate(request)
  if not spec then
    return failure(err)
  end
  local selected, eligible, truncated, reason = recruitment.available(spec)
  if reason then
    return failure(reason)
  end
  local ids = {}
  for i, member in ipairs(selected) do
    ids[i] = member.id
  end
  return {ok = true, unit_ids = ids, eligible = eligible, truncated = truncated}
end

local function create(request, queued)
  local spec, err = recruitment.validate(request)
  if not spec then
    return failure(err)
  end
  local swarm = storage.swarm
  if table_size(swarm.active) >= limits.max_operations then
    return failure("operation_limit")
  end
  local job = {
    id = swarm.serial + 1, spec = spec, state = "queued", created = game.tick,
    expires = game.tick + spec.ttl, last_attempt = game.tick, members = {}, unit_ids = {},
  }
  if not queued then
    local selected, _, truncated, reason = recruitment.available(spec, true)
    if #selected == 0 then
      return failure(reason or "insufficient_units")
    end
    claim(job, selected, truncated)
  end
  local first = not next(swarm.active)
  swarm.serial = job.id
  swarm.active[job.id] = job
  if first then
    operations.bind()
  end
  return response(job)
end

function api.reserve_swarm(request)
  return create(request, false)
end

function api.queue_swarm(request)
  return create(request, true)
end

local function lookup(owner, id)
  if not recruitment.owner(owner) then
    return nil, failure("invalid_owner")
  end
  if not query.integer(id, 1, storage.swarm.serial) then
    return nil, failure("operation_not_found")
  end
  local job = storage.swarm.active[id]
  if not job then
    for _, record in ipairs(storage.swarm.history) do
      if record.id == id and record.owner == owner then
        return nil, {ok = true, operation = record}
      end
    end
    return nil, failure("operation_not_found")
  end
  if job.spec.owner ~= owner then
    return nil, failure("operation_not_found")
  end
  if job.launching then
    return nil, failure("operation_busy")
  end
  local ended = check(job)
  if ended then
    return nil, ended
  end
  return job
end

function api.get_operation(owner, id)
  local job, result = lookup(owner, id)
  return job and response(job) or result
end

function api.list_operations(owner)
  if not recruitment.owner(owner) then
    return failure("invalid_owner")
  end
  local result = {}
  for _, job in pairs(storage.swarm.active) do
    if job.spec.owner == owner and not job.launching and not check(job) then
      result[#result + 1] = snapshot(job)
    end
  end
  table.sort(result, function(a, b)
    return a.id < b.id
  end)
  return {ok = true, operations = result}
end

function api.get_status()
  local swarm = storage.swarm
  local states = {reserved = 0, queued = 0, suspended = 0, scheduled = 0, moving = 0}
  local locked = 0
  for _, job in pairs(swarm.active) do
    states[job.state] = states[job.state] + 1
    locked = locked + #job.unit_ids
  end
  return {
    ok = true, tick = game.tick, states = states, reserved_units = locked,
    tracked_units = #storage.ids, history_size = #swarm.history,
    cached_corridors = swarm.corridors and #swarm.corridors or 0,
  }
end

local function active(owner, id)
  local job, result = lookup(owner, id)
  if not job and result.ok then
    return nil, failure("operation_ended")
  end
  return job, result
end

local function roster(owner, id, edit)
  local job, err = active(owner, id)
  if not job then
    return nil, err
  end
  if job.state ~= "reserved" and (edit or not (job.route or job.orders)) then
    return nil, failure("not_reserved")
  end
  if edit and job.policy then
    return nil, failure("policy_active")
  end
  return job
end

function api.get_swarm(owner, id)
  local job, err = roster(owner, id)
  if not job then
    return err
  end
  return {ok = true, operation = snapshot(job), swarm = swarms.inspect(job)}
end

function api.configure_swarm(owner, id, options)
  local job, err = roster(owner, id)
  if not job then
    return err
  end
  if job.expedition then
    return failure("expansion_busy")
  end
  local reason = resilience.configure(job, options)
  return reason and failure(reason) or response(job)
end

function api.request_reinforcements(owner, id)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  local reason = resilience.request(job)
  return reason and failure(reason) or response(job)
end

function api.split_swarm(owner, id, selection)
  local job, err = roster(owner, id, true)
  if not job then
    return err
  end
  local child, reason = swarms.split(job, selection)
  if not child then
    return failure(reason)
  end
  return {ok = true, operation = snapshot(job), child = snapshot(child)}
end

function api.merge_swarms(owner, id, donor_id, max_distance)
  local job, err = roster(owner, id, true)
  if not job then
    return err
  end
  local donor, problem = roster(owner, donor_id, true)
  if not donor then
    return problem
  end
  local reason = swarms.merge(job, donor, max_distance)
  if reason then
    return failure(reason)
  end
  finish(donor, "merged")
  return response(job)
end

function api.cancel_operation(owner, id)
  local job, err = active(owner, id)
  return job and finish(job, "cancelled") or err
end

function api.complete_operation(owner, id)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  if job.state ~= "reserved" then
    return failure("not_reserved")
  end
  return finish(job, "completed")
end

function api.suspend_operation(owner, id)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  if job.route or job.orders then
    return failure("movement_active")
  end
  if job.policy then
    return failure("policy_active")
  end
  unlock(job)
  job.state = "suspended"
  return response(job)
end

function api.resume_operation(owner, id)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  if job.state ~= "suspended" then
    return failure("not_suspended")
  end
  job.state, job.last_attempt = "queued", game.tick
  return response(job)
end

local function prepare(owner, id, options, start, pending)
  local job, problem = active(owner, id)
  if not job then
    return nil, problem
  elseif job.state ~= "reserved" then
    return nil, failure("not_reserved")
  end
  if start == nil then
    start = game.tick + 1
  end
  local plan, route, index = orders.plan(job, options, start)
  if not plan then
    return nil, {ok = false, error = route, step = index}
  end
  local action = "move"
  for _, step in ipairs(plan.steps) do
    if step.action == "attack_area" then
      action = step.action
      break
    end
  end
  local denied = policy.command(job.spec, action, pending)
  if denied then
    return nil, failure(denied)
  end
  plan.id = id
  return plan, nil, route
end

function api.preview_orders(owner, id, options, start)
  local plan, err, route = prepare(owner, id, options, start)
  if not plan then
    return err
  end
  return {ok = true, orders = orders.summary(plan), movement = movement.summary(route)}
end

local function schedule(plan)
  local job = storage.swarm.active[plan.id]
  policy.charge(job.spec, plan.start)
  job.orders, job.state = plan, "scheduled"
  return snapshot(job)
end

function api.issue_orders(owner, id, options, start)
  local plan, err = prepare(owner, id, options, start)
  if not plan then
    return err
  end
  return {ok = true, operation = schedule(plan)}
end

local entry_fields = {id = true, orders = true}

function api.schedule_orders(owner, entries, start, spacing)
  local size = orders.length(entries, limits.max_batch)
  if not size then
    return failure("invalid_batch")
  end
  if start == nil then
    start = game.tick + 1
  end
  if spacing == nil then
    spacing = 0
  end
  if not query.integer(start, game.tick, game.tick + limits.max_ttl)
    or not query.integer(spacing, 0, limits.max_ttl) then
    return failure("invalid_start")
  end
  local plans, seen, pending = {}, {}, {}
  for i, entry in ipairs(entries) do
    if not orders.valid_fields(entry, entry_fields) or seen[entry.id] then
      return {ok = false, error = "invalid_batch", entry = i}
    end
    local tick = start + (i - 1) * spacing
    local plan, err = prepare(owner, entry.id, entry.orders, tick, pending)
    if not plan then
      err.entry = i
      return err
    end
    seen[entry.id], plans[i] = true, plan
  end
  local result = {}
  for i, plan in ipairs(plans) do
    result[i] = schedule(plan)
  end
  return {ok = true, operations = result}
end

function api.withdraw_orders(owner, id)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  if job.state ~= "scheduled" then
    return failure("not_scheduled")
  end
  job.orders, job.state = nil, "reserved"
  return response(job)
end

local function plan(owner, id, options, preview)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  if job.state ~= "reserved" then
    return failure("not_reserved")
  end
  local denied = policy.command(job.spec, "move")
  if denied then
    return failure(denied)
  end
  local route, reason = movement.prepare(job, options)
  if not route then
    return failure(reason)
  end
  if preview then
    return {ok = true, movement = movement.summary(route)}
  end
  if not movement.has_slot() then
    return failure("movement_limit")
  end
  policy.charge(job.spec)
  local problem = movement.start(job, route)
  if problem then
    if problem ~= "movement_limit" then
      finish(job, "failed", problem)
    end
    return failure(problem)
  end
  return response(job)
end

function api.preview_move(owner, id, options)
  return plan(owner, id, options, true)
end

function api.move_swarm(owner, id, options)
  return plan(owner, id, options, false)
end

function api.redirect_guard(owner, id, destination)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  local problem = orders.redirect_guard(job, destination)
  return problem and failure(problem) or response(job)
end

function api.return_swarm(owner, id)
  local job, err = active(owner, id)
  if not job then
    return err
  end
  if not job.route then
    return failure("not_moving")
  end
  local problem = orders.recall(job, "manual")
  return problem and failure(problem) or response(job)
end

return operations

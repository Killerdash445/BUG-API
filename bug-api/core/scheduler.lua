local recruitment = require("swarm.recruitment")
local movement = require("navigation.movement")
local local_path = require("navigation.local-path")
local regional = require("navigation.regional")
local resilience = require("swarm.resilience")
local orders = require("swarm.orders")
local events = require("behaviour.events")
local memory = require("intelligence.memory")
local limits = recruitment.limits
local scheduler = {}
local objectives = require("objectives.lifecycle")

function scheduler.allocate(count)
  local swarm = storage.swarm
  if swarm.departure_tick ~= game.tick then
    swarm.departure_tick, swarm.departures = game.tick, 0
  end
  if swarm.departures + count > limits.max_scheduled_members_per_tick then return false end
  swarm.departures = swarm.departures + count
  return true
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

local function attempt(job, claim, finish)
  local selected, _, truncated, err = recruitment.available(job.spec, true)
  job.last_attempt = game.tick
  job.truncated = truncated
  if err then
    finish(job, "failed", err)
  elseif #selected > 0 then
    claim(job, selected, truncated)
  end
end

local function reinforce(first, check, finish)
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

local function launch(due, check, finish)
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
      if not scheduler.allocate(#job.members) then break end
      if not check(job) and not entry.wait_for_combat then
        local err = orders.depart(job)
        if err == "movement_limit" then
          break
        elseif err then
          finish(job, "failed", err)
        else
          events.send(job)
        end
      end
    end
  end
end

function scheduler.run(event, expired, check, claim, finish)
  regional.tick(storage.swarm)
  if storage.swarm.local_job then
    local_path.tick(storage.swarm)
  end
  local phase = event.tick % limits.interval
  local waiting, first, due, starts
  for _, job in pairs(storage.swarm.active) do
    if expired(job) then
      finish(job, "expired", "timeout")
    elseif job.state == "scheduled" and job.orders.start <= event.tick
      and (job.orders.wait_for_combat or 0) <= event.tick then
      starts = starts or {}
      starts[#starts + 1] = job.orders
    elseif job.state == "queued" and phase == 0 then
      waiting = waiting or {}
      waiting[#waiting + 1] = job
    elseif job.id % limits.interval == phase
      and not (job.state == "scheduled" and job.orders.wait_for_combat) then
      if not check(job) and job.route then
        if job.orders and job.orders.memory then memory.record(job) end
        local state, reason = objectives.step(job)
        if state then
          finish(job, state, reason)
        elseif job.orders and job.orders.notify then
          events.send(job)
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
    launch(starts, check, finish)
  end
  if waiting then
    table.sort(waiting, earlier)
    for i = 1, math.min(#waiting, limits.queue_budget) do
      local job = waiting[i]
      if storage.swarm.active[job.id] and job.state == "queued" and not check(job) then
        attempt(job, claim, finish)
      end
    end
  end
  if first then
    reinforce(first, check, finish)
  end
end

return scheduler

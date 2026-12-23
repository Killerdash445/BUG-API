local query = require("core.query")
local recruitment = require("swarm.recruitment")
local movement = require("navigation.movement")
local squads = require("swarm.squads")
local registry = require("core.registry")
local swarms = require("swarm.swarms")
local limits = recruitment.limits
local resilience = {}
local fields = {
  min_survivors = true, replacements = true, radius = true, leave = true,
  manual = true, visible_to = true, release_stragglers = true,
}

function resilience.configure(job, options)
  if options == false then
    if job.policy and (job.policy.losses > 0 or (job.policy.detached or 0) > 0) then
      swarms.pin(job)
    end
    job.policy = nil
    return
  end
  if job.policy then
    return "policy_active"
  end
  if not query.plain(options) then
    return "invalid_query"
  end
  for key in pairs(options) do
    if not fields[key] then
      return "unknown_option"
    end
  end
  if options.release_stragglers ~= nil and type(options.release_stragglers) ~= "boolean" then
    return "invalid_release_stragglers"
  end
  if not query.integer(options.min_survivors, 1, #job.members) then
    return "invalid_min_survivors"
  end
  local budget = options.replacements
  if budget == nil then
    budget = 0
  end
  if not query.integer(budget, 0, limits.max_replacements) then
    return "invalid_replacements"
  end
  local leave = options.leave
  if leave == nil then
    leave = job.spec.leave
  end
  if budget == 0 and (options.radius ~= nil or options.leave ~= nil) then
    return "conflicting_options"
  elseif budget > 0 and not query.number_in(options.radius, 0.01, query.max_radius) then
    return "invalid_radius"
  end
  if not query.integer(leave, job.spec.leave, query.max_results - 1) then
    return "invalid_leave"
  end

  if options.manual ~= nil and type(options.manual) ~= "boolean" then
    return "invalid_manual"
  end
  if budget == 0 and (options.manual or options.visible_to) then
    return "conflicting_options"
  end
  local observer
  if options.visible_to ~= nil then
    observer = type(options.visible_to) == "string" and game.forces[options.visible_to]
    if not observer then
      return "invalid_force"
    end
  end
  local names = {}
  for i, unit in ipairs(job.members) do
    names[i] = unit.name
  end
  job.policy = {
    manual = options.manual, observer = observer,
    release_stragglers = options.release_stragglers, detached = 0,
    minimum = options.min_survivors, budget = budget, radius = options.radius, leave = leave,
    names = names, missing = {}, queue = {}, losses = 0, added = 0, searches = 0, target = #names,
  }
end

function resilience.summary(p)
  if p then
    return {
      detached = p.detached or 0, release_stragglers = p.release_stragglers == true,
      min_survivors = p.minimum, target = p.target, losses = p.losses, added = p.added,
      remaining = p.budget - p.added, radius = p.radius, leave = p.leave,
      searches = p.searches, next_search = p.due, truncated = p.truncated,
    }
  end
end

local function minimum(job)
  local p = job.policy
  if p.release_stragglers and job.orders and not job.spec.ids
    and (not job.route or job.route.depart_at) then
    return math.max(job.spec.min_units, p.minimum)
  end
  return p.minimum
end

function resilience.reconcile(job)
  local p = job.policy
  local members, ids = job.members, job.unit_ids
  local n = 0
  for i, unit in ipairs(members) do
    if unit.valid then
      n = n + 1
      if n ~= i then
        members[n], ids[n], p.names[n] = unit, ids[i], p.names[i]
      end
    else
      storage.swarm.locks[ids[i]] = nil
      p.losses = p.losses + 1
      if p.added < p.budget then
        local name = p.names[i]
        if not p.missing[name] then
          p.queue[#p.queue + 1] = name
          p.missing[name] = 0
        end
        p.missing[name] = p.missing[name] + 1
        if not p.manual then
          p.due = p.due or math.max(game.tick, p.cooldown or 0)
        end
      end
    end
  end
  if n == #members then
    return
  end
  for i = #members, n + 1, -1 do
    members[i], ids[i], p.names[i] = nil, nil, nil
  end
  movement.roster_changed(job)
  if n < minimum(job) then
    return "below_minimum"
  end
end

function resilience.release_stragglers(job, reason)
  local p = job.policy
  if not p or not p.release_stragglers or not job.orders or job.spec.ids or job.expedition then
    return reason
  end
  local route = job.route
  if reason ~= (route and "member_detached" or "unit_busy") then
    return reason
  end
  local members, ids = job.members, job.unit_ids
  local locks, keep = storage.swarm.locks, {}
  for i, unit in ipairs(members) do
    if not unit.valid or locks[ids[i]] ~= job.id then
      return reason
    end
    if unit.force ~= job.spec.force or unit.surface ~= job.spec.surface then
      return "scope_changed"
    end
    if route then
      local c = unit.commandable
      keep[i] = c and squads.contains(route, c.parent_group)
    else
      keep[i] = not recruitment.member_issue(unit, job.spec)
    end
  end
  local n = 0
  for i = 1, #members do
    if keep[i] then
      n = n + 1
      members[n], ids[n], p.names[n] = members[i], ids[i], p.names[i]
    else
      locks[ids[i]] = nil
      p.detached = p.detached + 1
    end
  end
  for i = #members, n + 1, -1 do
    members[i], ids[i], p.names[i] = nil, nil, nil
  end
  if n < minimum(job) then
    return reason
  end
  if route then
    movement.roster_changed(job)
    return movement.error(job)
  end
end

function resilience.withdrawing(job)
  local o = job.objective
  if not o then return false end
  return o.withdraw ~= nil or #job.members * 100 < job.policy.target * o.retreat
end

local function refill_blocked(job)
  local o = job.objective
  return o and (resilience.withdrawing(job) or o.resume_by ~= nil
    or o.target and not o.target.valid)
end

function resilience.request(job)
  local p = job.policy
  if not p or not p.manual or not job.route or job.route.index == job.route.home_index
    or p.budget <= p.added or #p.queue == 0 or refill_blocked(job) then
    return "no_replacements"
  end
  if p.due or game.tick < (p.cooldown or 0) then
    return "refill_busy"
  end
  p.due = game.tick
end

local function visible(observer, unit)
  if not observer then
    return true
  end
  local pos = unit.position
  return observer.valid and not observer.get_surface_hidden(unit.surface)
    and observer.is_chunk_visible(unit.surface, {math.floor(pos.x / 32), math.floor(pos.y / 32)})
end

function resilience.refill(job)
  if refill_blocked(job) or (job.policy.observer or job.objective) and job.route
    and job.route.index == job.route.home_index then
    job.policy.due = nil
    return
  end
  local p = job.policy
  local name = table.remove(p.queue, 1)
  local prototype = prototypes.entity[name]
  if not prototype or prototype.type ~= "unit" then
    return "prototype_removed"
  end
  local need = p.missing[name]
  local spec = job.spec
  local selected, _, truncated = recruitment.available{
    surface = spec.surface, policy = spec.policy, allow_wander = spec.allow_wander,
    min_units = 1, leave = p.leave, single_wander = spec.single_wander,
    max_units = math.min(need, p.budget - p.added, limits.replacement_batch),
    filter = {
      type = "unit", force = spec.force, name = {name}, limit = query.max_results + 1,
      position = swarms.center(job), radius = p.radius,
    },
  }
  p.searches, p.truncated = p.searches + 1, truncated
  local interval = job.objective and job.objective.refill_interval or limits.replacement_interval
  p.cooldown = game.tick + interval
  local added = 0
  for _, member in ipairs(selected) do
    local unit = member.unit
    if not storage.swarm.locks[member.id] and visible(p.observer, unit)
      and not recruitment.member_issue(unit, spec) then
      if job.route then
        local issue = recruitment.scope_error(spec) or movement.error(job)
        if issue then
          return issue
        end
      end
      registry.remember(unit)
      storage.swarm.locks[member.id] = job.id
      local i = #job.members + 1
      job.members[i], job.unit_ids[i], p.names[i] = unit, member.id, name
      p.added, added = p.added + 1, added + 1
      if job.route then
        movement.add_member(job, unit)
      end
    end
  end
  if added < need then
    p.missing[name] = need - added
    p.queue[#p.queue + 1] = name
  else
    p.missing[name] = nil
  end
  if added > 0 and job.route then
    local issue = recruitment.scope_error(spec) or movement.error(job)
    if issue then
      return issue
    end
    movement.roster_changed(job)
  end
  p.due = nil
  if not p.manual and #p.queue > 0 and p.added < p.budget then
    p.due = p.cooldown
  end
end

return resilience

local query = require("query")
local recruitment = require("recruitment")
local movement = require("movement")
local registry = require("registry")
local swarms = require("swarms")
local limits = recruitment.limits
local resilience = {}
local fields = {min_survivors = true, replacements = true, radius = true, leave = true}

function resilience.configure(job, options)
  if options == false then
    if job.policy and job.policy.losses > 0 then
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

  local names = {}
  for i, unit in ipairs(job.members) do
    names[i] = unit.name
  end
  job.policy = {
    minimum = options.min_survivors, budget = budget, radius = options.radius, leave = leave,
    names = names, missing = {}, queue = {}, losses = 0, added = 0, searches = 0, target = #names,
  }
end

function resilience.summary(p)
  if p then
    return {
      min_survivors = p.minimum, target = p.target, losses = p.losses, added = p.added,
      remaining = p.budget - p.added, radius = p.radius, leave = p.leave,
      searches = p.searches, next_search = p.due, truncated = p.truncated,
    }
  end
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
        p.due = p.due or math.max(game.tick, p.cooldown or 0)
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
  if n < p.minimum then
    return "below_minimum"
  end
end

function resilience.refill(job)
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
  p.cooldown = game.tick + limits.replacement_interval
  local added = 0
  for _, member in ipairs(selected) do
    local unit = member.unit
    if not storage.swarm.locks[member.id] and not recruitment.member_issue(unit, spec) then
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
        job.route.group.add_member(unit)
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
  if #p.queue > 0 and p.added < p.budget then
    p.due = p.cooldown
  end
end

return resilience

local query = require("core.query")
local policy = require("permissions.policy")
local api = {}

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
    memory_regions = storage.influence and storage.influence.count or 0,
    missed_notifications = storage.missed_notifications or 0,
    pending_notifications = storage.notifications
      and storage.notifications.last - storage.notifications.first + 1 or 0,
  }
end

function api.get_diagnostics(owner)
  if not policy.owner(owner) then return query.failure("invalid_owner") end
  local catalog = storage.catalogs[owner]
  local report = {
    ok = true, tick = game.tick, active = 0, members = 0, waiting = 0, detached = 0,
    searches = 0, cache_hits = 0, repairs = 0, rejoined = 0, avoided = 0,
    behaviours = catalog and table_size(catalog.behaviours) or 0,
    species = catalog and table_size(catalog.species) or 0,
  }
  for _, job in pairs(storage.swarm.active) do
    if job.spec.owner == owner then
      report.active = report.active + 1
      report.members = report.members + #job.members
      if job.state == "queued" or job.state == "scheduled" then
        report.waiting = report.waiting + 1
      end
      report.detached = report.detached + (job.policy and job.policy.detached or 0)
      local r = job.route
      if r then
        if r.planner or r.search then report.searches = report.searches + 1 end
        if r.cache_hit then report.cache_hits = report.cache_hits + 1 end
        if r.rejoined then report.rejoined = report.rejoined + 1 end
        report.repairs = report.repairs + (r.repairs or 0)
        report.avoided = report.avoided + (r.avoided or 0)
      end
    end
  end
  return report
end

return {api = api}

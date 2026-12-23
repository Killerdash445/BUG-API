local events = {}

local function deliver()
  local queue = storage.notifications
  local stop = math.min(queue.last, queue.first + 15)
  while queue.first <= stop do
    local item = queue[queue.first]
    queue[queue.first], queue.first = nil, queue.first + 1
    if script.active_mods[item.owner] then
      script.raise_event("bug-api-operation-changed", item)
    end
  end
  if queue.first > queue.last then
    storage.notifications = nil
    events.bind()
  end
end

function events.bind()
  script.on_nth_tick(3, storage.notifications and deliver or nil)
end

function events.send(job, state, reason)
  local p = job.orders
  if not p or not p.notify then return end
  local phase = state or p.phase
  if not state and p.reported == phase and p.last_index == p.index then return end
  p.reported, p.last_index = phase, p.index
  local queue = storage.notifications
  if not queue then
    queue = {first = 1, last = 0}
    storage.notifications = queue
    events.bind()
  end
  if queue.last - queue.first >= 255 then
    storage.missed_notifications = (storage.missed_notifications or 0) + 1
    return
  end
  queue.last = queue.last + 1
  queue[queue.last] = {
    owner = job.spec.owner, id = job.id, phase = phase, step = p.index,
    cycle = p.cycle, changed = game.tick, reason = reason,
  }
end

local function died(event)
  local entity = event.entity
  if not entity.valid then return end
  local swarm = storage.swarm
  local bucket = swarm.targets and swarm.targets[entity.unit_number]
  if bucket then
    for index in pairs(bucket) do
      local job = swarm.active[index]
      if job and job.objective.target == entity then job.objective.destroyed = true end
    end
  end
  if entity.type ~= "unit-spawner" then return end
  for _, profile in ipairs(storage.management.profiles) do
    local e = profile.evolution
    if e and e.per_nest_lost ~= 0 and profile.force == entity.force
      and profile.surface == entity.surface then
      e.losses = e.losses + 1
      return
    end
  end
end

function events.bind_deaths()
  local types, filters = {}, {}
  for _, profile in ipairs(storage.management and storage.management.profiles or {}) do
    if profile.evolution and profile.evolution.per_nest_lost ~= 0 then
      types["unit-spawner"] = true
      break
    end
  end
  local swarm = storage.swarm
  for _, bucket in pairs(swarm and swarm.targets or {}) do
    for _, kind in pairs(bucket) do types[kind] = true end
  end
  for name in pairs(types) do filters[#filters + 1] = {filter = "type", type = name} end
  if #filters > 0 then
    script.on_event(defines.events.on_entity_died, died, filters)
  else
    script.on_event(defines.events.on_entity_died, nil)
  end
end

return events

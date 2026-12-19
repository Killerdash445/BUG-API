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

return events

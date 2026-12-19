local registry = {}

function registry.bind()
  local active = storage.ids and #storage.ids > 0
  script.on_nth_tick(30, active and registry.cleanup or nil)
end

local function restore_reservations(swarm)
  local locks, serial = {}, swarm.serial or 0
  for _, entry in ipairs(swarm.history) do
    serial = math.max(serial, entry.id)
  end
  for id, job in pairs(swarm.active) do
    serial = math.max(serial, id)
    for i, number in ipairs(job.unit_ids) do
      assert(not locks[number], "Overlapping Bug API reservations. Restore a matching backup.")
      locks[number] = id
      local member = job.members[i]
      if member and member.valid and member.unit_number == number then
        registry.remember(member)
      end
    end
  end
  swarm.locks, swarm.serial = locks, serial
end

function registry.init()
  local schema = storage.schema or 1
  assert(schema == 1 or schema == 2 or schema == 3,
    "Unsupported Bug API save format. Use the matching mod version and save.")
  if not storage.units then
    storage.units, storage.ids = {}, {}
  end
  if not storage.ids then
    storage.ids = {}
    for id in pairs(storage.units) do
      storage.ids[#storage.ids + 1] = id
    end
  end
  storage.cursor = storage.cursor or 1
  storage.swarm = storage.swarm or {}
  local swarm = storage.swarm
  swarm.active = swarm.active or {}
  swarm.history = swarm.history or {}
  restore_reservations(swarm)
  storage.management = storage.management or {}
  local management = storage.management
  management.teams = management.teams or {}
  management.profiles = management.profiles or {}
  management.cursor = management.cursor or 1
  management.global_ready = management.global_ready or 0
  storage.schema = 3
  registry.bind()
end

function registry.remember(unit)
  local id = unit.unit_number
  if not storage.units[id] then
    storage.ids[#storage.ids + 1] = id
    if #storage.ids == 1 then
      registry.bind()
    end
  end
  storage.units[id] = unit
end

function registry.get(id)
  local unit = storage.units[id]
  if unit and unit.valid then
    return unit
  end
end

function registry.cleanup()
  local units, ids = storage.units, storage.ids
  local cursor = storage.cursor
  for _ = 1, math.min(64, #ids) do
    if cursor > #ids then
      cursor = 1
    end
    local id = ids[cursor]
    if units[id] and units[id].valid then
      cursor = cursor + 1
    else
      units[id] = nil
      ids[cursor] = ids[#ids]
      ids[#ids] = nil
    end
  end
  storage.cursor = cursor
  if #ids == 0 then
    registry.bind()
  end
end

return registry

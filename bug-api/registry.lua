local registry = {}

function registry.bind()
  local active = storage.ids and #storage.ids > 0
  script.on_nth_tick(30, active and registry.cleanup or nil)
end

function registry.init()
  if storage.schema == nil then
    storage.units = storage.units or {}
    storage.ids = storage.ids or {}
    storage.cursor = storage.cursor or 1
    storage.schema = 1
  end
  if storage.schema == 1 then
    storage.swarm = {serial = 0, active = {}, locks = {}, history = {}}
    storage.schema = 2
  end
  if storage.schema == 2 then
    storage.management = {teams = {}, profiles = {}, cursor = 1, global_ready = 0}
    storage.schema = 3
  end
  assert(storage.schema == 3, "Unsupported Bug API save format")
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
    if units[id].valid then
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

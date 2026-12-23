local query = require("core.query")
local memory = {}
local floor, max, min = math.floor, math.max, math.min
local scopes = {squad = true, colony = true, team = true, allies = true}
local fields = {scope = true, colony = true, ally = true, visible_to = true}
local lifetime, limit = 1800, 256

local function allied(a, b)
  return a.valid and b.valid and a.get_friend(b) and b.get_friend(a)
end

local function force(name)
  return type(name) == "string" and game.forces[name] or nil
end

function memory.prepare(job, options)
  if not query.plain(options) or not scopes[options.scope] then return end
  for key in pairs(options) do
    if not fields[key] then return end
  end
  local spec = job.spec
  local team, scope = spec.force, options.scope
  local observer, ally = force(options.visible_to), force(options.ally)
  if options.visible_to ~= nil and not observer then return end
  local suffix = team.index
  if scope == "allies" then
    if not ally or team == ally or not allied(team, ally) then return end
    suffix = min(team.index, ally.index) .. "/" .. max(team.index, ally.index)
  elseif options.ally ~= nil then
    return
  end
  if scope == "colony" then
    local name = options.colony
    if type(name) ~= "string" or #name > 64 or not name:match("^[%w_%.%-]+$") then return end
    suffix = suffix .. "/" .. name
  elseif options.colony ~= nil then
    return
  end
  if scope == "squad" then suffix = job.id end
  local channel = table.concat({
    spec.owner, spec.surface.index, observer and observer.index or 0, scope, suffix,
  }, "\0")
  return {
    channel = channel, scope = scope, team = team, surface = spec.surface, ally = ally,
    observer = observer, samples = 0, hits = 0, loss = job.policy and job.policy.losses or 0,
  }
end

function memory.active(m)
  if not m.surface.valid or not m.team.valid or m.team.get_surface_hidden(m.surface)
    or m.ally and (not allied(m.team, m.ally) or m.ally.get_surface_hidden(m.surface)) then
    return false
  end
  return not m.observer or m.observer.valid and not m.observer.get_surface_hidden(m.surface)
end

local function allowed(m, x, y)
  return memory.active(m) and (not m.observer or m.observer.is_chunk_charted(m.surface, {x, y}))
end

local function sweep()
  local pool = storage.influence
  for _ = 1, 16 do
    local index = pool.sweep % limit + 1
    pool.sweep = index
    local entry = pool[index]
    if entry and entry.expires <= game.tick then
      pool.lookup[entry.key], pool[index] = nil, nil
      pool.count = pool.count - 1
    end
  end
  if pool.count == 0 then
    storage.influence = nil
    memory.bind()
  end
end

function memory.bind()
  script.on_nth_tick(60, storage.influence and sweep or nil)
end

local function key(m, x, y)
  return m.channel .. "\0" .. x .. ":" .. y
end

local function region(id)
  local pool = storage.influence
  if not pool then
    pool = {cursor = 0, count = 0, sweep = 0, lookup = {}}
    storage.influence = pool
    memory.bind()
  end
  local index = pool.lookup[id]
  if not index then
    index = pool.cursor % limit + 1
    pool.cursor = index
    if pool[index] then
      pool.lookup[pool[index].key] = nil
    else
      pool.count = pool.count + 1
    end
    pool.lookup[id] = index
  elseif pool[index].expires > game.tick then
    return pool[index]
  end
  local entry = {key = id, losses = 0, blockages = 0, arrivals = 0, expires = game.tick}
  pool[index] = entry
  return entry
end

local function faded(entry, value)
  return value * max(0, entry.expires - game.tick) / lifetime
end

function memory.record(job, outcome)
  local p, r = job.orders, job.route
  local m = p and p.memory
  if not m or not r or not r.group or not r.group.valid or p.phase == "returning" then return end
  if not outcome and game.tick < (m.next_sample or 0) then return end
  m.next_sample = game.tick + 120
  local pos = r.group.position
  local x, y = floor(pos.x / 32), floor(pos.y / 32)
  local losses = job.policy and job.policy.losses or 0
  local delta = max(0, losses - m.loss)
  m.loss = losses
  if not allowed(m, x, y) then return end
  local entry = region(key(m, x, y))
  entry.losses = min(100, faded(entry, entry.losses) + delta)
  entry.blockages = min(10, faded(entry, entry.blockages) + (outcome == "blocked" and 1 or 0))
  entry.arrivals = min(10, faded(entry, entry.arrivals) + (outcome == "arrived" and 1 or 0))
  local nearby = entry.last and entry.last ~= job.id and entry.expires > game.tick + lifetime - 120
  entry.congestion = min(8, faded(entry, entry.congestion or 0) + (nearby and 1 or 0))
  entry.support = #job.members
  entry.threat = max(faded(entry, entry.threat or 0), p.combat and p.combat.threat or 0)
  entry.last, entry.expires = job.id, game.tick + lifetime
  m.samples = m.samples + 1
end

local function cost(m, x, y)
  local pool = storage.influence
  if not pool then return 0 end
  local entry = pool[pool.lookup[key(m, x, y)]]
  if not entry or entry.expires <= game.tick or not allowed(m, x, y) then return 0 end
  local danger = entry.threat + entry.losses * 2 + entry.blockages * 3 + entry.congestion
  local cost = faded(entry, danger - entry.arrivals - entry.support * 0.05)
  m.hits = m.hits + 1
  return min(6, max(0, floor(cost)))
end

function memory.pressure(m, point)
  if not m then return 0 end
  return cost(m, floor(point.x / 32), floor(point.y / 32))
end

function memory.avoid(s, x, y)
  x, y = floor(x / 32), floor(y / 32)
  if x == s.origin_x and y == s.origin_y or x == floor(s.x / 32) and y == floor(s.y / 32) then
    return false
  end
  if s.chunk_x ~= x or s.chunk_y ~= y then
    s.chunk_x, s.chunk_y = x, y
    s.danger = cost(s.memory, x, y) >= 3
  end
  return s.danger
end

function memory.summary(m)
  if m then return {scope = m.scope, samples = m.samples, hits = m.hits} end
end

return memory

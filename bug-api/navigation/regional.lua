local grid = require("navigation.grid")
local field = require("navigation.field")
local memory = require("intelligence.memory")
local clearance = require("navigation.clearance")
local distance = require("core.query").distance_squared
local regional = {}
local abs, floor, max, min = math.abs, math.floor, math.max, math.min
local cell, point, visible = grid.cell, grid.point, grid.visible
local margin, maximum = 40, 256

local function key(job, names, x, y, gx, gy)
  table.sort(names)
  local spec = job.spec
  local intel = job.orders and job.orders.memory
  local destination = table.concat({
    spec.owner, spec.force.index, spec.surface.index, table.concat(names, "\0"),
    floor(gx / 8), floor(gy / 8), intel and intel.channel or "",
  }, "\0")
  return destination .. "\0" .. floor(x / 8) .. ":" .. floor(y / 8), destination
end

local function forget(id)
  local cache = storage.swarm.corridors or {}
  for i = #cache, 1, -1 do
    local entry = cache[i]
    if entry.key == id or entry.expires <= game.tick then
      table.remove(cache, i)
    end
  end
end

local function remember(s, points)
  forget(s.key)
  local cache = storage.swarm.corridors or {}
  if #cache >= 16 then
    table.remove(cache, 1)
  end
  cache[#cache + 1] = {
    key = s.key, points = points, expires = game.tick + 1800,
    destination = s.memory and s.destination, directions = s.memory and field.build(s, points),
  }
  storage.swarm.corridors = cache
end

local function start(job, center, r)
  local x, y = floor(center.x), floor(center.y)
  local gx, gy = floor(r.target.x), floor(r.target.y)
  local range = abs(x - gx) + abs(y - gy)
  if range <= 48 or range > maximum then
    r.regional = "native"
    return
  end
  local swarm = storage.swarm
  if swarm.regional_job or swarm.local_job then
    return
  end
  local names, reason = clearance.roster(job)
  if not names then
    r.regional = reason
    return
  end
  local s = {
    surface = job.spec.surface, names = names, x = gx, y = gy,
    left = min(x, gx) - margin, right = max(x, gx) + margin,
    top = min(y, gy) - margin, bottom = max(y, gy) + margin,
    width = abs(gx - x) + 2 * margin + 1, open = {}, checks = 0, blocked = 0,
    memory = job.orders and job.orders.memory, visits = 0, age = 0,
    origin_x = floor(x / 32), origin_y = floor(y / 32),
  }
  s.key, s.destination = key(job, names, x, y, gx, gy)
  s.start, s.goal = cell(s, x, y), cell(s, gx, gy)
  forget()
  for _, entry in ipairs(swarm.corridors or {}) do
    if entry.key == s.key then
      s.cached = entry.points
      break
    end
  end
  if s.memory then
    s.repair, r.repair_tail = r.repair_tail, nil
    if not s.cached and not s.repair and swarm.corridors then
      s.cached = field.join(s, swarm.corridors)
      s.shared = s.cached ~= nil
    end
  end
  swarm.regional_job = job.id
  r.regional, r.planner, r.corridor_key = "searching", s, s.key
end

local function visit(s, parent, x, y, cost)
  if x < s.left or x > s.right or y < s.top or y > s.bottom then
    return
  end
  local id = cell(s, x, y)
  if s.cost[id] and s.cost[id] <= cost then
    return
  end
  if parent and not visible(s, parent, id) then
    return
  end
  local h = floor(abs(s.x - x) / s.stride) + floor(abs(s.y - y) / s.stride)
  local score = cost + h
  local bucket = s.queue[score] or {}
  bucket[#bucket + 1] = id
  s.queue[score], s.parent[id], s.cost[id] = bucket, parent, cost
  s.score = min(s.score, score)
end

local function seed(s, stride)
  s.stride, s.score = stride, 10000
  s.queue, s.parent, s.cost, s.closed = {}, {}, {}, {}
  local x, y = grid.coordinates(s, s.start)
  visit(s, nil, x, y, 0)
end

local function trace(s, id)
  local path, previous = s.rejoined and s.tail or {}, nil
  while id ~= s.start do
    local before = s.parent[id]
    if not previous or previous - id ~= id - before then
      path[#path + 1] = id
    end
    previous, id = id, before
  end
  path[#path + 1] = s.start
  s.turns = path
end

local function smooth(s)
  local bends, last, anchor = {}, s.goal, s.goal
  for _, id in ipairs(s.turns) do
    if not visible(s, anchor, id) then
      if s.exhausted then
        return
      end
      if anchor == last or #bends == 12 then
        return "complex"
      end
      bends[#bends + 1], anchor = point(s, last), last
    end
    last = id
  end
  local points = {}
  for i = #bends, 1, -1 do
    points[#points + 1] = bends[i]
  end
  return #points > 0 and "ready" or "direct", points
end

local function cached(s)
  local previous = s.start
  for _, p in ipairs(s.cached) do
    local x, y = floor(p.x), floor(p.y)
    if x < s.left or x > s.right or y < s.top or y > s.bottom then
      return false
    end
    local id = cell(s, x, y)
    if not visible(s, previous, id) then
      return false
    end
    previous = id
  end
  return visible(s, previous, s.goal)
end

local function advance(s)
  if not s.stride then
    if visible(s, s.start, s.goal) then
      return "direct"
    end
    if s.exhausted then
      return
    end
    if s.cached then
      if cached(s) then
        s.hit = true
        return "ready", s.cached
      end
      if s.exhausted then
        return
      end
      if not s.shared then forget(s.key) end
      if s.memory then s.repair = s.cached end
      s.invalidated = true
    end
    if s.repair then
      s.tail = field.suffix(s, s.repair)
      if s.exhausted then return end
    end
    seed(s, 8)
  end
  if s.turns then
    return smooth(s)
  end
  for _ = 1, 12 do
    local id = s.pending
    if not id then
      local bucket = s.queue[s.score]
      if not bucket or #bucket == 0 then
        s.score = s.score + 1
        bucket = s.queue[s.score]
        if not bucket or #bucket == 0 then
          s.score = s.score + 1
          bucket = s.queue[s.score]
        end
      end
      if not bucket or #bucket == 0 or (s.stride == 8 and s.visits >= 128) then
        if s.stride == 4 then
          return "blocked"
        end
        seed(s, 4)
        return
      end
      if s.visits >= 384 then
        return "limit"
      end
      s.visits = s.visits + 1
      id = table.remove(bucket)
    end
    if not s.closed[id] then
      local x, y = grid.coordinates(s, id)
      local step, cost = s.stride, s.cost[id] + 1
      if (max(abs(x - s.x), abs(y - s.y)) <= step and visible(s, id, s.goal))
        or (s.tail and field.rejoin(s, id, x, y)) then
        trace(s, id)
        return smooth(s)
      end
      local dx, dy = x < s.x and step or -step, y < s.y and step or -step
      visit(s, id, x - dx, y, cost)
      visit(s, id, x, y - dy, cost)
      visit(s, id, x, y + dy, cost)
      visit(s, id, x + dx, y, cost)
      if s.exhausted then
        s.pending = id
        return
      end
      s.pending, s.closed[id] = nil, true
    end
  end
end

function regional.cancel(r)
  if not r or r.navigation ~= "regional" then
    return
  end
  if r.planner then
    storage.swarm.regional_job = nil
    r.planner = nil
  end
  if r.regional == "following" or r.regional == "searching" or r.regional == "ready" then
    r.regional = "cancelled"
  end
  r.corridor, r.planned_types = nil, nil
end

function regional.tick(swarm)
  if swarm.corridors and game.tick % 300 == 0 then
    forget()
  end
  if not swarm.regional_job then
    return
  end
  local job = swarm.active[swarm.regional_job]
  local r = job and job.route
  local s = r and r.planner
  if not s or not s.surface.valid then
    regional.cancel(r)
    swarm.regional_job = nil
    return
  end
  if s.memory and not memory.active(s.memory) then
    regional.cancel(r)
    r.regional = "fallback"
    return
  end
  s.probes, s.exhausted, s.age = 80, false, s.age + 1
  local result, points = advance(s)
  r.region_visits, r.region_checks = s.visits, s.checks
  if not result and s.age < 128 then
    return
  end
  if result == "ready" and not s.hit then
    remember(s, points)
  end
  r.cache_hit, r.cache_invalidated = s.hit, s.invalidated or r.cache_invalidated
  r.field_hit, r.rejoined = s.hit and s.shared, s.rejoined
  r.avoided = s.avoided
  r.regional, r.corridor, r.bend_index = result or "limit", points, 0
  if result == "ready" or result == "direct" then
    r.planned_types = s.names
  end
  swarm.regional_job, r.planner = nil, nil
end

local function blocked(job, center, target)
  local dx, dy = target.x - center.x, target.y - center.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length < 2 then
    return false
  end
  local ahead = min(1, 8 / length)
  return not clearance.sample(job.spec.surface, job.route.planned_types,
    center.x + dx * ahead, center.y + dy * ahead)
end

local function obstructed(job, r, center)
  local swarm = storage.swarm
  if not r.planned_types or game.tick < (r.look_at or 0) or swarm.look_tick == game.tick then
    return false
  end
  swarm.look_tick, r.look_at = game.tick, game.tick + 80
  if r.guide and r.corridor then
    local after = r.corridor[r.bend_index + 1] or r.target
    if blocked(job, r.guide, after) then
      return true
    end
  end
  return blocked(job, center, r.guide or r.target)
end

local function repair(job, center, r)
  forget(r.corridor_key)
  memory.record(job, "blocked")
  if job.orders and job.orders.memory and r.corridor then
    r.repair_tail = {}
    for i = max(1, r.bend_index), #r.corridor do
      r.repair_tail[#r.repair_tail + 1] = r.corridor[i]
    end
  end
  r.corridor, r.planned_types, r.cache_invalidated = nil, nil, true
  if (r.repairs or 0) >= 2 then
    r.regional = "fallback"
  else
    r.repairs, r.regional = (r.repairs or 0) + 1, nil
    start(job, center, r)
  end
  return r.guide and r.target
end

local function yielding(r, center)
  if not r.defer_guide or r.guide then return false end
  local elapsed = game.tick - r.progress_tick
  if elapsed >= math.min(180, r.stall_ticks) and (not r.last_motion_tick
    or game.tick - r.last_motion_tick >= 90) then
    r.defer_guide = nil
    return false
  end
  if not r.corridor then return true end
  local point = r.corridor[1]
  if point and distance(center, r.target) <= distance(point, r.target) then
    r.regional, r.corridor, r.planned_types = "native", nil, nil
    r.defer_guide = nil
  end
  return true
end

function regional.poll(job, center)
  local r = job.route
  local intel = job.orders and job.orders.memory
  if intel and not memory.active(intel) then
    regional.cancel(r)
    r.regional = "fallback"
    return r.guide and r.target
  end
  if not r.regional and r.used == 0 and not r.home_index then
    if #job.members > 48 and table_size(storage.swarm.active) > 4 then
      r.defer_guide = true
    end
    start(job, center, r)
  end
  if yielding(r, center) then return end
  if r.regional == "direct" or r.regional == "arriving" then
    if obstructed(job, r, center) then
      return repair(job, center, r)
    end
    return
  end
  if not r.corridor then
    return r.guide and r.target
  end
  local radius = max(4, r.stop_radius + 3)
  if r.group.state == defines.group_state.finished then
    radius = max(12, math.sqrt(#job.members) * 2)
  end
  if r.guide and distance(center, r.guide) > radius ^ 2 then
    local d = distance(center, r.guide)
    if d + 1 < r.guide_best then
      r.guide_best, r.guide_tick = d, game.tick
    end
    if game.tick - r.guide_tick >= r.stall_ticks or obstructed(job, r, center) then
      return repair(job, center, r)
    end
    return "wait"
  end
  local next_point
  repeat
    r.bend_index = r.bend_index + 1
    next_point = r.corridor[r.bend_index]
  until not next_point or distance(center, next_point) > radius ^ 2
  if not next_point then
    r.corridor, r.regional = nil, "arriving"
    return r.guide and r.target
  end
  if not clearance.valid(job, next_point) then
    return repair(job, center, r)
  end
  r.guide_best, r.guide_tick, r.regional = distance(center, next_point), game.tick, "following"
  return next_point
end

return regional

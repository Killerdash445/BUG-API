local clearance = require("navigation.clearance")
local clear, valid = clearance.clear, clearance.valid
local path = {}
local floor, abs = math.floor, math.abs
local limit, slice, margin = 512, 16, 14

local grid = require("navigation.grid")
local cell, coordinates, point = grid.cell, grid.coordinates, grid.point
local visible = grid.visible

function path.apply(job)
  local r = job.route
  if not valid(job, r.entry) or (r.exit_point and not valid(job, r.exit_point)) then
    r.local_status, r.entry, r.exit_point = "changed", nil, nil
    return false
  end
  r.via, r.next_bend = r.entry, r.exit_point
  r.local_detour, r.via_until = true, game.tick + math.min(300, r.stall_ticks)
  r.entry, r.exit_point, r.local_status = nil, nil, "used"
  return true
end

function path.check_exit(job)
  local r = job.route
  if r.next_bend and not valid(job, r.next_bend) then
    r.local_status, r.next_bend = "changed", nil
  end
  r.local_detour = r.next_bend and true
end

local function exit_point(s, exit, dx, dy)
  local p = point(s, exit)
  if not s.crowded then
    return p
  end
  local x = floor(p.x) + (dx == 0 and 0 or (dx > 0 and 2 or -2))
  local y = floor(p.y) + (dy == 0 and 0 or (dy > 0 and 2 or -2))
  local candidate = cell(s, x, y)
  if clear(s, x, y) and visible(s, exit, candidate) and visible(s, candidate, s.goal) then
    return point(s, candidate)
  end
  return p
end

local function widen_turns(s, first, second)
  local a, b = point(s, first), point(s, second)
  local dx, dy = b.x - a.x, b.y - a.y
  if dx ~= 0 and dy ~= 0 then
    if s.profile == "wide" and math.max(abs(dx), abs(dy)) >= 2 then
      local from = point(s, s.start)
      local x, y = floor(a.x), floor(a.y)
      local gx, gy = floor(b.x), floor(b.y)
      if abs(dx) >= abs(dy) then
        y = abs(a.y - from.y) > abs(b.y - from.y) and y or gy
        gy = y
        x = x + (gx > x and 1 or -1)
      else
        x = abs(a.x - from.x) > abs(b.x - from.x) and x or gx
        gx = x
        y = y + (gy > y and 1 or -1)
      end
      local i, j = cell(s, x, y), cell(s, gx, gy)
      if visible(s, s.start, i) and visible(s, i, j) and visible(s, j, s.goal) then
        return point(s, i), point(s, j)
      end
    end
    return a, b
  end
  local from = point(s, s.start)
  local x = dy == 0 and 0 or (from.x < a.x and 1 or -1)
  local y = dx == 0 and 0 or (from.y < a.y and 1 or -1)
  local i = cell(s, floor(a.x) + x, floor(a.y) + y)
  local j = cell(s, floor(b.x) + x, floor(b.y) + y)
  if clear(s, floor(a.x) + x, floor(a.y) + y)
    and clear(s, floor(b.x) + x, floor(b.y) + y)
    and visible(s, s.start, i) and visible(s, i, j) and visible(s, j, s.goal) then
    return point(s, i), exit_point(s, j, dx, dy)
  end
  return a, b
end

local function smooth(s)
  local bends, anchor, previous, last = {}, s.goal, s.goal, s.goal
  local turns = 0
  local id = s.parent[previous]
  while id do
    local parent = s.parent[id]
    if not parent or parent - id ~= id - previous then
      turns = turns + 1
      if turns > 12 then
        return "complex"
      end
      if not visible(s, anchor, id) then
        if #bends == 2 or last == anchor then
          return "complex"
        end
        bends[#bends + 1], anchor = last, last
      end
      last = id
    end
    previous, id = id, parent
  end
  if #bends == 0 then
    return "clear"
  end
  if bends[2] then
    return "ready", widen_turns(s, bends[2], bends[1])
  end
  return "ready", point(s, bends[1])
end

local function visit(s, x, y, parent, cost)
  if not clear(s, x, y) then
    return
  end
  local id = cell(s, x, y)
  if s.cost[id] and s.cost[id] <= cost then
    return
  end
  s.cost[id], s.parent[id] = cost, parent
  local score = cost + abs(x - s.x) + abs(y - s.y)
  local bucket = s.queue[score]
  if not bucket then
    bucket = {}
    s.queue[score] = bucket
  end
  bucket[#bucket + 1] = id
end

local function seed(s, job)
  local p = point(s, s.start)
  local x, y = floor(p.x), floor(p.y)
  if not clear(s, x, y) then
    local best = math.huge
    for _, unit in ipairs(job.members) do
      if unit.valid and unit.surface == s.surface and unit.force == job.spec.force then
        local pos = unit.position
        local a, b = floor(pos.x), floor(pos.y)
        local distance = (pos.x - p.x) ^ 2 + (pos.y - p.y) ^ 2
        if distance < best and abs(a - s.x) + abs(b - s.y) <= 48 and clear(s, a, b) then
          x, y, best = a, b, distance
        end
      end
    end
    if s.exhausted or best == math.huge then
      return false
    end
    s.start = cell(s, x, y)
  end
  s.vertical = abs(y - s.y) > abs(x - s.x)
  s.score = abs(x - s.x) + abs(y - s.y)
  visit(s, x, y, nil, 0)
  return true
end

local function start(s, job)
  if not s.seeded then
    if not seed(s, job) then
      return "blocked"
    end
    if s.exhausted then
      s.start = s.origin
      return
    end
    s.seeded = true
  end
  if not s.direct then
    if visible(s, s.start, s.goal) then
      return "clear"
    end
    s.direct = not s.exhausted
  end
end

local function advance(s, job)
  if not s.direct then
    local status = start(s, job)
    if status or s.exhausted then
      return status
    end
  end
  if s.smoothing then
    return smooth(s)
  end
  for _ = 1, slice do
    local id = s.pending
    if not id then
      local bucket = s.queue[s.score]
      if not bucket or #bucket == 0 then
        s.score = s.score + 2
        bucket = s.queue[s.score]
        if not bucket or #bucket == 0 then
          return "blocked"
        end
      end
      id = table.remove(bucket)
      s.visits = s.visits + 1
    end
    if id == s.goal then
      s.smoothing = true
      return smooth(s)
    end
    if s.visits == limit then
      return "limit"
    end
    if not s.closed[id] then
      local x, y = coordinates(s, id)
      local cost = s.cost[id] + 1
      local dx, dy = s.vertical and 0 or 1, s.vertical and 1 or 0
      visit(s, x - dy, y - dx, id, cost)
      visit(s, x + dy, y + dx, id, cost)
      visit(s, x - dx, y - dy, id, cost)
      visit(s, x + dx, y + dy, id, cost)
      if s.exhausted then
        s.pending = id
        return
      end
      s.pending, s.closed[id] = nil, true
    end
  end
end

function path.request(job)
  local r = job.route
  if storage.swarm.local_job or storage.swarm.regional_job
    or r.local_status or r.home_index or r.used > 0 then
    return
  end
  local x, y = floor(r.center.x), floor(r.center.y)
  local gx, gy = floor(r.target.x), floor(r.target.y)
  local distance = abs(x - gx) + abs(y - gy)
  if distance > 48 then
    return
  end
  local names, err
  if r.navigation then
    names, err = clearance.roster(job)
    if not names then
      r.local_status = err
      return
    end
  end
  local s = {
    surface = job.spec.surface, names = names or {r.prototype}, x = gx, y = gy,
    profile = r.navigation, crowded = r.navigation and #job.members >= 10,
    checks = 0, blocked = 0, wide = r.navigation == "wide", age = 0,
    left = math.min(x, gx) - margin, right = math.max(x, gx) + margin,
    top = math.min(y, gy) - margin, bottom = math.max(y, gy) + margin,
    width = abs(gx - x) + 2 * margin + 1,
    open = {}, closed = {}, parent = {}, queue = {}, cost = {}, visits = 0,
  }
  s.start, s.goal = cell(s, x, y), cell(s, gx, gy)
  s.origin = s.start
  r.search, r.local_status = s, "searching"
  storage.swarm.local_job = job.id
end

function path.cancel(r)
  if r and (r.search or r.entry) then
    if r.search then
      storage.swarm.local_job = nil
    end
    r.search, r.entry, r.exit_point, r.local_status = nil, nil, nil, "cancelled"
  end
end

function path.tick(swarm)
  local job = swarm.active[swarm.local_job]
  local r = job and job.route
  local s = r and r.search
  if not s or not s.surface.valid then
    path.cancel(r)
    swarm.local_job = nil
    return
  end
  s.probes, s.exhausted, s.age = 80, false, s.age + 1
  local status, entry, exit = advance(s, job)
  r.local_visits, r.clearance_checks, r.blocked_cells = s.visits, s.checks, s.blocked
  if s.age >= 64 and (s.exhausted or not status) then
    status, entry, exit = "limit", nil, nil
  elseif s.exhausted then
    return
  elseif s.wide and status == "complex" and s.smoothing and s.age < 64 then
    r.clearance_fallback, s.wide = true, false
    return
  elseif s.wide and status == "blocked" and s.visits < limit and s.age < 64 then
    s.start, s.wide, s.seeded, s.direct = s.origin, false, nil, nil
    s.pending, s.smoothing = nil, nil
    s.closed, s.parent, s.queue, s.cost = {}, {}, {}, {}
    r.clearance_fallback = true
    return
  end
  if not status then
    return
  end
  r.local_status, r.entry, r.exit_point = status, entry, exit
  r.search = nil
  swarm.local_job = nil
end

return path

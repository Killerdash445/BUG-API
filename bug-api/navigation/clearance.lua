local clearance = {}
local memory = require("intelligence.memory")
local floor = math.floor

function clearance.roster(job)
  local seen, names = {}, {}
  for _, unit in ipairs(job.members) do
    if not unit.valid or unit.force ~= job.spec.force or unit.surface ~= job.spec.surface then
      return nil, "changed"
    end
    local name = unit.name
    if not seen[name] then
      if #names == 8 then
        return nil, "diverse"
      end
      seen[name], names[#names + 1] = true, name
    end
  end
  if #names == 0 then
    return nil, "changed"
  end
  return names
end

function clearance.sample(surface, names, x, y)
  if not surface.is_chunk_generated({floor(x / 32), floor(y / 32)}) then
    return false
  end
  local point = {x, y}
  for _, name in ipairs(names) do
    if surface.entity_prototype_collides(name, point, false) then
      return false
    end
  end
  return true
end

function clearance.valid(job, point)
  local route = job.route
  local names = route.navigation and clearance.roster(job) or nil
  if route.navigation and not names then
    return false
  end
  return clearance.sample(job.spec.surface, names or {route.prototype}, point.x, point.y)
end

local function tile(s, x, y)
  if x < s.left or x > s.right or y < s.top or y > s.bottom then
    return false
  end
  local id = (y - s.top) * s.width + x - s.left + 1
  if s.open[id] == nil then
    if s.probes < #s.names then
      s.exhausted = true
      return false
    end
    s.probes = s.probes - #s.names
    if s.memory and memory.avoid(s, x, y) then
      s.open[id], s.avoided = false, (s.avoided or 0) + 1
      return false
    end
    s.checks = s.checks + #s.names
    s.open[id] = clearance.sample(s.surface, s.names, x + 0.5, y + 0.5)
    if not s.open[id] then
      s.blocked = s.blocked + 1
    end
  end
  return s.open[id]
end

function clearance.clear(s, x, y)
  if not tile(s, x, y) then
    return false
  end
  return not s.wide or (tile(s, x - 1, y) and tile(s, x + 1, y)
    and tile(s, x, y - 1) and tile(s, x, y + 1))
end

return clearance

local query = require("core.query")
local recruitment = require("swarm.recruitment")
local creatures = require("combat.creatures")
local squads = {}
local settings = {formation = true, preferred_size = true, spacing = true}

function squads.validate(options)
  if not query.plain(options) then
    return false
  end
  for name in pairs(options) do
    if not settings[name] then
      return false
    end
  end
  return (options.formation == "column" or options.formation == "front")
    and query.integer(options.preferred_size, 10, 50)
    and (options.spacing == nil or query.integer(options.spacing, 0, 120))
end

local ranks = {
  scout = 1, tank = 2, frontline = 3, siege = 4, guard = 5, flanker = 6,
  commander = 7, ranged = 8, support = 9, reserve = 10,
}

local function lead(a, b)
  if a.rank ~= b.rank then return a.rank < b.rank end
  return recruitment.nearest(a, b)
end

local function partition(job, origin, target, config)
  local dx, dy = target.x - origin.x, target.y - origin.y
  if config.formation == "front" then
    dx, dy = -dy, dx
  end
  local units, roles = {}, {}
  local tactics = job.objective or job.orders and job.orders.steps[1].tactics
  for i, unit in ipairs(job.members) do
    local pos = unit.position
    units[i] = {
      unit = unit, pos = pos, id = job.unit_ids[i],
      distance = -(pos.x * dx + pos.y * dy),
    }
    if tactics then
      local name = unit.name
      roles[name] = roles[name] or (tactics.roles and tactics.roles[name])
        or creatures.read(unit.prototype).role
      units[i].rank = ranks[roles[name]]
    end
  end
  table.sort(units, tactics and lead or recruitment.nearest)
  return units
end

local function matches(job, part)
  local group = part.group
  if not group.valid or group.surface ~= job.spec.surface or group.force ~= job.spec.force
    or not group.is_script_driven or group.parent_group or group.distraction_command then
    return false
  end
  local cmd = group.command
  if cmd and (not part.started or cmd.type ~= defines.command.go_to_location
    or not cmd.destination or cmd.distraction ~= defines.distraction.none
    or cmd.radius ~= job.route.stop_radius
    or query.distance_squared(cmd.destination, job.route.target) > 0.0001) then
    return false
  end
  return true
end

local function controls(job, part)
  if not matches(job, part) then
    return false
  end
  local members = part.group.commandable_members
  local ids = job.commandable_ids
  if not ids then
    ids = {}
    job.commandable_ids = ids
  end
  for _, member in ipairs(members) do
    local key = member.unique_id
    local id = ids[key]
    if not id and member.is_entity then
      id = member.entity.unit_number
      ids[key] = id
    end
    if not id or storage.swarm.locks[id] ~= job.id then
      return false
    end
  end
  return true, #members
end

function squads.check(job)
  local total, lead = 0, false
  for _, part in ipairs(job.route.parts) do
    if part.group.valid then
      local owned, count = controls(job, part)
      if not owned then
        return "control_changed"
      end
      part.count = count
      if count > 0 and part.group == job.route.group then
        lead = true
      end
      total = total + count
    else
      part.count = 0
    end
  end
  if total ~= #job.members then
    for _, unit in ipairs(job.members) do
      if not unit.valid then
        return "unit_removed"
      elseif unit.force ~= job.spec.force or unit.surface ~= job.spec.surface then
        return "scope_changed"
      end
    end
    return "member_detached"
  end
  if total == 0 then
    return "group_lost"
  end
  if not lead then
    for _, part in ipairs(job.route.parts) do
      if part.count > 0 then
        job.route.group = part.group
        break
      end
    end
  end
end

local function part_for(route, group)
  for _, part in ipairs(route.parts) do
    if group and group == part.group and group.valid then
      return part
    end
  end
end

function squads.contains(route, group)
  if not route.parts then
    return group == route.group
  end
  return part_for(route, group) ~= nil
end

function squads.release(job)
  for _, part in ipairs(job.route.parts) do
    if controls(job, part) then
      part.group.destroy()
    end
  end
end

local function launch(route, part)
  part.started = game.tick
  route.commands = route.commands + 1
  route.progress_tick = game.tick
  part.group.set_command{
    type = defines.command.go_to_location, destination = route.target, radius = route.stop_radius,
    distraction = defines.distraction.none, pathfind_flags = {cache = true},
  }
  if part.group.valid then
    part.group.start_moving()
  end
end

function squads.start(job, route, center, count, create, add)
  local units = partition(job, center, route.target, route.squad)
  local parts = {}
  for i = 1, count do
    local first = math.floor((i - 1) * #units / count) + 1
    local last = math.floor(i * #units / count)
    local anchor = units[math.floor((first + last) / 2)].pos
    local group, err = create(job, anchor, i < count)
    if not group then
      for _, part in ipairs(parts) do
        if part.group.valid and not part.group.has_command and part.group.is_script_driven
          and not part.group.parent_group and #part.group.commandable_members == 0 then
          part.group.destroy()
        end
      end
      return err
    end
    parts[i] = {group = group, first = first, last = last, anchor = anchor, count = 0}
  end
  job.state, job.route = "moving", route
  route.parts, route.group, route.formed = parts, parts[1].group, count
  job.launching = true
  for _, part in ipairs(parts) do
    for i = part.first, part.last do
      local unit = units[i].unit
      local reason = recruitment.member_issue(unit, job.spec)
      if reason or not matches(job, part) then
        job.launching = nil
        return reason or "control_changed"
      end
      add(job, unit, part.group)
    end
  end
  job.launching = nil
  local err = recruitment.scope_error(job.spec) or squads.check(job)
  if err then
    return err
  end
  launch(route, parts[1])
end

function squads.advance(route, take_slot)
  local previous
  for _, part in ipairs(route.parts) do
    if part.count > 0 then
      if not part.started then
        local delay = route.squad.spacing or 30
        local elapsed = previous and game.tick - previous.started or delay + 60
        if elapsed < delay then
          return true
        end
        if previous and delay > 0 and elapsed < delay + 60
          and query.distance_squared(previous.anchor, previous.group.position) < 16 then
          route.waits = (route.waits or 0) + 1
          return true
        end
        if not take_slot() then
          return true
        end
        launch(route, part)
      end
      previous = part
    end
  end
  return false
end

function squads.near_target(route)
  local distance = math.max(24, route.radius + 12) ^ 2
  for _, part in ipairs(route.parts) do
    if part.count > 0 and query.distance_squared(part.group.position, route.target) > distance then
      return false
    end
  end
  return true
end

function squads.unite(job, add)
  local route = job.route
  local leader = part_for(route, route.group)
  if not leader then
    return "group_lost"
  end
  job.launching = true
  for _, unit in ipairs(job.members) do
    local parent = unit.valid and unit.commandable and unit.commandable.parent_group
    local source = part_for(route, parent)
    if not source or not route.group.valid then
      job.launching = nil
      return "member_detached"
    end
    if parent ~= route.group then
      if not matches(job, leader) or not matches(job, source) then
        job.launching = nil
        return "control_changed"
      end
      add(job, unit, route.group)
    end
  end
  job.launching = nil
  local err = squads.check(job)
  if err then
    return err
  end
  for _, part in ipairs(route.parts) do
    if part.group ~= route.group and part.group.valid then
      if part.count > 0 then
        return "member_detached"
      end
      part.group.destroy()
    end
  end
  route.parts, route.regroups = nil, route.regroups + 1
end

function squads.summary(route)
  if not route.formed then
    return
  end
  local groups = {}
  for _, part in ipairs(route.parts or {}) do
    if part.group.valid and part.count > 0 then
      groups[#groups + 1] = {
        count = part.count, center = part.group.position, started = part.started,
      }
    end
  end
  return {
    formed = route.formed, formation = route.squad.formation, groups = groups,
    waits = route.waits or 0, reunited = route.parts == nil,
  }
end

return squads

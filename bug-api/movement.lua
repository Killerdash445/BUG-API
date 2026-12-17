local query = require("query")
local routes = require("routes")
local recruitment = require("recruitment")
local limits = recruitment.limits
local movement = {}

function movement.has_slot()
  local swarm = storage.swarm
  return swarm.command_tick ~= game.tick or swarm.commands < limits.max_starts_per_tick
end

local function take_slot()
  local swarm = storage.swarm
  if swarm.command_tick ~= game.tick then
    swarm.command_tick = game.tick
    swarm.commands = 0
  end
  if swarm.commands >= limits.max_starts_per_tick then
    return false
  end
  swarm.commands = swarm.commands + 1
  return true
end

local function owns(job)
  local route = job.route
  local group = route.group
  if not group.valid or not group.is_script_driven or group.force ~= job.spec.force
    or group.surface ~= job.spec.surface or group.parent_group or group.distraction_command then
    return false
  end
  local command = group.command
  if not command then
    return true
  end
  if route.activity == "hold" then
    return command.type == defines.command.stop and command.distraction == defines.distraction.none
  elseif route.activity == "attack_area" then
    return command.type == defines.command.attack_area and command.destination ~= nil
      and query.distance_squared(command.destination, route.points[1]) < 0.0001
      and command.radius == route.attack_radius and command.distraction == defines.distraction.none
  elseif route.gathering then
    return false
  end
  return command.type == defines.command.go_to_location and command.destination ~= nil
    and query.distance_squared(command.destination, route.target) < 0.0001
    and command.distraction == defines.distraction.none and command.radius == route.stop_radius
end

local function owns_members(job, members)
  local locks = storage.swarm.locks
  local ids = job.commandable_ids
  if not ids then
    ids = {}
    for _, member in ipairs(members) do
      if not member.is_entity then
        return false
      end
      local id = member.entity.unit_number
      if locks[id] ~= job.id then
        return false
      end
      ids[member.unique_id] = id
    end
    job.commandable_ids = ids
    return true
  end
  for _, member in ipairs(members) do
    if locks[ids[member.unique_id]] ~= job.id then
      return false
    end
  end
  return true
end

function movement.release(job)
  if not job.route then
    return
  end
  routes.cancel_check(job.route)
  if owns(job) and owns_members(job, job.route.group.commandable_members) then
    job.route.group.destroy()
  end
end

function movement.error(job)
  if not job.route.group.valid then
    return "group_lost"
  end
  if not owns(job) then
    return "control_changed"
  end
  local members = job.route.group.commandable_members
  if #members ~= #job.members then
    for _, unit in ipairs(job.members) do
      if not unit.valid then
        return "unit_removed"
      elseif unit.force ~= job.spec.force or unit.surface ~= job.spec.surface then
        return "scope_changed"
      end
    end
    return #members > #job.members and "control_changed" or "member_detached"
  end
  if not owns_members(job, members) then
    return "control_changed"
  end
end

function movement.summary(route)
  if not route then
    return
  end
  return {
    origin = route.origin, waypoint = route.index, legs = #route.points,
    returning = route.index == route.home_index, deadline = route.deadline,
    requested = route.points[route.index], target = route.target, arrived = route.arrived,
    adjustments = route.adjustments, retries = route.used, commands = route.commands,
    regroups = route.regroups, gathering = route.gathering, center = route.center,
    forming = route.depart_at ~= nil, checking = route.probe ~= nil,
    detouring = route.via ~= nil,
    path_checks = route.path_checks or 0, path_adjustments = route.path_adjustments or 0,
  }
end

local function measure(job, target, radius)
  local arrived, x, y, remaining = 0, 0, 0, 0
  for _, unit in ipairs(job.members) do
    local p = unit.position
    x, y = x + p.x, y + p.y
    local d = query.distance_squared(p, target)
    if d <= radius * radius then
      arrived = arrived + 1
    elseif job.orders then
      remaining = remaining + math.sqrt(d) - radius
    end
  end
  return arrived, {x = x / #job.members, y = y / #job.members}, remaining
end

function movement.roster_changed(job)
  job.commandable_ids = nil
  local route = job.route
  if route and #job.members > 0 then
    routes.cancel_check(route)
    route.detour, route.best_arrived = nil, nil
    route.prototype = routes.representative(job.members)
    route.arrived, route.last_position, route.remaining = measure(job, route.target, route.radius)
  end
end

local function send(job, index, target, retry)
  local r = job.route
  r.via, r.next_bend, r.via_until = nil, nil, nil
  if target == r.approach then
    r.path_adjustments = (r.path_adjustments or 0) + 1
  end
  routes.cancel_check(r)
  if retry then
    r.used = r.used + 1
    r.misses = r.misses or {}
    r.misses[#r.misses + 1] = r.target
  else
    r.misses = nil
  end
  r.gathering, r.activity, r.depart_at = false, nil, nil
  r.index, r.target = index, target
  r.best_arrived = nil
  r.commands = r.commands + 1
  if query.distance_squared(target, r.points[index]) > 0.0001 then
    r.adjustments = r.adjustments + 1
  end
  r.arrived, r.last_position, r.remaining = measure(job, target, r.radius)
  r.progress_tick, r.detour, r.center = game.tick, nil, r.last_position
  r.group.set_command{
    type = defines.command.go_to_location, destination = target, radius = r.stop_radius,
    distraction = defines.distraction.none, pathfind_flags = {cache = not retry},
  }
  if r.group.valid then
    r.group.start_moving()
  end
end

function movement.prepare(job, options)
  local route, err = routes.plan(job, options)
  if not route then
    return nil, err
  end
  local target, reason = routes.target(job, route, 1, 0)
  if not target then
    return nil, reason
  end
  route.target, route.index = target, 1
  route.used, route.commands, route.adjustments, route.regroups = 0, 0, 0, 0
  route.stop_radius = math.min(3, math.floor(route.radius / 2))
  return route
end

local function new_group(job, point)
  job.launching = true
  local group = job.spec.surface.create_unit_group{position = point, force = job.spec.force}
  job.launching = nil
  if not group or not group.valid or group.has_command or not group.is_script_driven
    or #group.commandable_members > 0 or group.parent_group or group.distraction_command
    or group.force ~= job.spec.force or group.surface ~= job.spec.surface then
    return nil, "group_unavailable"
  end
  local err = recruitment.scope_error(job.spec)
  if not err then
    if job.route then
      err = movement.error(job)
    else
      err = recruitment.member_error(job)
    end
  end
  if err then
    group.destroy()
    return nil, err
  end
  return group
end

function movement.add_member(job, unit)
  job.commandable_ids = nil
  local group = job.route.group
  if not job.orders then
    group.add_member(unit)
    return
  end
  unit.commandable.set_command{
    type = defines.command.group, group = group,
    distraction = defines.distraction.none, use_group_distraction = false,
  }
end

local function join(job, group, previous)
  for _, unit in ipairs(job.members) do
    if not group.valid then
      return "group_lost"
    end
    if group.has_command or not group.is_script_driven or group.parent_group then
      return "control_changed"
    end
    if previous then
      if not unit.valid or not unit.commandable or unit.commandable.parent_group ~= previous then
        return "member_detached"
      end
    else
      local err = recruitment.member_issue(unit, job.spec)
      if err then
        return err
      end
    end
    movement.add_member(job, unit)
  end
  return recruitment.scope_error(job.spec) or movement.error(job)
end

local function formation(job, center)
  local nearest, distance, spread = nil, math.huge, 0
  for _, unit in ipairs(job.members) do
    local position = unit.position
    local d = query.distance_squared(position, center)
    if d < distance then
      nearest, distance = position, d
    end
    spread = math.max(spread, d)
  end
  return nearest, math.sqrt(spread)
end

function movement.start(job, route)
  if not take_slot() then
    return "movement_limit"
  end
  local arrived, center, remaining = measure(job, route.target, route.radius)
  local anchor, spread = formation(job, center)
  local close = #job.members == 1 and not job.orders
    and query.distance_squared(center, route.target) <= 16 ^ 2
  local group, err = new_group(job, close and route.target or anchor)
  if not group then
    return err
  end
  route.group = group
  job.route = route
  job.state = "moving"
  job.launching = true
  local problem = join(job, group)
  job.launching = nil
  if problem then
    return problem
  end
  route.center = center
  if not close and spread > 8 and job.orders and arrived < #job.members then
    route.depart_at = game.tick + math.min(45, math.ceil((spread - 8) * 3))
    route.arrived, route.last_position, route.remaining = arrived, center, remaining
    route.gathering, route.progress_tick = true, game.tick
  elseif close or arrived == #job.members then
    route.arrived, route.last_position, route.remaining = arrived, center, remaining
    route.gathering, route.progress_tick = true, game.tick
    if query.distance_squared(route.points[1], route.target) > 0.0001 then
      route.adjustments = 1
    end
  else
    send(job, 1, route.target, false)
  end
end

local function regroup(job, point)
  local route = job.route
  local group, err = new_group(job, point or route.target)
  if not group then
    return "failed", err
  end
  job.launching = true
  local previous = route.group
  route.group = group
  route.gathering = true
  route.regroups = route.regroups + 1
  route.progress_tick = game.tick
  local problem = join(job, group, previous)
  if previous.valid and #previous.commandable_members == 0 and previous.is_script_driven then
    previous.destroy()
  end
  job.launching = nil
  if problem then
    return "failed", problem
  end
end

function movement.redirect(job, route)
  if not take_slot() then
    return "movement_limit"
  end
  local old = job.route
  routes.cancel_check(old)
  route.group, route.origin = old.group, old.origin
  job.route = route
  send(job, 1, route.target, false)
end

function movement.activity(job, step)
  if not take_slot() then
    return false
  end
  local route = job.route
  route.gathering = false
  route.activity, route.attack_radius = step.action, step.attack_radius
  route.commands = route.commands + 1
  local command = {type = defines.command.stop, distraction = defines.distraction.none}
  if step.action == "attack_area" then
    command.type = defines.command.attack_area
    command.destination = route.points[1]
    command.radius = step.attack_radius
  end
  route.group.set_command(command)
  if route.group.valid then
    route.group.start_moving()
  end
  return true
end

local function next_target(job, route, index, retry)
  if not movement.has_slot() then
    return nil, "movement_limit"
  end
  local target, err = routes.target(job, route, index, retry)
  if target then
    take_slot()
  end
  return target, err
end

function movement.recall(job)
  local route = job.route
  if route.index == route.home_index then
    return "already_returning"
  end
  local index = route.index + 1
  local points = {}
  for i = 1, route.index do
    points[i] = route.points[i]
  end
  points[index] = route.origin
  local preview = {
    points = points, prototype = route.prototype, radius = route.radius,
    fallback_radius = route.fallback_radius,
  }
  local target, err = next_target(job, preview, index, 0)
  if not target then
    return err
  end
  route.points, route.home_index = points, index
  if job.orders then
    route.arrival_percent, route.used = 100, 0
    route.radius = job.orders.home_radius or route.radius
    route.stop_radius = math.min(3, math.floor(route.radius / 2))
  end
  send(job, index, target, false)
end

local function progress(job, center, remaining, arrived)
  local r = job.route
  local closer = job.orders and remaining <= (r.remaining or remaining) - 0.5
  local moved = not job.orders and query.distance_squared(center, r.last_position) >= 1
  local best = r.best_arrived or r.arrived
  r.best_arrived = math.max(best, arrived)
  if closer or moved or arrived > best then
    r.progress_tick, r.last_position, r.detour = game.tick, center, nil
    r.remaining = math.min(r.remaining or remaining, remaining)
  elseif game.tick - r.progress_tick >= r.stall_ticks
    and r.group.state == defines.group_state.moving
    and query.distance_squared(center, r.last_position) >= 1 then
    local recent = r.detour or {}
    for _, point in ipairs(recent) do
      if query.distance_squared(center, point) < 1 then
        return
      end
    end
    if #recent == 4 then
      table.remove(recent, 1)
    end
    recent[#recent + 1] = r.last_position
    r.detour, r.progress_tick, r.last_position = recent, game.tick, center
  end
end

function movement.step(job)
  local r = job.route
  if r.via then
    local n, center = measure(job, r.via, r.radius)
    r.center = center
    if n * 4 < 3 * #job.members and game.tick < r.via_until then
      return
    end
    if not take_slot() then
      return
    end
    r.via, r.next_bend = r.next_bend, nil
    if not r.via then
      r.best_arrived = nil
      r.arrived, r.last_position, r.remaining = measure(job, r.target, r.radius)
    end
    r.via_until = r.via and game.tick + math.min(1800, 6 * r.stall_ticks)
    return regroup(job, r.via)
  end
  local arrived, center, remaining = measure(job, r.target, r.radius)
  r.center = center
  if r.depart_at then
    if arrived * 100 >= #job.members * (r.arrival_percent or 100) then
      r.depart_at = nil
    elseif game.tick >= r.depart_at and take_slot() then
      send(job, r.index, r.target, false)
      return
    else
      return
    end
  end
  progress(job, center, remaining, arrived)
  r.arrived = arrived

  local index, retry = r.index, false
  local state = r.group.state
  local stopped = not r.gathering and state == defines.group_state.finished
  local elapsed = game.tick - r.progress_tick
  local regroup_range_squared = math.max(16 ^ 2, 9 * #job.members)
  if arrived * 100 >= #job.members * (r.arrival_percent or 100) then
    routes.cancel_check(r)
    if index == #r.points then
      return "completed"
    end
    index = index + 1
  elseif stopped and query.distance_squared(center, r.target) <= regroup_range_squared then
    if take_slot() then
      routes.cancel_check(r)
      return regroup(job)
    end
    return
  elseif state == defines.group_state.pathfinding and elapsed < 2 * r.stall_ticks then
    return
  elseif elapsed >= r.stall_ticks or (stopped and elapsed >= 30 and r.fallback_radius > 0) then
    if r.used >= r.retries then
      return "failed", "stalled"
    end
    retry = true
  else
    return
  end
  local target, err = next_target(job, r, index, retry and r.used + 1 or 0)
  if err == "movement_limit" or err == "checking_path" then
    return
  end
  if not target then
    return "failed", err
  end
  if retry and target == r.approach and r.bend then
    r.via, r.via_until = r.bend, game.tick + math.min(600, 2 * r.stall_ticks)
    r.next_bend = r.exit
    r.target, r.arrived = target, 0
    r.adjustments = r.adjustments + 1
    r.used, r.path_adjustments = r.used + 1, (r.path_adjustments or 0) + 1
    routes.cancel_check(r)
    return regroup(job, r.via)
  end
  send(job, index, target, retry)
end

return movement

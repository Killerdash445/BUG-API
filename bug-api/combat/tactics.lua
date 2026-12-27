local query = require("core.query")
local creatures = require("combat.creatures")
local targets = require("combat.targets")
local position = require("combat.position")
local tactics = {}

local fields = {
  mission = true, personality = true, priorities = true, roles = true,
  breach = true, flank = true, risk = true,
}
local styles = {
  balanced = {distance = 2, intercept = 0},
  aggressive = {distance = 1, intercept = 0},
  cautious = {distance = 3, intercept = 5, risk = 2},
  territorial = {distance = 1, intercept = 25, tether = 0.8},
  coordinated = {distance = 2, intercept = 0, flank = true},
  guerrilla = {distance = 3, intercept = 0, flank = true, risk = 3, raid = 300},
  defensive = {distance = 2, intercept = 15, risk = 3},
  overwhelming = {distance = 1, intercept = 0, risk = 1},
  protective = {distance = 4, intercept = 35, tether = 0.6},
}

function tactics.style(name)
  return styles[name or "balanced"]
end

function tactics.valid(opts)
  if not query.plain(opts) or not targets.validate(opts) then return false end
  for key in pairs(opts) do
    if not fields[key] then return false end
  end
  if opts.personality ~= nil and not styles[opts.personality] then return false end
  if opts.risk ~= nil and not query.integer(opts.risk, 0, 20) then return false end
  if opts.flank ~= nil and type(opts.flank) ~= "boolean" then return false end
  if opts.breach ~= nil and type(opts.breach) ~= "boolean" then return false end
  if opts.breach and opts.mission ~= "attack" then return false end
  if opts.roles ~= nil then
    if not query.plain(opts.roles) then return false end
    local count = 0
    for name, role in pairs(opts.roles) do
      count = count + 1
      if count > 16 or not creatures.valid{role = role} or type(name) ~= "string"
        or not prototypes.entity[name] or prototypes.entity[name].type ~= "unit" then
        return false
      end
    end
  end
  return true
end

local function add_weapon(allowed, attack)
  if not allowed or not attack then return allowed end
  local filter = attack.ammo_type and attack.ammo_type.target_filter
  if not filter or #filter == 0 then return nil end
  for _, name in ipairs(filter) do allowed[name] = true end
  return allowed
end

local function composition(job, roles)
  local added = job.policy and job.policy.added
  local cached = job.route.composition
  if cached and cached.count == #job.members and cached.added == added then return cached end
  local seen, counts, allowed = {}, {}, {}
  local minimum, range, ranged = 0, math.huge, 0
  for _, unit in ipairs(job.members) do
    local name = unit.name
    local info = seen[name]
    if not info then
      local attack
      info, attack = creatures.read(unit.prototype)
      allowed = add_weapon(allowed, attack)
      if roles then info.role = roles[name] or info.role end
      seen[name] = info
    end
    local role = info.role
    counts[role] = (counts[role] or 0) + 1
    if role == "ranged" and info.range > 3 then
      ranged = ranged + 1
      range = math.min(range, info.range)
      minimum = math.max(minimum, info.minimum)
    end
  end
  job.route.composition = {
    added = added, count = #job.members,
    roles = counts, range = ranged * 2 > #job.members and range or nil,
    minimum = minimum, flank = counts.flanker ~= nil, allowed = allowed,
  }
  return job.route.composition
end

function tactics.due(job, step)
  local route = job.route
  if not route.composition then return true end
  if route.focus and not targets.allowed(job, step, route.focus) then return true end
  return game.tick >= route.next_choice
end

local function defend(job, step, style)
  local radius = step.attack_radius * (style.tether or 1)
  local origin = job.route.group.position
  local home = step.route.destination
  if query.distance_squared(origin, home) > math.max(2, radius * 0.5) ^ 2 then
    return "regroup", nil, job.route.target
  end
  return "watch"
end

local function decide(job, step, style, profile, summary)
  local route, opts = job.route, step.tactics
  local target, threat, kind = targets.choose(job, step, style)
  summary.threat, summary.category = threat, kind
  local risk = opts.risk or style.risk
  if risk and risk > 0 and threat > risk * #job.members then return "withdraw" end
  if style.raid and game.tick - summary.since >= style.raid then return "withdraw" end
  if not target then return defend(job, step, style) end
  if route.point and route.approached == target and game.tick < route.approach_until
    and query.distance_squared(route.group.position, route.point) > 2.25 then
    return summary.decision, nil, route.point
  end
  return position.choose(job, step, target, profile, style)
end

function tactics.command(job, step)
  local route, opts = job.route, step.tactics
  local personality = opts.personality or "balanced"
  local profile = composition(job, opts.roles)
  local summary = job.orders.combat or {
    mission = opts.mission, personality = personality, since = game.tick, choices = 0,
  }
  local decision, target, point = decide(job, step, styles[personality], profile, summary)
  if point and point ~= route.point then route.approach_until = game.tick + 180 end
  summary.decision, summary.roles = decision, profile.roles
  summary.choices, summary.tick = summary.choices + 1, game.tick
  job.orders.combat = summary
  route.next_choice = game.tick + 60
  local unchanged = route.activity == "tactics" and route.focus == target and route.point == point
  route.focus, route.point, route.activity = target, point, "tactics"
  if unchanged and route.group.has_command then return end
  local command = {type = defines.command.stop, distraction = defines.distraction.none}
  if target then
    command.type, command.target = defines.command.attack, target
  elseif point then
    command.type = defines.command.go_to_location
    command.destination, command.radius = point, 1
  end
  return command
end

function tactics.owns(route, command)
  if command.distraction ~= defines.distraction.none then return false end
  if route.focus then
    return command.type == defines.command.attack and (command.target == route.focus
      or not route.focus.valid and command.target == nil)
  elseif route.point then
    return command.type == defines.command.go_to_location and command.radius == 1
      and command.destination and query.distance_squared(command.destination, route.point) < 0.0001
  end
  return command.type == defines.command.stop
end

tactics.composition = composition

return tactics

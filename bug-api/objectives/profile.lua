local query = require("core.query")
local tactics = require("combat.tactics")
local profile = {}

local presets = {
  basic = {interval = 120, scans = 12, attempts = 0, arrival = 60},
  coordinated = {interval = 90, scans = 24, attempts = 1, arrival = 65},
  tactical = {interval = 60, scans = 36, attempts = 2, arrival = 70},
  strategic = {interval = 45, scans = 48, attempts = 3, arrival = 75},
  custom = {interval = 60, scans = 32, attempts = 2, arrival = 70},
}

local bounds = {
  max_span = {96, 2, 256}, max_range = {1024, 1, 1000000}, pursuit = {0, 0, 32},
  clear_ticks = {120, 30, 3600}, follow = {8, 4, 24}, replacements = {0, 0, 100},
  refill_interval = {180, 60, 3600}, retreat = {0, 0, 100}, risk = {0, 0, 20},
  retries = {2, 0, 3}, stall_ticks = {240, 60, 3600}, squad_size = {25, 10, 50},
  grace_ticks = {0, 0, 3600}, timeout = {216000, 60, 216000},
}
local budgets = {
  interval = {30, 180}, scans = {8, 48}, attempts = {0, 3}, arrival = {30, 100},
}
local switches = {
  auto = true, notify = false, passive = false, manual = false, return_home = false,
  breach = false,
}
local known = {
  kind = true, target = true, area = true, player_index = true, observer = true,
  profile = true, budget = true, memory = true, roles = true, priorities = true,
  visibility = true, navigation = true, quantity = true, formation = true, personality = true,
}
local priorities = {threat = 20, turret = 95, unit = 75, spawner = 80, structure = 30}

local function apply(o, options)
  for k in pairs(options) do
    if not bounds[k] and switches[k] == nil and not known[k] then return "unknown_option" end
  end
  for k, range in pairs(bounds) do
    local v = options[k]
    if v == nil then v = range[1] end
    if not query.integer(v, range[2], range[3]) then return "invalid_" .. k end
    o[k] = v
  end
  for k, default in pairs(switches) do
    local v = options[k]
    if v == nil then v = default end
    if type(v) ~= "boolean" then return "invalid_" .. k end
    o[k] = v
  end
  if options.quantity ~= nil then
    if not query.integer(options.quantity, 1, 100) then return "invalid_quantity" end
    o.quantity, o.auto = options.quantity, false
  end
  if o.manual and o.replacements == 0 then return "invalid_manual" end
end

local function limits(o, options)
  if options.profile ~= nil then o.profile = options.profile end
  local preset = presets[o.profile]
  if not preset then return "invalid_profile" end
  for k, value in pairs(preset) do o[k] = value end
  if options.budget ~= nil then
    if o.profile ~= "custom" or not query.plain(options.budget) then return "invalid_budget" end
    for k, value in pairs(options.budget) do
      local range = budgets[k]
      if not range or not query.integer(value, range[1], range[2]) then return "invalid_budget" end
      o[k] = value
    end
  end
  if options.memory ~= nil and type(options.memory) ~= "boolean" then return "invalid_memory" end
  o.memory = options.memory
  if o.memory == nil then o.memory = o.profile == "strategic" end
  local formation = options.formation
  if formation ~= nil and formation ~= "column" and formation ~= "front" then
    return "invalid_formation"
  end
  o.formation = options.formation
  o.navigation = options.navigation
  if o.navigation == nil then o.navigation = o.profile == "basic" and "native" or "adaptive" end
  if o.navigation ~= "native" and o.navigation ~= "adaptive" and o.navigation ~= "wide"
    and o.navigation ~= "regional" then return "invalid_navigation" end
end

local function targeting(o, options)
  if options.priorities ~= nil then
    if not query.plain(options.priorities) then return "invalid_priorities" end
    for k, v in pairs(options.priorities) do
      if not priorities[k] or not query.integer(v, 0, 100) then return "invalid_priorities" end
    end
  end
  o.weights = {}
  for k, v in pairs(priorities) do
    o.weights[k] = options.priorities and options.priorities[k] or v
  end
  if not tactics.valid{roles = options.roles, mission = "attack"} then return "invalid_roles" end
  if o.breach and o.kind ~= "area" then return "conflicting_options" end
  if options.personality ~= nil then
    local name = options.personality
    if type(name) ~= "string" or not tactics.style(name) then return "invalid_personality" end
    o.personality = name
    if options.risk == nil then o.risk = tactics.style(name).risk or 0 end
  end
  o.roles = options.roles
  if options.observer ~= nil then
    o.observer = type(options.observer) == "string" and game.forces[options.observer]
    if not o.observer then return "invalid_observer" end
  end
  o.visibility = options.visibility
  if o.visibility == nil then o.visibility = o.observer and "live" or "local" end
  if o.visibility ~= "live" and o.visibility ~= "charted" and o.visibility ~= "local" then
    return "invalid_visibility"
  end
  if (o.visibility == "local") == (o.observer ~= nil) then return "invalid_observer" end
end

function profile.parse(options)
  if not query.plain(options) then return nil, "invalid_objective" end
  local o = {kind = options.kind, profile = "coordinated", events = {}, attempts_used = 0}
  local err = apply(o, options) or limits(o, options) or targeting(o, options)
  if err then return nil, err end
  return o
end

return profile

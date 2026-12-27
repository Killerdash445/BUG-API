local query = require("core.query")
local targets = require("combat.targets")
local policy = require("permissions.policy")
local tactics = require("combat.tactics")
local intel = {}
local distance = query.distance_squared
local floor = math.floor

local types = {}
for _, name in ipairs(targets.types) do types[#types + 1] = name end
for _, name in ipairs{
  "lab", "reactor", "radar", "roboport", "rocket-silo", "spider-unit", "beacon",
  "boiler", "generator", "solar-panel", "accumulator", "agricultural-tower",
} do
  types[#types + 1] = name
end

function intel.visible(o, pos, live)
  local chunk = {floor(pos.x / 32), floor(pos.y / 32)}
  if not o.surface.valid or not o.surface.is_chunk_generated(chunk) then return false end
  local force = o.observer
  if not force then return true end
  if not force.valid or force.get_surface_hidden(o.surface) then return false end
  if live or o.visibility == "live" then return force.is_chunk_visible(o.surface, chunk) end
  return force.is_chunk_charted(o.surface, chunk)
end

local function permitted(o, force)
  return targets.hostile(o.source, force)
    and (not o.observer or targets.hostile(o.observer, force))
end

local function category(entity)
  local kind = targets.categories[entity.type]
  if kind == "production" then return "structure" end
  if entity.type == "spider-unit" then return "unit" end
  if kind then return kind end
  if entity.prototype.is_building then return "structure" end
end

function intel.inside(area, pos, margin)
  local a, b = area.left_top, area.right_bottom
  return pos.x >= a.x - margin and pos.x <= b.x + margin
    and pos.y >= a.y - margin and pos.y <= b.y + margin
end

function intel.valid(o, entity, area, margin)
  if not entity or not entity.valid or entity.surface ~= o.surface then
    return nil, "target_lost"
  end
  local pos = entity.position
  if not intel.visible(o, pos, true) then return nil, "target_hidden" end
  if area and not intel.inside(area, pos, margin or 0) then return nil, "outside_area" end
  if distance(pos, o.origin) > o.max_range ^ 2 then return nil, "out_of_range" end
  if not permitted(o, entity.force) then return nil, "diplomacy_changed" end
  local kind = category(entity)
  if not kind or o.weights[kind] == 0 or not entity.destructible or (entity.health or 0) <= 0
    or storage.swarm.locks[entity.unit_number]
    or policy.protected({policy = policy.get(entity.force)}, entity) then
    return nil, "target_denied"
  end
  return kind
end

local function rectangle(o, box)
  if not query.plain(box) then return "invalid_area" end
  for key in pairs(box) do
    if key ~= "left_top" and key ~= "right_bottom" then return "invalid_area" end
  end
  local a, b = query.position(box.left_top), query.position(box.right_bottom)
  if not a or not b or b.x <= a.x or b.y <= a.y then return "invalid_area" end
  if b.x - a.x > o.max_span or b.y - a.y > o.max_span then return "area_limit" end
  for _, x in ipairs{a.x, b.x} do
    for _, y in ipairs{a.y, b.y} do
      if distance(o.origin, {x = x, y = y}) > o.max_range ^ 2 then return "out_of_range" end
    end
  end
  for x = floor(a.x / 32), floor(b.x / 32) do
    for y = floor(a.y / 32), floor(b.y / 32) do
      if not intel.visible(o, {x = x * 32, y = y * 32}) then return "area_hidden" end
    end
  end
  o.area = {left_top = a, right_bottom = b}
  o.columns, o.rows = math.ceil((b.x - a.x) / 24), math.ceil((b.y - a.y) / 24)
  o.sectors, o.sector, o.passes = o.columns * o.rows, 1, 0
  o.destination = {x = (a.x + b.x) / 2, y = (a.y + b.y) / 2}
end

function intel.sector(o)
  local a, b = o.area.left_top, o.area.right_bottom
  local row, col = floor((o.sector - 1) / o.columns), (o.sector - 1) % o.columns
  if row % 2 == 1 then col = o.columns - 1 - col end
  local w, h = (b.x - a.x) / o.columns, (b.y - a.y) / o.rows
  local x, y = a.x + w * col, a.y + h * row
  return {left_top = {x = x, y = y}, right_bottom = {x = x + w, y = y + h}},
    {x = x + w / 2, y = y + h / 2}
end

function intel.character(o)
  local p = o.player
  if not p.valid or p.force ~= o.team then return nil, "player_denied" end
  if not p.connected then return nil, "disconnected" end
  if not p.character or not p.character.valid then return nil, "character_lost" end
  if p.physical_surface ~= o.surface then return nil, "surface_changed" end
  if targets.hostile(o.source, p.force) then return nil, "diplomacy_changed" end
  if distance(p.physical_position, o.origin) > o.max_range ^ 2 then return nil, "out_of_range" end
  return p.physical_position
end

function intel.resolve(o, spec, options)
  o.source, o.surface, o.origin = spec.force, spec.surface, spec.filter.position
  if o.observer and spec.actor_force and o.observer ~= spec.actor_force then
    return "invalid_observer"
  end
  if o.kind == "priority" then
    local t = options.target
    if type(t) ~= "userdata" and (type(t) ~= "table" or not getmetatable(t))
      or t.object_name ~= "LuaEntity"
      or type(t.valid) ~= "boolean" or not t.valid then return "invalid_target" end
    if options.area ~= nil or options.player_index ~= nil then return "conflicting_options" end
    local kind, reason = intel.valid(o, t)
    if not kind then return reason end
    o.target, o.category, o.destination, o.target_name = t, kind, t.position, t.name
    o.durability, o.target_id, o.target_type = t.health, t.unit_number, t.type
  elseif o.kind == "area" then
    if options.target ~= nil or options.player_index ~= nil then return "conflicting_options" end
    return rectangle(o, options.area)
  elseif o.kind == "escort" then
    if options.target ~= nil or options.area ~= nil then return "conflicting_options" end
    local index = options.player_index
    local player = query.integer(index, 1, 65535) and game.get_player(index)
    if not player or spec.player and spec.player ~= player
      or o.observer and player.force ~= o.observer then return "invalid_player" end
    o.player, o.team = player, player.force
    local position, err = intel.character(o)
    if err then return err end
    o.destination = position
  else
    return "invalid_objective"
  end
end

local function score(o, entity, kind, pos)
  local d = math.sqrt(distance(entity.position, pos))
  local danger = kind == "unit" or kind == "turret"
  local priority = danger and d <= 12 and o.weights.threat or 0
  local style = o.personality and tactics.style(o.personality)
  if style and kind == "unit" then priority = priority + style.intercept end
  local cost = d * (style and style.distance or 1)
  return o.weights[kind] + priority - cost + (entity == o.focus and 12 or 0)
end

function intel.scan(o, center, box, allowed)
  local forces = {}
  for _, f in pairs(game.forces) do
    if permitted(o, f) then forces[#forces + 1] = f end
  end
  if #forces == 0 then return nil, 0, false, 0 end
  local filter = {type = types, force = forces, limit = o.scans + 1}
  if box then filter.area = box else filter.position, filter.radius = center, 18 end
  local matches = o.surface.find_entities_filtered(filter)
  local best, high, threat, found = nil, -math.huge, 0, 0
  for i = 1, math.min(#matches, o.scans) do
    local entity = matches[i]
    local kind = intel.valid(o, entity, box)
    if kind and (o.kind ~= "escort" or kind == "unit" or kind == "turret") then
      threat = threat + (kind == "turret" and 4 or kind == "unit" and 1 or 0)
      found = found + 1
      if not allowed or allowed[entity.name] then
        local value = score(o, entity, kind, center)
        local tie = value == high and (entity.unit_number or 0) < (best.unit_number or 0)
        if value > high or tie then
          best, high = entity, value
        end
      end
    end
  end
  return best, threat, #matches > o.scans, found
end

return intel

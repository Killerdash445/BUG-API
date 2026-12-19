local query = require("core.query")
local copy_table = require("util").table.deepcopy
local policy = require("permissions.policy")
local creatures = require("combat.creatures")
local tactics = require("combat.tactics")
local squads = require("swarm.squads")
local api = {}
local library = {api = api}
local modes = {native = true, adaptive = true, wide = true, regional = true}
local fields = {navigation = true, squad = true, tactics = true, species = true, retries = true}
local failure = query.failure

local function named(name)
  return type(name) == "string" and #name <= 64 and name:match("^[%w_%.%-]+$")
end

local function catalog(owner)
  if policy.owner(owner) then
    return storage.catalogs[owner] or {species = {}, behaviours = {}}
  end
end

local function store(owner, bucket, name, value)
  local c = catalog(owner)
  if not c then return failure("invalid_owner") end
  if not named(name) then return failure("invalid_name") end
  if value and not c[bucket][name] and table_size(c[bucket]) >= 32 then
    return failure("catalog_limit")
  end
  c[bucket][name] = value or nil
  storage.catalogs[owner] = next(c.species) and c or next(c.behaviours) and c or nil
  return {ok = true}
end

function api.register_species(owner, name, members)
  if members ~= false then
    if not query.plain(members) or not next(members) then return failure("invalid_species") end
    local count = 0
    for unit, traits in pairs(members) do
      count = count + 1
      if count > 16 or not creatures.classify(unit, traits).ok or not query.plain(traits)
        or traits.species then
        return failure("invalid_species")
      end
    end
  end
  return store(owner, "species", name, members)
end

function api.get_species(owner, name)
  local c = catalog(owner)
  if not c then return failure("invalid_owner") end
  local members = named(name) and c.species[name]
  if not members then return failure("unknown_species") end
  local result = {}
  for unit, traits in pairs(members) do
    local entry = creatures.classify(unit, traits)
    if not entry.ok then return failure("species_unavailable") end
    entry.species = name
    result[unit] = entry
  end
  return {ok = true, members = result}
end

local function valid(profile)
  if not query.plain(profile) or not next(profile) then return false end
  for field in pairs(profile) do
    if not fields[field] then return false end
  end
  return (profile.navigation == nil or modes[profile.navigation])
    and (profile.retries == nil or query.integer(profile.retries, 0, 3))
    and (profile.squad == nil or squads.validate(profile.squad)
      and (not profile.navigation or profile.navigation == "native"))
    and (profile.tactics == nil or tactics.valid(profile.tactics))
    and (profile.species == nil or named(profile.species))
end

function api.register_behaviour(owner, name, profile)
  if profile ~= false then
    if not valid(profile) then return failure("invalid_behaviour") end
    if profile.species then
      local result = api.get_species(owner, profile.species)
      if not result.ok then return result end
    end
  end
  return store(owner, "behaviours", name, profile)
end

function api.get_behaviour(owner, name)
  local c = catalog(owner)
  if not c then return failure("invalid_owner") end
  local profile = named(name) and c.behaviours[name]
  if not profile then return failure("unknown_behaviour") end
  if not valid(profile) then return failure("behaviour_unavailable") end
  return {ok = true, profile = profile}
end

function library.resolve(job, name)
  local result = api.get_behaviour(job.spec.owner, name)
  if not result.ok then return nil, result.error end
  local profile = result.profile
  if not profile.species then return profile end
  local species = api.get_species(job.spec.owner, profile.species)
  if not species.ok then return nil, species.error end
  for _, member in ipairs(job.members) do
    if not species.members[member.name] then return nil, "species_mismatch" end
  end
  if not profile.tactics then return profile end
  local copy = copy_table(profile)
  local roles = copy.tactics.roles or {}
  for unit, traits in pairs(species.members) do
    roles[unit] = roles[unit] or traits.role
  end
  copy.tactics.roles = roles
  return copy
end

function library.apply(profile, entry, index)
  if not query.plain(entry) then return entry end
  local result = {}
  for key, value in pairs(entry) do result[key] = value end
  for _, key in ipairs{"navigation", "retries"} do
    if result[key] == nil then result[key] = profile[key] end
  end
  if index == 1 and result.squad == nil then result.squad = profile.squad end
  if entry.action == "attack_area" and result.tactics == nil then
    result.tactics = profile.tactics
  end
  return result
end

function library.configure()
  storage.catalogs = storage.catalogs or {}
  for owner in pairs(storage.catalogs) do
    if not policy.owner(owner) then storage.catalogs[owner] = nil end
  end
end

return library

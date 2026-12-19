local registry = require("core.registry")
local api = require("interfaces.units")
local operations = require("core.operations")
local policy = require("permissions.policy")
local profiles = require("colonies.profiles")
local library = require("behaviour.library")
local events = require("behaviour.events")
local memory = require("intelligence.memory")
local status = require("diagnostics.status")

local function init()
  registry.init()
  library.configure()
  events.bind()
  memory.bind()
  profiles.configure()
  operations.configure()
end

script.on_init(init)
script.on_configuration_changed(init)
script.on_load(function()
  registry.bind()
  operations.bind()
  profiles.bind()
  events.bind()
  memory.bind()
end)

for _, module in ipairs{operations, policy, profiles, library, status} do
  for name, method in pairs(module.api) do
    api[name] = method
  end
end

remote.add_interface("bug-api", api)

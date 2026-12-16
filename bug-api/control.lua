local registry = require("registry")
local api = require("units")
local operations = require("operations")
local policy = require("policy")
local profiles = require("profiles")

local function init()
  registry.init()
  profiles.configure()
  operations.configure()
end

script.on_init(init)
script.on_configuration_changed(init)
script.on_load(function()
  registry.bind()
  operations.bind()
  profiles.bind()
end)

for _, module in ipairs{operations, policy, profiles} do
  for name, method in pairs(module.api) do
    api[name] = method
  end
end

remote.add_interface("bug-api", api)

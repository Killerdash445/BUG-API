local registry = require("registry")
local api = require("units")

script.on_init(registry.init)
script.on_configuration_changed(registry.init)
script.on_load(registry.bind)

remote.add_interface("bug-api", api)

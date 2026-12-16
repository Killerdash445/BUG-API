<p align="center">
  <img src="bug-api/thumbnail.png" width="200" alt="Bug API logo">
</p>

# Bug API

**0.1.0 · Private development build · Factorio 2.1.25 · [MIT](LICENSE)**

Find bugs near a position, count a team's population and look up individual units
after a save and restart. Bug API works independently of Bug Manager. It leaves unit
orders, teams, diplomacy and map visibility alone. Movement and swarm control are planned.

## Try it from another mod

Add `"bug-api >= 0.1.0"` to your mod's dependencies. For an optional integration use
`"? bug-api >= 0.1.0"` and check for the interface before calling it. Run queries in a
runtime event after initialisation. Use neither the data stage nor `on_load` for queries.

```lua
local function nearby_biters(player)
  local api = remote.interfaces["bug-api"]
  if not api or not api.find_units then
    return nil, "api_unavailable"
  end

  local result = remote.call("bug-api", "find_units", {
    surface = player.surface.name,
    force = "enemy",
    position = player.position,
    radius = 32,
    names = {"small-biter", "medium-biter"},
    limit = 20,
  })
  if not result.ok then
    return nil, result.error
  end
  return result.units, nil, result.truncated
end
```

## Remote interface

Call `remote.call("bug-api", method, ...)`. Success returns a table with `ok = true`.
Invalid requests return `{ok = false, error = "code"}`.

| Method | Result |
| --- | --- |
| `get_capabilities()` | Version, supported features and query limits. |
| `find_units(query)` | An array of unit snapshots in `units` and a `truncated` flag. Returned IDs become available for lookup. |
| `count_units(query)` | A live `count`. Omit both position and radius to count across one surface. |
| `get_unit(id)` | A fresh snapshot in `unit` for an ID returned by a search, or `unit_not_found` if unknown or removed. |

**Filters.** Supply exact `surface` and `force` names. Local queries require
`position = {x = ..., y = ...}` and a `radius` of 0.01–256 tiles. The default filter
includes the eight standard biter and spitter types. Override it with `names`, an
array of 1–64 existing unit prototype names, including modded ones.

**Search limits.** Only searches accept `limit` (1–256, default 64). The engine
selects the matches, then Bug API sorts the returned subset by ID. For a truncated
result, narrow the area or filter by type. These results have no nearest-first guarantee.

**Snapshots.** Each contains `id` (Factorio unit number), `name`, `force`, `surface`,
`position` and `activity`. Activity can be `grouped`, `distracted`, `commanded`, `idle`
or `unknown`. Idle describes the current command state and grants no control over a unit.
Recheck before acting. Your mod must enforce its own player permissions and visibility.

**Errors.** Check for `invalid_query`, `unknown_option`, `invalid_surface`, `invalid_force`,
`invalid_position`, `invalid_radius`, `invalid_names`, `invalid_limit`, `invalid_id` or
`unit_not_found`.

**Cost.** Searches use Factorio's native filters on demand. Counts skip registration.
Avoid polling surface-wide counts every tick. Only returned units are remembered.
Cleanup checks at most 64 records every 30 ticks and stops when the registry is empty.

## Planned feature · Interplanetary transport

An optional Space Age integration would let other mods send bugs between planets without requiring Bug Manager. This feature is still in the design stage.

1. **Pack** eligible bugs into a cargo item with a unique shipment ID. Record each bug's type, team and health.
2. **Transport** the shipment by rocket to a space platform, then drop it to the destination planet by cargo pod.
3. **Release** the bugs when the calling mod requests it. If there isn't enough room, keep the shipment packed so the mod can retry.

Developers would choose which bugs can travel, set shipment limits and check delivery status. Each shipment must survive save and reload and allow only one successful release. Installing Bug API alone would never move bugs or require Space Age.

## Reuse and credit

I'm building Bug API for Bug Manager and the wider Factorio modding community. You're welcome to use it independently, adapt the code or publish a fork without asking me first.

**Copying or bundling code?** Keep the copyright and permission notices with all copies or substantial portions of Bug API. The easiest way is to include the [MIT licence file](LICENSE).

**Using Bug API as a dependency?** A credit in your README or Mod Portal description is optional and helps other modders find the API.

> Built with [Bug API](https://github.com/Killerdash445/BUG-API), created by **Killerdash117**.

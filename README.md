<h1 align="center">
  <img src="docs/images/bug-api-banner.png" width="100%" alt="Bug API">
</h1>

<p align="center">
  <strong>Find bugs and coordinate swarm reservations across Factorio mods.</strong><br>
  Search by team and surface, select individual units or queue a request for the next available swarm.
</p>

<p align="center">
  <a href="bug-api/info.json">Development build <strong>0.2.0</strong></a>
  &nbsp;·&nbsp; Factorio <strong>2.1.25</strong>
  &nbsp;·&nbsp; <a href="LICENSE">MIT licence</a>
  &nbsp;·&nbsp; <a href="bug-api/changelog.txt">Changelog</a>
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#unit-queries">Unit queries</a> ·
  <a href="#reserve-a-swarm">Reservations</a> ·
  <a href="#operation-lifecycle">Operation lifecycle</a> ·
  <a href="#limits-and-errors">Limits and errors</a>
</p>

Bug API is a standalone Lua library. It requires base Factorio only. Bug Manager and
Space Age are optional for developers building on top of it. Installing the library
alone leaves gameplay unchanged.

> [!IMPORTANT]
> A reservation tells cooperating mods which bugs are already claimed. The bugs
> remain under Factorio's control. This build issues no movement or combat orders.

## Quick start

Add `"bug-api >= 0.2.0"` to your mod's dependencies. For optional use, declare
`"? bug-api >= 0.2.0"` and check the interface before calling it. Run these examples
in a runtime event after initialisation. Avoid the data stage and `on_load`.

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

## Unit queries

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
`position`, `reserved` and `activity`. Activity can be `grouped`, `distracted`, `commanded`, `idle`
or `unknown`. Idle describes the current command state and grants no control over a unit.
Recheck before acting. Your mod must enforce its own player permissions and visibility.

**Errors.** Check for `invalid_query`, `unknown_option`, `invalid_surface`, `invalid_force`,
`invalid_position`, `invalid_radius`, `invalid_names`, `invalid_limit`, `invalid_id` or
`unit_not_found`.

**Cost.** Searches use Factorio's native filters on demand. Counts skip registration.
Avoid polling surface-wide counts every tick. Searches and successful reservations remember unit IDs.
Cleanup checks at most 64 records every 30 ticks and stops when the registry is empty.

## Reserve a swarm

Ask for two to six small biters near a point and leave at least two eligible
units free. Save the returned operation ID in your own mod's storage.

```lua
local function reserve_near(surface, force, position)
  local api = remote.interfaces["bug-api"]
  if not api or not api.reserve_swarm then
    return nil, "api_unavailable"
  end

  local request = {
    owner = script.mod_name,
    surface = surface.name,
    force = force.name,
    position = position, -- {x = ..., y = ...}
    radius = 48,
    names = {"small-biter"},
    min_units = 2,
    max_units = 6,
    leave = 2,
    ttl = 1800,
  }
  local result = remote.call("bug-api", "reserve_swarm", request)
  if not result.ok then
    return nil, result.error
  end
  return result.operation.id
end
```

**Already picked the bugs?** For an exact selection, replace the area and size options
with `ids`. Pass 1–100 unique IDs previously registered by a search or reservation.
The entire selection must be available on the requested team and surface.

```lua
local function reserve_selected(surface, force, ids)
  return remote.call("bug-api", "reserve_swarm", {
    owner = script.mod_name, surface = surface.name, force = force.name, ids = ids,
  })
end
```

| Request field | Behaviour |
| --- | --- |
| `owner` | Use `script.mod_name` for every call. The name must belong to an active integration. |
| `force`, `surface` | Required names, even with exact IDs. |
| `position`, `radius`, `names` | Same as unit queries. Area selection checks at most 256 matches, sorted within that sample by distance then ID. Check `truncated`. |
| `min_units`, `max_units`, `leave` | Area defaults are 1, 10 and 0. Maximum size is 100. Minimum plus leave must fit the sample. |
| `ttl` | Lifetime in ticks, including time queued or suspended. Defaults to 1,800 (30 seconds at 60 UPS). Range 1–216,000. |
| `priority` | Integer 0–9. Higher wins among equally recent queue attempts. Default 0. |
| `allow_wander` | Defaults to false. Opt in to accept the standard solo wander pattern. Scripts can issue the same pattern. |

Grouped, distracted, inactive or already reserved units are excluded. Factorio may
give a previously idle unit a wander command within a few ticks. With the default
settings, that ends its reservation. Check the current operation before relying on it.

## Operation lifecycle

| Call | What it does |
| --- | --- |
| `preview_swarm(request)` | Returns `eligible`, proposed `unit_ids` and `truncated` without registering or reserving bugs. |
| `reserve_swarm(request)` | Reserves immediately or returns an error. |
| `queue_swarm(request)` | Waits for availability. A successful call starts in `queued`. |
| `get_operation(owner, id)` | Checks current eligibility and returns the active or recently finished record. |
| `list_operations(owner)` | Returns active `operations` in ID order. |
| `suspend_operation(owner, id)` | Releases all members while retaining the request and deadline. |
| `resume_operation(owner, id)` | Queues a fresh attempt. Area requests may select different members. |
| `complete_operation(owner, id)` | Marks a reserved operation complete and releases the bugs. |
| `cancel_operation(owner, id)` | Ends any active request and releases its bugs. |
| `get_status()` | Returns tick, counts by state, reserved and tracked unit totals and history size. |

A successful single-operation call returns `result.operation`. Read its `id`, `state`,
`unit_ids`, `count`, `created` and `expires`. Only `reserved` holds bugs. The other active
states are `queued` and `suspended`. Finished records have a `finished` tick, final state
(`completed`, `cancelled`, `expired` or `failed`) and, where applicable, a `reason`.
Historical IDs refer to the former selection.

## Limits and errors

- The save holds up to 64 active operations and the last 64 finished records across
  all integrations. Up to four queue attempts run every ten ticks. The oldest attempt
  goes first, then priority, then operation ID. Immediate requests bypass the queue.
- A lost, reassigned or newly busy member releases the whole reservation. Background
  checks are staggered over ten ticks. A missing integration, force, surface or
  prototype can also end a request. Upgrading from 0.1.0 preserves registered IDs.
- Additional request errors include `invalid_owner`, `invalid_ids`, `conflicting_options`,
  `invalid_size`, `invalid_leave`, `invalid_priority`, `invalid_ttl` and `invalid_allow_wander`.
- For `insufficient_units`, reduce the minimum or queue a request. For `operation_limit`,
  finish existing work first. Check state before retrying `operation_not_found`,
  `operation_ended`, `not_reserved` or `not_suspended`.
- Reasons include `unit_removed`, `unit_busy`, `scope_changed`, `unit_not_found`, `timeout`,
  `owner_removed`, `force_removed`, `surface_removed` and `prototype_removed`.

**Ownership is cooperative.** The caller supplies its mod name. Bug API checks it
against active mods but cannot authenticate the caller from that string. Enforce
permissions and map visibility in the mod that handles player input.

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

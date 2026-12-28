<h1 align="center">
  <img src="docs/images/bug-api-header.png" width="100%" alt="Bug API">
</h1>

<p align="center">
  <strong>Build swarm behaviour into your Factorio mod.</strong><br>
  Find eligible units, reserve a squad, schedule orders and track the outcome through one Lua interface.
</p>

<p align="center">
  <a href="bug-api/info.json"><strong>Bug API 3.0.1</strong></a> ·
  Interface <strong>v1</strong> · Factorio <strong>2.1.25+</strong> (2.1 series) ·
  <a href="LICENSE">MIT</a>
</p>

<p align="center">
  <strong><a href="https://mods.factorio.com/mod/bug-api">Mod Portal</a></strong> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#objectives">Objectives</a> ·
  <a href="#reference">API reference</a> ·
  <a href="#operation-lifecycle">Operation lifecycle</a> ·
  <a href="#limits-and-errors">Limits and errors</a> ·
  <a href="bug-api/changelog.txt">Changelog</a>
</p>

**Installing for a modpack?** Match the Bug API version on the server and every client.
Only base Factorio is required. Space Age is optional. The library adds no buttons or commands and
leaves gameplay unchanged until another mod calls it. For player controls, see [Bug Manager](https://github.com/Killerdash445/Bug-Manager).

> [!IMPORTANT]
> **Bug API 3.0.1 still uses interface version 1.** Call `remote.call("bug-api", method, ...)` at runtime.
> Check `result.ok` before reading the payload. An accepted order can still fail before departure.
> Keep its operation ID and [check the final state](#operation-lifecycle).

## Quick start

Add one entry to the `dependencies` array in your mod's `info.json`.
Choose a version that provides every feature you depend on.

| Integration | Dependency entry |
| --- | --- |
| Require the full interface described here | `"bug-api >= 3.0.0"` |
| Offer optional 3.0.0 integration | `"? bug-api >= 3.0.0"` |
| Use the original query interface only | `"bug-api >= 1.0.0"` |

### Find nearby biters

Call this helper from a runtime event after initialisation. Avoid the data stage and `on_load`.
It searches within 32 tiles of a player and leaves all units under their current orders.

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

Use `local units, err, truncated = nearby_biters(player)` with a valid player. An empty array is a successful search with no matches.
A true third return value means the sample was cut short. Narrow the area or filter by prototype.
The helper returns `nil` and an error code if the interface or query is unavailable.

### Send your first squad

| Step | Call | What to keep |
| --- | --- | --- |
| 1 · Check access | [`get_capabilities(1)`](#compatibility) | Verify the contract, required methods and feature flags. |
| 2 · Estimate | [`preview_swarm(request)`](#reserve-a-swarm) | Review `eligible`, `unit_ids` and `truncated`. Nothing is reserved yet. |
| 3 · Reserve | [`reserve_swarm(request)`](#reserve-a-swarm) | Save `result.operation.id` in your mod's `storage`. |
| 4 · Plan | [`preview_orders(owner, id, plan, start)`](#advanced-orders) | Check the steps and first approach. Release unused reservations. |
| 5 · Dispatch | [`issue_orders(owner, id, plan, start)`](#advanced-orders) | Inspect the scheduled start and actual departure separately. |
| 6 · Resolve | [`get_operation(owner, id)`](#operation-lifecycle) | Read `state`, `reason` and any `orders.failure`. Save outcomes you need to keep. |

For a single destination, use [`preview_move` and `move_swarm`](#move-a-swarm).
Use `cancel_operation(owner, id)` if the player abandons the request.

> [!WARNING]
> **Your mod controls player access.** Use `script.mod_name` as `owner` and the actual event's `player_index`.
> Bind operation IDs to their callers. Recheck permissions, team, surface and visibility before acting.
> Bug API checks that an owner name is active. It cannot authenticate a caller from that string.

## Reference

| Task | Documentation |
| --- | --- |
| Dispatch an objective | [Target, area and escort](#objectives) · [Decision profiles](#objective-options) |
| Discover units | [Queries and snapshots](#unit-queries) · [Creature classification](#creature-classification) |
| Manage ownership | [Reservations](#reserve-a-swarm) · [Split and merge](#manage-a-swarm) · [Losses and reinforcements](#losses-and-reinforcements) |
| Plan movement | [Simple movement](#move-a-swarm) · [Obstacles](#how-swarms-handle-obstacles) · [Multi-step orders](#advanced-orders) |
| Coordinate groups | [Squad departures](#squad-departures) · [Navigation profiles](#navigation-profiles) · [Regional memory](#regional-memory) |
| Direct combat | [Tactics and targeting](#tactical-combat) · [Moving guard points](#moving-guard-points) |
| Extend behaviour | [Species and profiles](#developer-profiles-and-events) · [Events](#operation-events) |
| Manage a colony | [Team policies](#team-policies) · [Evolution](#evolution) · [Expansion](#expansion) |
| Operate a server | [Compatibility](#compatibility) · [Diagnostics](#integration-diagnostics) · [Limits and errors](#limits-and-errors) · [Upgrades](#upgrades-and-recovery) |

## Compatibility

The public entry point is `remote.interfaces["bug-api"]`. Internal Lua modules moved in 2.0.0.
Use the remote interface so your integration can survive changes to the source layout.

1. Check that the interface and `get_capabilities` exist. For an optional dependency, disable only the affected feature if either is missing.
2. Call `remote.call("bug-api", "get_capabilities", 1)`. Require `ok == true` and `api_version == 1`.
3. Check both `features[method]` and the remote method before optional calls. Inspect flags on the capability response for options within a method.
4. Repeat the checks after a configuration change. Pause dependent work if the contract is unavailable.

<details>
<summary><strong>Feature flags and minimum versions · 1.3.1 to 3.0.0</strong></summary>

| Capability | Check | Available from |
| --- | --- | --- |
| Detach busy or lost members on eligible orders | `release_stragglers` | 1.3.1 |
| Adaptive deadlines and motion samples | `adaptive_travel`, `movement_diagnostics` | 1.4.0 |
| Local detours | `navigation_modes.adaptive` or `navigation_modes.wide` | 1.5.0 |
| Longer crossings | `navigation_modes.regional` | 1.6.0 |
| Staggered departures | `squad_departure` | 1.7.0 |
| Tactical target selection | `tactical_combat` | 1.8.0 |
| Species, notifications and route memory | `features.register_species`, `operation_event`, `regional_memory` | 1.9.0 |
| Per-mod counters | `features.get_diagnostics` | 2.0.0 |
| Objectives | `objectives[kind]`, `features.preview_objective`, `features.start_objective`, `features.hold_escort` | 3.0.0 |
| Combat styles and visible previews | `objective_combat`, `recruitment_breakdown`, `visible_previews` | 3.0.0 |

</details>

`version` identifies the mod build. `api_version` identifies the contract. Since 1.4.0,
`get_capabilities()` and `get_capabilities(1)` both select contract 1 and report
`supported_api_versions = {1}`. Other requests return `unsupported_api_version`.
Earlier 1.x versions ignore the argument. Private builds before 1.0 do not advertise a contract.

**Response format** · Successful calls return a table with `ok = true`.
Rejected requests return `{ok = false, error = "code"}` and may identify an entry or step.
Use tiles for distances and game ticks for time. At 60 UPS, 3,600 ticks equal one minute.

## Objectives

**Give the swarm a goal.** Choose one enemy, a rectangle or a player. Bug API selects recruits,
checks the approach and manages the assignment. Use [advanced orders](#advanced-orders) when
you want exact waypoints, timed holds or a patrol instead.

| `options.kind` | Required selection | When the job ends |
| --- | --- | --- |
| `priority` | `target` is a visible hostile LuaEntity | An observed target death completes the job. Removal without a death event gives `target_lost`. |
| `area` | `area = {left_top = {x=0,y=0}, right_bottom = {x=20,y=20}}` | A complete clear sweep followed by another clear sweep after `clear_ticks`. Newly detected enemies reset the timer. |
| `escort` | `player_index` of an allied player | Cancel to dismiss or recall to send survivors home. The escort follows the physical character during remote view. |

### Preview and dispatch

Call `preview_objective(request, options)` to review a plan. Call `start_objective(request, options)`
to commit it. Use a [radius request](#reserve-a-swarm). Exact IDs are unsupported here. Pass an observer
force name for player orders and verify the player's permissions, team and camera access before
each call. This helper takes an already authorised request and a selection supplied by your mod.
Call it first with `confirmed = false`, then again with the current inputs after confirmation.

```lua
local function direct_swarm(request, options, confirmed)
  local caps = remote.call("bug-api", "get_capabilities", 1)
  local method = confirmed and "start_objective" or "preview_objective"
  if not caps.ok or not caps.objectives or not caps.objectives[options.kind]
    or not caps.features[method] or not remote.interfaces["bug-api"][method] then
    return nil, "unsupported_objective"
  end
  local result = remote.call("bug-api", method, request, options)
  if not result.ok then return nil, result.error, result.breakdown end
  if confirmed then return result.operation end
  return result
end
```

- **Preview** returns `count`, proposed `unit_ids`, `truncated`, `movement` and `objective`.
  Nothing is reserved. Estimated threats, travel distance and staging points can change.
- **Start** returns an operation. Save its `id`, then read `get_operation(script.mod_name, id)`.
  Dispatch rechecks availability. A busy scheduler can reject a valid request with `movement_limit`.
- **Monitor** using `operation.objective`. Inspect `status`, `reason`, `destination`, `staging`,
  `sector`, `sectors`, `retries`, `waits`, `limited` and up to six recent `events`. An event has
  `phase`, `tick` and an optional reason. Only the final operation state establishes the outcome.
- **Control** using `hold_escort(owner, id, true)` to hold or `false` to resume.
  The existing recall, cancellation, replacement, history and [notification](#operation-events)
  interfaces also apply.

### Recruitment and visibility

`preview_swarm(request, visible_to)` optionally limits a radius preview to a named force's
live coverage. Omit the second argument for the original behaviour. Read `breakdown` on a
radius preview and `objective.recruitment` on an objective. A sample covers up to 256 matches.
`nearby` counts observable candidates, `eligible` excludes busy or protected units, and
`available` subtracts `defenders`. Apply `limit` separately. Zero exclusions may be absent.
Look for `assigned`, `protected`, `grouped`, `distracted`, `commanded`, `wandering`, `inactive`
and, on objectives, `incompatible`. A truncated sample cannot establish a population total.

`observer` selects the receiving force. The default is `visibility = "live"` with an observer.
Use `"charted"` to plan across known terrain. Recruitment, combat targets and sector clearance
still require live visibility. Without an observer the API uses bounded local queries.
Keep those calls for trusted automation. A hostile target must be attackable by the source
and hostile to the observer. Diplomacy changes, protected units and lost vision can stop a job.

### Objective options

Distances use tiles. Times use ticks. An earlier request TTL still takes precedence over the
objective timeout. Automatic sizing estimates a group from distance, durability, visible
threats and area size, subject to the available pool and request limits.

| Option | Default | Accepted values and effect |
| --- | --- | --- |
| `quantity`, `auto` | automatic | An explicit count must be within the request limits and fully available. With `auto=false`, recruit up to the request maximum. |
| `profile` | `coordinated` | Select a decision budget below. |
| `navigation`, `formation` | adaptive except Basic | `native`, `adaptive`, `wide` or `regional`. Optional `column` or `front` changes squad departures. |
| `squad_size`, `memory` | 25, Strategic only | Preferred size 10–50. For larger non-Basic departures the API can use staggered native squads. Set memory explicitly to override the profile. |
| `retries`, `stall_ticks` | 2, 240 | 0–3 retries per leg. Check for stalled travel after 60–3,600 ticks. |
| `timeout`, `max_range` | 216000, 1024 | 60–216,000 ticks. 1–1,000,000 tiles from recruitment, including area corners. |
| `priorities` | threat 20, turret 95, unit 75, spawner 80, structure 30 | Set each weight from 0–100. Zero excludes a category. `threat` adds a bonus for nearby threats. |
| `max_span`, `pursuit`, `clear_ticks` | 96, 0, 120 | Area side 2–256, pursuit margin 0–32, clear interval 30–3,600. Sectors are at most 24 tiles per side. |
| `personality`, `roles`, `breach` | unset, unset, false | [Combat styles and roles](#tactical-combat) influence scoring, escort pursuit and staging. Only Area can breach a visible hostile wall blocking a target inside the selection, with structures permitted. |
| `follow`, `passive`, `grace_ticks` | 8, false, 0 | Follow gap 4–24. Cars and large groups need room. Passive escorts skip threat searches. Wait 0–3,600 ticks after disconnect, death or a surface change. Changing force ends the escort. |
| `replacements`, `manual`, `refill_interval` | 0, false, 180 | Budget 0–100 capped by the starting count. Manual requests require a budget. Search interval 60–3,600. |
| `retreat`, `risk` | 0, style default | Withdraw below 0–100% strength or above 0–20 threat points per bug in assaults. Zero disables that threshold. |
| `return_home`, `notify` | false, false | Walk back on success or opt into operation events. A timeout or cancellation releases surviving members in place. |

| Profile | Interval | Targets per scan | Alternate approaches | Arrival threshold |
| --- | ---: | ---: | ---: | ---: |
| `basic` | 120 | 12 | 0 | 60% |
| `coordinated` | 90 | 24 | 1 | 65% |
| `tactical` | 60 | 36 | 2 | 70% |
| `strategic` | 45 | 48 | 3 | 75% |
| `custom` | 60 | 32 | 2 | 70% |

Only Custom accepts `budget = {interval=60, scans=32, attempts=2, arrival=70}`.
Ranges are 30–180, 8–48, 0–3 and 30–100 respectively. Above 32 active operations optional
scans slow by 30 ticks. At most three objective scans are scheduled per tick. Approach probes
share a limit of one new path request per tick and four outstanding requests.

**Failure handling.** A truncated scan with no eligible target reports `scan_limit`.
If coverage disappears, expect `area_hidden` or `target_hidden`. A blocked approach can
end with `blocked_destination`, `stalled` or `engagement_stalled`. Never assume every modded
weapon can hit every target. Factorio handles individual movement, collision and weapons.

## Operation lifecycle

| State | Holds units? | Next action |
| --- | --- | --- |
| `queued` | No | Wait for recruitment or cancel the request. |
| `reserved` | Yes | Inspect the roster, configure resilience or choose a mission. |
| `scheduled` | Yes | Wait for departure or withdraw the plan to keep the reservation. |
| `moving` | Yes | Track the leg, holding period or combat phase. Recall or cancel when appropriate. |
| `suspended` | No | Resume to queue another attempt within the original deadline. |
| `completed`, `cancelled`, `expired`, `merged`, `failed` | No | Read the final record. Historical IDs identify the former roster. |

A successful single-operation call returns `result.operation`. Store its `id` and inspect `state`,
`unit_ids`, `count`, `created` and `expires`. Finished records include `finished` and may include a `reason`.
A successful return can count as `completed` even after a failed approach. Inspect [the mission record](#read-order-progress) before awarding success.

<details>
<summary><strong>Lifecycle methods · preview, queue, suspend, resume, complete and cancel</strong></summary>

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

</details>

The save retains the last **64 finished records shared across all mods**. Record results in your own
storage if your players need a longer history. Use [events](#operation-events) to reduce polling.

## Unit queries

| Method | Result |
| --- | --- |
| `get_capabilities()` or `get_capabilities(1)` | Mod and contract versions, supported features, query bounds and operation limits including `limits.max_profiles`. |
| `find_units(query)` | An array of unit snapshots in `units` and a `truncated` flag. Returned IDs become available for lookup. |
| `count_units(query)` | A live `count`. Omit both position and radius to count across one surface. |
| `get_unit(id)` | A fresh snapshot in `unit` for an ID returned by a search, or `unit_not_found` if unknown or removed. |

| Input | Rules |
| --- | --- |
| `surface`, `force` | Exact names. Both are required. |
| `position`, `radius` | Local searches need `{x = ..., y = ...}` and a radius of 0.01–256 tiles. Omit both only for a surface-wide count. |
| `names` | Defaults to the eight vanilla biter and spitter types. Override with 1–64 existing unit prototype names, including modded units. |
| `limit` | `find_units` only. Range 1–256, default 64. |

**Ordering** · Factorio chooses the sample. Bug API sorts that subset by ID. A truncated sample may omit closer units.

**Snapshots** · Each entry has `id` (unit number), `name`, `force`, `surface`, `position`, `reserved` and
`activity`. Activity can be `grouped`, `distracted`, `commanded`, `idle` or `unknown`. Idle only describes
the current command. Check eligibility again before acting.

**Cost** · Counts skip registration. Avoid surface-wide counts every tick. Searches and successful
reservations register IDs. Cleanup checks at most 64 records every 30 ticks and stops when the registry empties.

**Errors.** Check for `invalid_query`, `unknown_option`, `invalid_surface`, `invalid_force`,
`invalid_position`, `invalid_radius`, `invalid_names`, `invalid_limit`, `invalid_id` or
`unit_not_found`.

### Creature classification

Check `features.classify_unit` before calling `classify_unit(name, overrides?)`. It reads one unit
prototype and returns `name`, base `health`, `speed`, `weapon` type where present, `minimum` and `range`
in tiles. Overrides change the labels for this call only. They grant no movement or weapon abilities.

<details>
<summary><strong>Classification fields and automatic defaults</strong></summary>

| Field | Accepted values |
| --- | --- |
| `role` | frontline, ranged, tank, flanker, scout, guard, siege, reserve, support, commander |
| `kind` | biological, mechanical, hybrid, unknown |
| `movement` | flying, ground, amphibious, special, unknown |
| `species` | 1–64 letters, digits, dots, underscores or hyphens. Defaults to prototype name. |
| `size` | small, medium, large, massive |
| `defence` | light, armoured, resistant |
| `intelligence` | instinctive, coordinated, tactical |
| `behaviour` | passive, territorial, aggressive, protective |

Unarmed units default to reserve. Armed units default to aggressive and use ranged above three tiles,
otherwise frontline. Target masks supply biological, mechanical and movement hints. Ground collision
layers provide a fallback. Size uses the longest collision box side, with thresholds of 0.5, 1 and 2 tiles.
Positive resistance suggests armour. A resistance of 50% or higher in any damage type suggests resistant.

An unknown name or non-unit returns `invalid_unit`. Invalid labels and unexpected fields return `invalid_classification`.

</details>

## Reserve a swarm

Use `preview_swarm(request)` for a live estimate. Then choose `reserve_swarm` for an immediate decision or
`queue_swarm` to wait. A reservation protects units from competing Bug API requests. It leaves their existing commands alone.

The helper below reserves two to six small biters within 48 tiles and leaves two eligible locals free.
Pass surface and force objects to this helper. The request itself uses their names.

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

| Request field | Behaviour |
| --- | --- |
| `owner` | Use `script.mod_name` for every call. The name must belong to an active integration. |
| `force`, `surface` | Required names, even with exact IDs. |
| `position`, `radius`, `names` | Same as unit queries. Area selection checks at most 256 matches, sorted within that sample by distance then ID. Check `truncated`. |
| `min_units`, `max_units`, `leave` | Area defaults are 1, 10 and 0. Maximum size is 100. Minimum plus leave must fit the sample. |
| `ttl` | Lifetime in ticks, including time queued or suspended. Defaults to 1,800 (30 seconds at 60 UPS). Range 1–216,000. |
| `priority` | Integer 0–9. Higher wins among equally recent queue attempts. Default 0. |
| `player_index` | Pass the initiating player's event index when using a managed team's player grants. |
| `single_wander` | With `allow_wander`, also accept a compound command containing exactly one matching wander. Defaults to false. |
| `allow_wander` | Defaults to false. Opt in to accept the standard solo wander pattern. Scripts can issue the same pattern. |

**Availability can change.** Grouped, distracted, inactive and already reserved units are excluded.
Factorio can give an idle unit a wander command within a few ticks. By default, that ends its reservation.
Allow wanderers only if the calling mod accepts that a script could issue the same pattern.

<details>
<summary><strong>Reserve exact IDs</strong> · select up to 100 known units</summary>

Replace the area and size fields with `ids`. Pass 1–100 unique IDs previously registered by a search
or reservation. The entire selection must be available on the requested team and surface.

```lua
local function reserve_selected(surface, force, ids)
  return remote.call("bug-api", "reserve_swarm", {
    owner = script.mod_name, surface = surface.name, force = force.name, ids = ids,
  })
end
```

</details>

## Manage a swarm

Inspect or configure a reserved, scheduled or moving swarm with its operation ID.
Split and merge **before scheduling**. The [squad departure](#squad-departures) option keeps a moving formation under one operation.

| Call | Result |
| --- | --- |
| `get_swarm(owner, id)` | Returns `operation` and a live `swarm` with mean position `center`, outermost distance `radius`, `farthest_id` and `counts` by prototype. |
| `split_swarm(owner, id, selection)` | Returns the remaining `operation` and a new `child`. Select specific member IDs or a number of bugs to separate. |
| `merge_swarms(owner, id, donor_id, max_distance)` | Transfers the donor's members into `operation`. Optionally limit centre distance to 0–256 tiles. |
| `configure_swarm(owner, id, options)` | Sets a survival threshold and optional replacement budget for the current roster. Pass `false` to restore strict handling. |
| `request_reinforcements(owner, id)` | Queues one manual search for a missing unit type when the replacement policy permits it. |

<details>
<summary><strong>How members, deadlines and IDs change after a split or merge</strong></summary>

**Splitting** · For a numeric split, the outermost unit and its closest neighbours form the child.
Ties favour lower IDs. Both groups must retain at least one member. The child inherits the deadline.

**Merging** · Match owner, force, surface and wander settings. The combined operation keeps the earlier
deadline and higher `leave` value. The donor ends as `merged` with `merged_into` pointing to the receiving ID.
Edited groups resume with their exact IDs. Neither action frees members or issues orders.

</details>

### Losses and reinforcements

By default, losing a member ends the operation. Set `min_survivors` from 1 to the current size to
continue after removals. Falling below that threshold ends the operation even if replacements remain.
Transfers and loss of group control also end the operation.

<details>
<summary><strong>Example · keep two survivors and recruit up to four replacements</strong></summary>

This example keeps a group of six moving while at least two survive. It allows four replacements
over the trip and leaves two eligible locals free at each search.

```lua
local function protect_swarm(id)
  return remote.call("bug-api", "configure_swarm", script.mod_name, id, {
    min_survivors = 2,
    replacements = 4,
    radius = 24,
    leave = 2,
  })
end
```

| Option | Behaviour |
| --- | --- |
| `replacements` | Omit or set to zero for survivors only. A budget of 1–100 requires `radius` of 0.01–256 tiles. This allows new members even on an original exact-ID request. |
| `leave` | Defaults to the reservation floor. Can only increase, up to 255. |
| `manual` | Set `true` for manual searches since 1.3.0. Omit for automatic replacement. A non-boolean returns `invalid_manual`. |
| `visible_to` | Existing force name. Requires live visibility of replacement units and stops recruitment on the return leg. Unknown names return `invalid_force`. |
| `release_stragglers` | Opt in to releasing busy or detached members without taking over their new commands. Check the capability first. |

</details>

> [!TIP]
> **Recruit away from active combat.** A native attack can claim a waiting unit even with wanderers enabled.
> Check `operation.resilience.detached` and the final outcome. Independent units can damage the target too.

<details>
<summary><strong>Replacement timing, manual requests and straggler rules</strong></summary>

With `manual = true`, a successful request queues a search. Check `operation.resilience.added` to
confirm a replacement joined. `no_replacements` means there is no eligible vacancy or the group is
returning. `refill_busy` means another request is pending or cooling down. The caller enforces player
permissions and cooldowns.

- Only eligible members of the missing prototype, force and surface qualify. The
  original wander rule applies. `leave` defaults to the reservation's floor and
  can only increase, up to 255. Recruits join the current route if moving.
- One search runs per tick across all mods, oldest due first then lowest operation
  ID. Each swarm waits at least 60 ticks between searches. One search considers up
  to 256 matches of one missing type and recruits at most eight. Missing types
  rotate. If a recruit disappears or becomes busy during a group event, the slot
  stays open for a later search. The API never spawns replacements or exceeds the
  original group size.
- Check `operation.resilience` for `target`, `losses`, `added`, `remaining`, `searches`,
  `truncated` and the earliest pending `next_search` tick. Reads never recruit.
  Turn the policy off before splitting, merging, suspending or reconfiguring.
  Disabling clears the counters. After losses the current roster becomes the exact
  selection for resume. A new policy starts with a new budget.

With `release_stragglers = true`, only area reservations using `issue_orders` or `schedule_orders`
can release busy members at launch or units that leave the group. The original `min_units` applies
at departure. During travel, `min_survivors` and the recall threshold still apply. Detachments
do not consume replacements. Exact selections, basic moves and expeditions remain strict.
The flag defaults to false. Other types return `invalid_release_stragglers`.

</details>

## Move a swarm

For one trip, start with a `reserved` operation and a destination on its surface.
Check the first approach before starting. A rejected preview leaves a valid reservation in place.

<details>
<summary><strong>Lua example · preview a destination and start moving</strong></summary>

```lua
local function move_reserved(id, destination)
  local options = {destination = destination, radius = 5, retries = 1, timeout = 1200}
  local owner = script.mod_name
  local preview = remote.call("bug-api", "preview_move", owner, id, options)
  if not preview.ok then
    return preview
  end
  return remote.call("bug-api", "move_swarm", owner, id, options)
end
```

</details>

| Call | Result |
| --- | --- |
| `preview_move(owner, id, options)` | Validates the route and checks first-stop clearance. Returns `movement` without starting a group. |
| `move_swarm(owner, id, options)` | Rechecks the reservation, starts the group and returns the moving operation. |
| `return_swarm(owner, id)` | Replaces the remaining route with a direct trip to the first member's starting position. The deadline stays the same. |

**Route options** use tiles and game ticks. All requested stops must be in generated chunks.

| Field | Default | How to use it |
| --- | --- | --- |
| `destination` | Required | A point such as `{x = 64, y = 32}`. |
| `waypoints` | None | Up to eight intermediate points visited in order. |
| `radius` | 5 | Arrival radius in tiles (2–64). Every member has to enter it. |
| `fallback_radius` | 0 | Set 1–24 to allow a substitute point near a blocked or stalled goal. Zero keeps the original goal. |
| `return_home` | false | Append a final trip back to the starting point. |
| `timeout` | Remaining reservation | Limit the trip to 1–216,000 ticks. The reservation deadline still applies. |
| `stall_ticks` | 300 | Wait 60–3,600 ticks without progress before retrying. With fallback enabled, an early engine stop far away can trigger recovery after 30 ticks. |
| `retries` | 1 | Allow 0–3 extra movement attempts across the entire trip. |

### How swarms move

Factorio steers units from their current positions. Advanced orders form around the member nearest
the centre. Dispersed groups have up to 45 ticks to close ranks. Read `movement.center` for the last
sampled mean position. A rally point describes where the group is headed.

The API samples members every ten ticks. A group making progress on a detour can temporarily move
away from its destination. If Factorio is still finding a path, one extra stall interval is available.
Travel, recall and reservation deadlines still apply.

Since 1.3.1, advanced orders keep members focused on travel while forming or regrouping.
Enemies can still damage them. Use `attack_area` to engage at a stop.

### How swarms handle obstacles

| Goal | Setting or check |
| --- | --- |
| Keep the centre fixed | Leave `fallback_radius` at zero. The arrival radius still applies. |
| Allow a nearby approach | Set `fallback_radius` to 1–24 tiles. Compare `movement.requested` with `movement.target`. Arrival uses the latter. |
| Check progress | Read `waypoint`, `legs`, `arrived`, `retries` and `deadline` in `operation.movement`. |
| Recognise a pause | `forming` indicates a muster. `checking` indicates a path check. `detouring` indicates an intermediate approach. |

A preview checks the first stop with the largest collision box. Crowds, different collision masks
and changing terrain can still prevent arrival.

<details>
<summary><strong>Approach search, recovery budgets and motion diagnostics</strong></summary>

- **Flexible destination** · Set `fallback_radius` to allow other approach points.
  The search checks eight directions on inner rings and sixteen on the outer rim.
  If a trip stalls with retries left, the API can ask Factorio to check a nearby
  approach before spending a retry. It skips known failed alternatives on that leg.
  After a rejected approach it looks for an open approach from another angle
  inside the same radius before falling back to the first clear candidate on the same ring.
- **Regrouping** · Short trips can start by regrouping at the goal. A formation
  that stops short can regroup from 16 tiles away for small groups or up to
  30 tiles away for 100 members. The arrival radius and percentage still apply.

In 1.3.2, a stalled advanced order can use up to two gathering points along a
short detour returned by the existing path check. While `movement.detouring`
is true, the intermediate points do not complete a stop or start its timer.
The order still needs to meet its arrival percentage at the final approach.
A narrow opening can still slow a large group or separate members.

The extra path check is limited to one per leg for an approach within 256 tiles
of a representative member. The API starts at most one check per tick and tracks
up to four at once. It waits up to 60 ticks for the result. Busy or unavailable
checks fall back to local clearance and native movement. Different collision
masks, changing terrain and crowds can still prevent arrival.

Since 1.2.0, `path_checks` counts reachability requests and `path_adjustments` counts checked
approaches actually used. A successful trip can report zero for both.
Check `get_capabilities().movement_diagnostics` for these optional ticks on `operation.movement`.

| Field | What it measures |
| --- | --- |
| `leg_started` | Start of this leg, including formation. A new stop, redirect or return starts a new leg. Retries keep the original tick. |
| `sampled_tick` | Last squad centre sample. Samples pause while the squad holds or attacks. |
| `last_motion_tick` | Last time the sampled centre moved at least one tile from the previous movement sample. A roster change resets the measurement point. |

If `leg_started` exists and `last_motion_tick` is absent, no such movement has
been observed yet. Older in-flight saves may lack the start tick. Movement can
include a detour or regrouping. Check arrivals separately.

</details>

**Release** · Completion, cancellation or timeout disbands the API group and leaves survivors alive.
A changed group command or extra member causes Bug API to yield control. Identical replacement commands
cannot always be distinguished. Cancel to stop a trip. Withdraw scheduled orders before suspending.

## Advanced orders

Use a plan for multiple stops or timed actions. Start with a `reserved` operation.
The example schedules departure 60 ticks from now, holds for 300 ticks after arrival and requests
a return. At 60 UPS, the recall timer is set for 20 seconds after the scheduled start.
Allow enough reservation time for the delay, trip and return. The earliest deadline wins.

<details>
<summary><strong>Lua example · schedule a hold and return</strong></summary>

```lua
local function send_patrol(id, point)
  local plan = {
    steps = {
      {
        action = "hold", destination = point, radius = 8,
        arrival_percent = 80, duration = 300, fallback_radius = 4,
      },
    },
    return_home = true, home_radius = 10, on_failure = "return",
    recall_after = 1200, timeout = 1800,
  }
  return remote.call("bug-api", "issue_orders", script.mod_name, id, plan, game.tick + 60)
end
```

</details>

| Call | Result |
| --- | --- |
| `preview_orders(owner, id, plan, start)` | Checks the plan, generated destinations and first approach. Returns `orders` and `movement`. |
| `issue_orders(owner, id, plan, start)` | Schedules one reservation. Check `operation.state` for actual departure. |
| `schedule_orders(owner, entries, start, spacing)` | Schedules 1–16 distinct reservations. Each entry is `{id = id, orders = plan}`. Returns `operations` in input order. |
| `withdraw_orders(owner, id)` | Removes pending orders and keeps the reservation. After departure use `return_swarm` or `cancel_operation`. |

**Coordinated departures** · `start` is an absolute tick, defaulting to the next tick.
Use zero spacing for a shared start or positive ticks to stagger the entries. Validation covers
the whole batch. A rejected entry reports its one-based `entry` and, where possible, `step`.
Each group is checked again at launch and can fail independently.

### Build a plan

Supply a dense `steps` array of 1–12 entries. Each step needs an `action` and
`destination = {x = ..., y = ...}` on the reservation's surface.

| Action | Behaviour after arrival |
| --- | --- |
| `move` | Proceed to the next step. Omit `duration`. |
| `hold` | Stop the group for `duration` ticks. |
| `attack_area` | Request Factorio's area attack around the original destination for `duration` ticks. Set `attack_radius` to 1–64 tiles. Only native hostile targets qualify. |

Timed actions accept `duration` of 1–216,000 ticks. If a native area attack ends early,
the API retries at most once per 60 ticks. A fallback changes the approach point.
The attack stays centred on the original destination. Enemies may survive the allotted time.

Each step accepts `radius`, `fallback_radius`, `stall_ticks` and `retries`.
Use `arrival_percent` (1–100, default 100) to advance once that share of the current roster arrives,
rounded up. The remaining units still belong to the swarm. `travel_timeout` limits the approach only.

<details>
<summary><strong>Plan options · cycles, return, recall, deadlines and behaviour</strong></summary>

| Plan option | Behaviour |
| --- | --- |
| `cycles` | Repeat the sequence 1–16 times. Default 1. |
| `return_home` | Return after the final cycle. Otherwise release the group there. |
| `home_radius` | Require all survivors to reach this radius (2–64 tiles) around the first member's departure point. Defaults to the active step's radius. |
| `recall_after` | Automatically recall this many ticks after the scheduled start. Leave time for the return before the deadline. |
| `recall_below` | Recall when membership falls below this number. Enable survival first and keep its minimum below this threshold. Losing too many still ends the operation. |
| `on_failure` | Default `"fail"`. Use `"return"` to attempt recall after a stall, travel timeout or blocked onward route. Lost ownership always ends control. |
| `timeout` | Hard limit from scheduled start, including the return trip. Expiry releases the group. The original reservation deadline always applies. |
| `behaviour` | Use a [registered profile](#developer-profiles-and-events) for defaults. Explicit step settings take precedence. |
| `notify` | Set `true` for [operation events](#operation-events). |
| `intelligence` | Opt in to [regional memory](#regional-memory) for this plan. |

</details>

<details>
<summary><strong>Fixed and adaptive travel limits</strong></summary>

**Travel time per stop** · An integer sets a fixed limit in ticks. Omit the field
to rely on the plan and reservation deadlines. With Bug API 1.4.0, check
`get_capabilities().adaptive_travel` before using a range such as
`travel_timeout = {minimum = 7200, maximum = 18000}`. Both bounds must be integers
from 1 to 216,000 with the minimum no greater than the maximum. Invalid values
return `invalid_timeout` before dispatch.

At each departure, the API measures the straight line from the squad centre to
the approach point and uses the slowest positive base speed among the current
unit types. It allows 1.5 times that journey plus 600 ticks, rounded up and
clamped to the range. If no speed is available it uses the maximum. Retries
share the same allowance.
Read `orders.adaptive_travel` and `orders.until_tick` while travelling. Recall,
plan and reservation deadlines still take priority. Budget separately for the
return trip.

</details>

### Read order progress

**Read progress** from `get_operation(owner, id).operation.orders`. Compare `start`
with actual `started`, then inspect `phase`, `step`, `cycle`, `completed`, `until_tick`
and `deadline`. During a trip, `movement` covers the current leg. A successful
early return can also end as `completed`. Check `recall_reason` for `manual`, `timer`,
`losses`, `finished` or a route failure. Cancel to release immediately.

For a stalled approach, travel timeout or failed transition to another stop,
`orders.failure` records `reason`, `tick`, `step` and `cycle` before automatic recall.
If the leg started, the record also carries the movement ticks, `retries`,
`arrived` and `count` from that leg. The return trip has separate live movement
data. A blocked next stop has no departure measurements. Check the operation's
own `reason` for a later return failure, cancellation or hard deadline.

Scheduled departures run in start-tick then operation-ID order within the shared
four-command budget. Progress and action timers are sampled every ten ticks.
Busy ticks can delay transitions. Hard deadlines are checked every tick.

### Squad departures

**Experimental · 1.7.0+** · Check `get_capabilities().squad_departure`.
Add `squad = {formation = "column", preferred_size = 25, spacing = 30}` to the first native step.
Omit it for ordinary movement. Invalid fields, later steps and combinations with custom routing return `invalid_squad`.

<details>
<summary><strong>Formations, spacing limits and squad status</strong></summary>

- **Column** (`"column"`) sends the nearest ranks first. **Front** (`"front"`)
  divides units across the direction of travel. These are departure groups.
  Factorio controls the actual walking and collision avoidance.
- `preferred_size` is an integer from 10 to 50. At least 32 tiles from the
  target, a larger swarm splits into at most four balanced groups. A shorter
  order or smaller swarm stays together.
- `spacing` is 0–120 ticks, default 30. Departures share the command budget.
  With positive spacing the next group can wait up to 60 extra ticks for
  the one ahead to clear the start. A narrow passage may be less crowded,
  but travel can take longer.
- All squads share the operation, cancellation, recruitment limits and
  arrival percentage. Replacements join the nearest active group. The swarm
  regroups on approach, during recovery or on recall. Later steps stay together.
- When split, `operation.movement.squads` reports `formation`, `formed`,
  `waits` (extra spacing checks), `reunited` and `groups`. Each group has
  a `center`, `count` and a `started` tick once dispatched. The group list
  empties on reunion. An outside command ends the operation with
  `control_changed` and leaves that group under its new controller.

</details>

### Navigation profiles

**Experimental · 1.5.0+** · Check `get_capabilities().navigation_modes` before setting
`navigation` on a step. A preview validates the option without starting a search.

| Step setting | Local route planning |
| --- | --- |
| Omitted or `navigation = "native"` | Keep standard movement and recovery. |
| `navigation = "adaptive"` | Check generated ground against each distinct member prototype. |
| `navigation = "wide"` | Also check the four neighbouring tiles for extra room. The search can retry with ordinary clearance within its remaining budget. |
| `navigation = "regional"` | In 1.6.0, try longer crossings while moving. Includes adaptive recovery near the goal. |

Unknown modes return `invalid_navigation`. Passing both `navigation` and
`local_path` returns `conflicting_options`. The original boolean `local_path`
option remains available when `get_capabilities().local_path` is true. Enabling
it uses the largest member's collision profile and reports `legacy` in
`orders.navigation`. Other value types return `invalid_step`.

<details>
<summary><strong>Regional routes</strong> · longer crossings, shared corridors and repairs</summary>

Regional guidance can start when horizontal plus vertical separation is 49–256 tiles.
Factorio continues moving the squad while the planner checks a straight route, then
searches at eight-tile spacing and can retry at four. Every segment is checked at tile
resolution against up to eight different unit prototypes on generated ground. The planner
can guide a group around obstacles using up to 12 temporary turns within a 40-tile margin.
It shares one search slot with local navigation across consumers. Each search gets up to
12 queue removals and 80 prototype checks per tick, 384 removals overall and 128 ticks.

Up to 16 corridors are kept for 1,800 ticks. Reuse requires the same owner, force,
surface, prototype set and eight-tile start and goal cells. The planner rechecks
the route before reuse. While moving, it samples up to eight tiles ahead and beyond
the next turn. A blocked sample or stalled approach can trigger up to two new searches.
Busy planners, unreachable crossings and expired budgets leave native movement available.
Arrival still depends on terrain, group behaviour and the original order deadline.

Check `movement.regional` for `searching`, `ready`, `following`, `arriving` or
`direct`. A status of `native`, `fallback`, `blocked`, `limit`, `complex`, `changed`,
`diverse` or `cancelled` means no regional guidance is active. Read `region_visits`,
`region_checks`, `cache_hit`, `cache_invalidated` and `repairs` on the same record.
`get_status().cached_corridors` reports the cache size. Configuration changes and
the last operation ending clear the cache.

</details>

<details>
<summary><strong>Local recovery</strong> · A* search, clearance checks and diagnostics</summary>

When a squad regroups short of its destination, it can try one local A* search
before its first retry. The search uses a four-direction grid. If the squad centre falls on blocked
terrain, the search tries a nearby member's clear tile. Equal-cost routes favour
the main direction of travel. The planner smooths the path to at most two rally
points and checks them again before use. On a straight crossing it can shift both
points one tile away from the inside edge if all three segments remain clear.
For groups of ten or more, adaptive and wide modes can extend the final bend
two tiles beyond the passage when both the extension and onward route are clear.

At the last bend, squads of at least 10 with an arrival target of 75% or higher
can wait up to 120 more ticks for 80% of members to catch up after 75% arrive.
The wait respects the stall limit and stops early near a deadline. The final
arrival target, retries and deadlines stay unchanged. Factorio moves every unit.
Return trips and `move_swarm` keep their usual behaviour.

| `movement.local_path` | Meaning |
| --- | --- |
| Absent | No search started. Squads keep moving while the planner is busy. |
| `searching` or `ready` | Checking the route or waiting to issue the detour. |
| `used` | A rally point was issued. Check the order outcome separately. |
| `clear` | No bend needed. |
| `blocked`, `limit` or `complex` | No usable local detour within the search budget. Normal movement continues. |
| `changed` or `cancelled` | Clearance changed or a pending search was discarded. |
| `diverse` | More than eight distinct prototypes. The squad continues with ordinary recovery. |

The grid extends 14 tiles beyond the endpoints. Their combined horizontal and
vertical separation must be at most 48 tiles. One search runs at a time across
all consumers, with at most 16 queue removals and 80 prototype checks per search
tick. A search stops after 64 ticks or 512 queue removals. Check
`movement.local_visits`, `clearance_checks` and `blocked_cells` separately from
`path_checks`. A true `clearance_fallback` indicates relaxed extra clearance.
`rally` and `next_rally` identify temporary bends while active. A route remains
an estimate. Crowds and changing obstacles can still prevent arrival.

</details>

### Tactical combat

**1.8.0+** · Check `get_capabilities(1).tactical_combat` before adding `tactics` to an `attack_area` step.
For example, `tactics = {mission = "defend", personality = "protective"}` keeps intercepts close
to the guard point. Omit the table for native area attacks. Normal attack permission is required.

<details>
<summary><strong>Tactical options · mission, personality, risk, priorities, roles, flanking and walls</strong></summary>

| Option | Effect |
| --- | --- |
| `mission` | Required. `attack` favours turrets and nests. `defend` favours approaching units. `escort` favours nearby threats and ignores spawners by default. Move the escort point with `redirect_guard`. |
| `personality` | `balanced` by default. Aggressive favours priority over distance. Cautious and defensive withdraw earlier. Protective and territorial limit pursuit. Coordinated tries a flank. Guerrilla also withdraws after 300 ticks on site. Overwhelming requires local strength. Use lowercase names. |
| `risk` | 1–20 threat points per surviving member before recall, or 0 to disable threat recall. A unit scores 1, a turret scores 4 if active and 1 otherwise. This estimates danger without checking ammunition. |
| `priorities` | Override weights for `turret`, `unit`, `spawner` or `production` from 0 (ignore) to 100. Production targets include furnaces, drills and assemblers on Attack only. |
| `roles` | Up to 16 unit prototype names mapped to role strings. Scouts and tanks depart first in split formations, support and reserve last. Flankers request a side approach. A ranged majority tries to maintain firing distance. Roles never grant abilities. |
| `flank` | Set true to request a side approach when space allows. |
| `breach` | Set true on Attack only to permit targeting a hostile wall on the line to a selected enemy. Off by default. |

</details>

**Target selection** · Groups on site consider up to 48 hostile candidates inside the mission radius
and within 24 tiles of the group centre. Friendship or a ceasefire in either direction disqualifies
a target. Neutral entities are excluded. Keep friendship mutual for lasting peace after release.

**Weapon compatibility** · In 2.0.0, at least one member's ammo filter must permit the target
prototype, including a wall selected for breaching. An incompatible enemy can still count towards
threat. Losing a member or adding a replacement triggers reassessment. An allowed target can still
be behind cover or resist damage.

**Timing and results** · New decisions normally occur every 60 ticks. Lost targets are checked
on the operation schedule. Roles and firing positions are group preferences. Factorio handles
physical movement, projectiles and combat. No external combat mod is required.

Read `operation.orders.combat` for the mission, personality, role counts, threat, target category,
decision, tick and choice count. A risk withdrawal sets `recall_reason` to `risk`.
Invalid combinations return `invalid_tactics` before scheduling.

### Moving guard points

Since 1.1.0, `redirect_guard(owner, id, destination)` moves a single-step, single-cycle
`attack_area` order while travelling or attacking. Supply `recall_after` when issuing
the original order. The integration must check actor permissions, diplomacy,
range and visibility before each redirect. A successful redirect restarts the leg
and its activity duration. The original departure point, recall tick, operation ID
and deadline stay fixed. The result contains `operation`. Failed redirects leave the
current route in place. Handle `not_guarding`, `redirect_cooldown` (120 ticks after
success), `invalid_destination` and the normal movement and ownership errors.
Check `remote.interfaces["bug-api"].redirect_guard` before use on older installations.

## Developer profiles and events

**1.9.0+** · Check `get_capabilities(1).features` before calling optional methods.
Register species and behaviours during initialisation or a configuration change with `script.mod_name`
as owner. Each mod can register **32 species and 32 behaviours**.

| Call | Purpose |
| --- | --- |
| `register_species(owner, name, members)` | Map 1–16 unit prototypes to [classification overrides](#creature-classification), for example `{["small-biter"] = {role = "guard"}}`. The registration name supplies the species. |
| `get_species(owner, name)` | Read `members` with current prototype data and overrides. |
| `register_behaviour(owner, name, profile)` | Supply at least one of `navigation`, `retries`, first-step `squad`, attack-step `tactics` or a registered `species` name. |
| `get_behaviour(owner, name)` | Read the saved `profile`. |

Use 1–64 letters, digits, dots, underscores or hyphens for names. Pass `false` as the final
registration argument to remove an entry. Removing the owner clears its catalogue.

Set `behaviour` on the order plan. Explicit step options replace matching defaults.
Species restricts membership at planning time and supplies default tactical roles.
Existing plans keep their resolved settings.

Registration and lookup can return `invalid_owner`, `invalid_name`, `catalog_limit`,
`invalid_species`, `unknown_species`, `species_unavailable`, `species_mismatch`,
`invalid_behaviour`, `unknown_behaviour` or `behaviour_unavailable`.

### Operation events

Set `notify = true` on the plan and subscribe to `bug-api-operation-changed` with `script.on_event`.
Filter by **both `owner` and `id`**. Each event includes `changed` (tick), `phase`, `step`,
`cycle` and an optional final `reason`. A non-boolean `notify` returns `invalid_notify`.

Events report scheduling, withdrawal, observed phase changes and final states. Multiple transitions
can occur between checks. Up to 16 notifications dispatch every three ticks. A full 256-entry
queue drops new entries. Monitor `pending_notifications` and `missed_notifications` in `get_status()`.
Reconcile with `get_operation` when you need the current state.

### Regional memory

Check `regional_memory` before adding `intelligence = {scope = "team"}` to an order.
The owner, surface and optional `visible_to` force isolate observations. If supplied, that force
must have charted the chunk. Hidden surfaces are excluded.

| Scope | Who can reuse observations |
| --- | --- |
| `squad` | This operation only. |
| `colony` | Orders with the same named `colony`. |
| `team` | Orders for the same source force. |
| `allies` | The pair specified through `ally`. Both forces must opt into the same pair and remain mutual friends. |

Observations decay linearly over 1,800 ticks with a global cap of 256 chunks. Expired records
are ignored immediately and swept in batches. Invalid options return `invalid_intelligence`.
Inspect `orders.intelligence` for scope, samples and reads, and `get_status().memory_regions` for allocated records.

Regional routes with memory enabled can reuse directions from a nearby path
to the same destination. The planner tests every segment again. It can keep
a clear suffix when a crossing changes. `movement.field_hit` identifies a
shared route and `rejoined` identifies a successful repair. The planner
tries to avoid intermediate chunks with recent combat losses, observed threats,
failed approaches or congestion. Successful arrivals and friendly presence
reduce that penalty. `avoided` counts skipped samples. Native movement remains
available if the planner cannot find an alternative within its budget.

## Team policies

A policy reserves Bug API command access for **one integrating mod per source force across all surfaces**.
Configure it before reserving units. Other forces keep their existing behaviour.

The example below lets members of the existing `player` force move bugs on one surface.
It sets a 30-second source cooldown and a 60-second sender cooldown at 60 UPS. Other sources remain available.

<details>
<summary><strong>Lua example and team policy settings</strong></summary>

```lua
local function configure_team(source, surface)
  return remote.call("bug-api", "set_team_policy", script.mod_name, source.name, {
    teams = {"player"}, surfaces = {surface.name}, admins_only = false,
    allow_move = true, allow_attack = false,
    max_units = 20, max_active = 3, max_reserved = 40,
    cooldown = 1800, player_cooldown = 3600,
  })
end
```

| Setting | Behaviour |
| --- | --- |
| `teams`, `surfaces` | Up to 64 existing names each. Empty teams permit no players. Empty surfaces allow all surfaces. |
| `admins_only` | Defaults to true. Even admins must belong to a listed team. |
| `allow_automation` | Allows the owner to omit `player_index`. Off by default. |
| `allow_move`, `allow_attack` | Off by default. Holds need movement access. Any attack in a sequence requires both grants. |
| `allow_expansion` | Requires automation access for managed expeditions. Off by default. |
| `max_units`, `max_active`, `max_reserved` | Defaults and upper limits of 100 per group, 64 operations and 6,400 reserved slots. Quotas include requested maximums and queued or suspended work. |
| `protected_names`, `protected_ids` | Exclude up to 64 unit prototype names and 256 unit numbers, including replacements. Existing native groups remain excluded. |
| `cooldown`, `player_cooldown`, `global_cooldown` | Each defaults to 0. Set up to 216,000 ticks for the source, player on that source or shared pool of all sources with a positive global setting. |

</details>

**Check access** · `get_team_status(owner, force, player_index)` returns `managed`, `operations`,
`capacity` and the earliest `ready_tick`. The player argument is optional. Managed forces also
report unit and operation limits, admin restrictions and command grants. Preview with the real
player and surface to check a particular request.

**Cooldowns** · Accepted dispatch starts the cooldown. For future work it counts from the scheduled
start. Cancellation and withdrawal do not refund it. A batch cannot use the same active cooldown
twice. Recalls remain available.

**Change policy** · Call `set_team_policy(owner, force, options)` to replace a policy.
Identical settings preserve operations. Changed permissions, disconnects, team changes or loss
of admin rights end affected work at the next check. Pass `false` to restore ordinary API access.
A first policy on a busy source returns `team_busy`.

Surface grants follow the original surface through a rename. Use its current name for subsequent calls.
Reusing an old name on a different surface does not transfer the grant.

## Evolution

> [!CAUTION]
> `set_evolution(owner, force, surface, options)` writes the **actual evolution value** for that
> force and surface. Use existing names and a single controller. Its next update can overwrite
> intervening changes made by Factorio or another mod.

Pass `false` in place of the options to stop managed updates. Factorio continues from the current value.

<details>
<summary><strong>Evolution settings, sample rates and tapering</strong></summary>

| Setting | Behaviour |
| --- | --- |
| `initial`, `minimum`, `maximum` | Start at the current value unless supplied. Bounds default to 0 and 1. |
| `per_minute` | Change per 3,600 ticks. Negative rates allow decay. |
| `per_pollution`, `position` | Multiply a single sampled chunk's pollution by the rate per minute. A nonzero rate requires a position. |
| `per_nest_lost` | Change per unit-spawner death on that team and surface since the last update. Silent removal does not count. |
| `interval` | Minimum gap of 60–216,000 ticks. Default 300. |
| `taper` | 0–1, default 0. Since 1.3.0, slows timed and pollution growth near the upper bound or decay near the lower bound. Nest losses stay independent. An out-of-range value returns `invalid_taper`. |

Rates default to zero and each accepts −1 to 1. For example,
`{minimum = 0.1, maximum = 0.7, per_minute = 0.002, per_nest_lost = 0.01}`
adds 0.002 each minute and 0.01 per lost nest. The bounds apply when the API
writes. Native evolution can drift between checks.

</details>

## Expansion

Call `set_expansion(owner, force, surface, options)` with `origin = {x = ..., y = ...}` within two
tiles of an existing source nest and a spawner prototype such as `spawner = "biter-spawner"`.
**Successful settlement consumes one recruit** to create the new spawner. Survivors are released.
Native spawning and expansion continue independently. No profile is installed automatically.

<details>
<summary><strong>Expansion settings</strong> · distances, capacity, recruitment and environmental conditions</summary>

| Setting | Behaviour |
| --- | --- |
| `interval`, `timeout` | First and subsequent attempts are at least 3,600 ticks apart by default. The default trip limit is also 3,600. Both accept 60–216,000. |
| `min_distance`, `max_distance` | Defaults 32–96 tiles. Each accepts 16–256. |
| `sites` | Optional list of 1–32 positions inside the distance range. Rotate through the list or automatically sample one radial site per attempt. |
| `names`, `radius` | Recruitment types use the unit query defaults. Search within 1–128 tiles of the origin, default 32. |
| `min_units`, `max_units`, `leave` | Recruit 5–10 by default and keep 2 eligible locals free. Sizes accept 1–100 and leave accepts 0–155. |
| `allow_wander` | Off by default. Accepts the solo wander and single wrapped wander forms. |
| `spacing` | Keep 8–256 tiles from any unit-spawner. Default 24. |
| `avoid_forces`, `clearance` | Avoid entities of up to 32 named forces within 1–128 tiles of the site. Default clearance 24. |
| `population_limit` | Block attempts at 1–1,000,000 matching units near the origin. Default 1,000. |
| `colony_limit` | Block attempts at 1–1,000 same-force nests near the site. Default 10. |
| `limit_radius` | Local counting radius for both thresholds. Default 128 tiles, range 16–512. |
| `min_population`, `min_pollution` | Integer 0–1,000,000 each. Population uses the local limit radius. Pollution is measured at the origin. |
| `min_evolution` | Integer 0–100 percent. |

The three minimums default to zero and are available since 1.3.0. Population must also stay below
the upper limit. Inspect `low_population`, `low_pollution` or `low_evolution` when a threshold blocks
settlement. Invalid values return `invalid_<field>`.

</details>

A managed team's surface and capacity limits apply at setup. An invalid profile returns
`surface_denied`, `unit_limit` or `team_limit` without replacing a valid profile. Temporary capacity
and cooldowns are checked at dispatch. Construction requires generated terrain, a clear site and
eligible arrivals. The API checks conditions at dispatch and again before building.

Use `get_profile(owner, force, surface)` to read `current`, `evolution` and `expansion`.
Inspect `pending` for the operation ID, `reason` for the last outcome and `built` for successful
settlements. Cancel or recall pending work before editing a busy profile. Pass `false` to disable
future attempts. Reapply expansion after a policy change. Existing nests remain.

Up to 30 force and surface pairs share a round-robin schedule. One pair is checked every two
ticks while profiles exist. Intervals can run up to one rotation late.

## Integration diagnostics

| Scope | Call | What to inspect |
| --- | --- | --- |
| One mission | `get_operation(owner, id)` | State, current leg, roster, losses and final reason. |
| Your integration | `get_diagnostics(owner)` | Active work, waits, route repairs and registered profiles. |
| All integrations | `get_status()` | Shared capacity, operations by state, history, caches and event backlog. |

`get_diagnostics` requires an active mod name or returns `invalid_owner`. It reads counters without
checking or changing orders. Movement counters describe **current legs only**. Poll sparingly and
use [events](#operation-events) for transitions.

- **Work** · `tick`, `active`, `members`, `waiting` (queued or scheduled) and `detached`.
- **Navigation** · `searches`, `cache_hits`, `repairs`, `rejoined` and `avoided`.
- **Catalogue** · `species` and `behaviours`.

## Limits and errors

| Shared resource | Limit across integrations |
| --- | --- |
| Operations | 64 active and 64 recent final records. Up to 100 members per group. |
| Recruitment queue | Four attempts every ten ticks. Oldest attempt first, then priority and operation ID. Immediate requests bypass the queue. |
| Movement | Four starts or route changes per tick. Scheduled launches also share a 160-member budget per tick. |
| Notifications | 256 pending. Up to 16 dispatched every three ticks. |
| Colony profiles | 30 force and surface pairs. One pair checked every two ticks. |

### Common failures

| Error or reason | What to do |
| --- | --- |
| `insufficient_units` | Check `preview_swarm`, the minimum and the defenders left behind. Reduce the minimum or queue a request. |
| `unit_busy` | A unit took another job. Recruit farther from combat and check wander settings. |
| `below_minimum` | Too few members survived. Inspect the roster and survival threshold. |
| `operation_limit` | Finish or cancel unused operations before reserving more. |
| `movement_limit`, `operation_busy` | Retry on a later tick after checking state. A group event may interrupt a roster change. |
| `blocked_destination`, `stalled` | Inspect clearance, arrival counts and retries. Consider a flexible approach. |
| `travel_timeout` | The approach exceeded its allowance. Inspect the failed step and distinguish its timer from the return deadline. |
| `control_changed` | Another command took over. Leave the new controller in charge. |
| `operation_not_found` | Verify the owner and ID. Older results may already have left the shared history. |

Background checks are staggered over ten ticks. A removed integration, force, surface or prototype
can end work. Automatic route changes wait for a free slot. A blocked manual recall leaves the
existing route in place and consumes no movement slot.

<details>
<summary><strong>Error reference</strong> · requests, scheduling, movement, ownership and settlement</summary>

- For `invalid_split`, use a non-empty subset of unique member IDs or a smaller
  positive integer. For `incompatible_swarms`, check both IDs and scopes. For
  `too_far`, check centre distance. A combined group above 100 returns `invalid_size`.
- Check policy settings for `invalid_min_survivors`, `invalid_replacements`,
  `invalid_radius` or `invalid_leave`. Disable an existing policy for `policy_active`.
  The terminal reason `below_minimum` means too few members survived.
- Movement state errors include `not_moving`, `movement_active` and `already_returning`.
- Scheduling errors include `invalid_batch`, `invalid_start`, `not_scheduled`,
  `invalid_orders`, `invalid_steps`, `invalid_step`, `invalid_action`, `invalid_duration`,
  `invalid_attack_radius`, `invalid_arrival`, `invalid_cycles`, `invalid_recall` and
  `invalid_on_failure`. A launch can fail with `recall_due` or `below_recall` before
  departure. A step exceeding its travel limit reports `travel_timeout`.
- Check route input for `invalid_route`, `invalid_destination`, `invalid_waypoints`,
  `invalid_return_home`, `invalid_fallback_radius`, `invalid_retries`, `invalid_timeout`
  or `invalid_stall_ticks`. A rejected preview leaves a valid reservation intact.
- Movement failures include `ungenerated_destination`, `blocked_destination`, `stalled`,
  `group_unavailable`, `group_lost`, `control_changed` and `member_detached`.
- Additional request errors include `invalid_owner`, `invalid_ids`, `conflicting_options`,
  `invalid_size`, `invalid_leave`, `invalid_priority`, `invalid_ttl` and `invalid_allow_wander`.
- For `insufficient_units`, reduce the minimum or queue a request. For `operation_limit`,
  finish existing work first. Check state before retrying `operation_not_found`,
  `operation_ended`, `not_reserved` or `not_suspended`.
- Reasons include `unit_removed`, `unit_busy`, `scope_changed`, `unit_not_found`, `timeout`,
  `owner_removed`, `force_removed`, `surface_removed` and `prototype_removed`.
- Team checks can return `policy_owner`, `policy_required`, `team_busy`, `policy_changed`,
  `player_denied`, `invalid_player`, `automation_denied`, `surface_denied`, `command_denied`,
  `cooldown`, `unit_protected`, `unit_limit` or `team_limit`.
- Profile checks include `profile_owner`, `profile_limit`, `expansion_denied`,
  `expansion_busy`, `invalid_bounds`, `invalid_policy_list`, `site_out_of_range`
  and `invalid_<field>` for an invalid setting. Settlement outcomes include
  `origin_lost`, `protected_area`, `colony_limit`, `population_limit`, `nest_spacing`,
  `site_blocked`, `settler_unavailable` and `recalled`.

</details>

## Upgrades and recovery

1. Back up the original save and its exact mod versions. Update the server and all clients together.
2. Verify [interface compatibility](#compatibility) after the configuration change. Check existing work with `list_operations(script.mod_name)`.
3. Reconcile your stored IDs with active and recently finished records. Missing owners, forces, surfaces or units can end an operation.
4. For rollback, restore the original save and matching mods together. Keep the upgraded save separate.

<details>
<summary><strong>Migration history and 3.0.0 test coverage</strong></summary>

Upgrades retain unit IDs from 0.1.0, reservations from 0.2.0, routes from 0.3.0, swarm policies
from 0.4.0, plans from 0.5.0 and team profiles from 0.6.0 and 0.7.0. Since 1.0.2, configuration
changes rebuild reservation locks from active operations. Unknown save formats and conflicting
ownership stop migration to protect the original data.

The 3.0.0 ZIP passed 47 regression scenarios on Factorio 2.1.25 and direct upgrades from 22
archived versions through 2.0.0. Original saves reopened with their matching 1.3.1 and 1.9.0
builds. Dedicated server tests resumed a target assault and an area sweep after saving in flight.
A separate connected client checked Escort through remote view, vehicle travel, a surface change
and reconnecting. Test your own prototypes, collision rules and player permissions on a copy.

</details>

## Planned feature · Interplanetary transport

**Design only.** The proposed Space Age integration would pack eligible creatures into a shipment
with a unique ID, preserve their type, force and health across rocket and cargo pod travel, then
release them once at a suitable destination. The calling mod would control eligibility, capacity
and delivery. Bug API 3.0.1 has no transport calls.

## Reuse and credit

Built by **Killerdash117** for [Bug Manager](https://github.com/Killerdash445/Bug-Manager) and independent Factorio mods.
You can use Bug API as a dependency, adapt the code or publish a fork under the [MIT licence](LICENSE).
Keep the copyright and permission notices with copies or substantial portions of the code.
A link to [Bug API](https://github.com/Killerdash445/BUG-API) is appreciated.

[Source](bug-api/) · [Version and dependencies](bug-api/info.json) · [Changelog](bug-api/changelog.txt) · [Back to quick start](#quick-start)

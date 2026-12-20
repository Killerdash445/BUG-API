<h1 align="center">
  <img src="docs/images/bug-api-banner.png" width="100%" alt="Bug API">
</h1>

<p align="center">
  <strong>Find, reserve and move swarms from your Factorio mod.</strong><br>
  Control access to swarms, schedule temporary orders and manage team evolution and expansion.
</p>

<p align="center">
  <a href="bug-api/info.json">Version <strong>2.0.0</strong></a>
  &nbsp;·&nbsp; Factorio <strong>2.1.25</strong>
  &nbsp;·&nbsp; <a href="LICENSE">MIT licence</a>
  &nbsp;·&nbsp; <a href="bug-api/changelog.txt">Changelog</a>
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#compatibility">Compatibility</a> ·
  <a href="#unit-queries">Unit queries</a> ·
  <a href="#reserve-a-swarm">Reservations</a> ·
  <a href="#manage-a-swarm">Swarm management</a> ·
  <a href="#move-a-swarm">Movement</a> ·
  <a href="#advanced-orders">Advanced orders</a> ·
  <a href="#team-policies">Team policies</a> ·
  <a href="#evolution">Evolution</a> ·
  <a href="#expansion">Expansion</a> ·
  <a href="#operation-lifecycle">Operation lifecycle</a> ·
  <a href="#limits-and-errors">Limits and errors</a>
</p>

Bug API is a standalone Lua library. Base Factorio is its only requirement.
Space Age is an optional dependency. [Bug Manager](https://github.com/Killerdash445/Bug-Manager)
uses Bug API for temporary Move and Attack orders starting in 1.4.0.
Bug API works without Bug Manager.
Installing the library alone leaves gameplay unchanged.

> [!IMPORTANT]
> Reservations leave existing orders alone. Movement, attacks, evolution and
> settlement require explicit calls. The library never enables a force's native
> AI or changes diplomacy or the map's expansion settings.

## Quick start

Add `"bug-api >= 1.0.0"` to your mod's dependencies. For optional use, declare
`"? bug-api >= 1.0.0"` and check the interface before calling it. Run these examples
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

## Compatibility

**Target** · Factorio 2.1, base 2.1.25 or later. Install the same Bug API version
on the server and each client. The library adds no buttons or commands of its own.

**Interface** · Check that the interface and method exist before calling
`remote.call("bug-api", "get_capabilities", 1)`. Verify `ok` and `api_version == 1`
on the response. The separate `version` field identifies the installed mod build.
Use `features[method]` and the remote interface to check optional calls.

Starting in 1.4.0, you can request a specific numeric contract. The only supported
contract is **1**. Omitting the argument still selects version 1. A successful
response includes `supported_api_versions = {1}`. Other requests return
`unsupported_api_version`. Earlier 1.x builds ignore the argument, so always
check the returned contract. Private builds before 1.0 do not advertise one.

**Upgrading** · Back up the save, replace the old ZIP and restart with matching
versions. Saved IDs, reservations, orders, permissions and profiles carry over.
Recheck active work with `list_operations(script.mod_name)`. A missing integration,
team, surface or unit can end an operation. Keep your own records if you need
more than the last 64 results across all mods.

Version 1.0.2 reconstructs reservation locks from active operations when mods change.
Unknown save formats and conflicting ownership stop migration to protect the original data.
Keep a backup and the matching mod versions. Check `api_version` and the methods you use
after a configuration change. Pause dependent features if the contract is unavailable.

**2.0.0 checks** · The packaged library passed 45 scenarios on
Factorio 2.1.25 and upgrade checks from 21 archived versions. Restoring the
original saves with their matching 1.3.1 and 1.9.0 builds also passed. Test
your own unit types, collision rules and player permissions on a copy first.
The targeting checks cover a creature restricted to one target prototype,
a mixed squad losing its only compatible attacker and a separate combat mod.

Use the documented remote interface. Internal Lua modules moved in 2.0.0.
If an integration imports private files directly, replace those imports before
upgrading. Restore the original save and mod versions together for rollback.

**Integrating** · Keep the operation ID returned by a successful reservation.
Use `preview_orders` before dispatch and `get_operation` to check the outcome.
Release unused reservations with `cancel_operation`. A successful scheduling
response confirms acceptance. Check the final state for completion.

## Unit queries

`classify_unit(name, overrides?)` reads one unit prototype. The response includes
`name`, base `health`, `speed`, `weapon` type when present, `minimum` and `range` in tiles.
An unarmed unit defaults to reserve. Range over three tiles suggests ranged, otherwise
frontline. Target masks supply biological and mechanical tags where available.
Movement uses flight and ground tags, then ground collision layers as a hint.

Override labels for this call only. No unit is recruited or modified. Size uses
the longest collision box side with thresholds of 0.5, 1 and 2 tiles. Any positive
resistance suggests armour, with 50% or more in a damage type classed as resistant.
Behaviour and intelligence are hints. An armed creature defaults to aggressive.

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

An unknown name or non-unit returns `invalid_unit`. Unrecognised labels and
other fields return `invalid_classification`. Check `features.classify_unit` first.

Call `remote.call("bug-api", method, ...)`. Success returns a table with `ok = true`.
Invalid requests return `{ok = false, error = "code"}`.

| Method | Result |
| --- | --- |
| `get_capabilities()` or `get_capabilities(1)` | Mod and contract versions, supported features, query bounds and operation limits including `limits.max_profiles`. |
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
| `player_index` | Pass the initiating player's event index when using a managed team's player grants. |
| `single_wander` | With `allow_wander`, also accept a compound command containing exactly one matching wander. Defaults to false. |
| `allow_wander` | Defaults to false. Opt in to accept the standard solo wander pattern. Scripts can issue the same pattern. |

Grouped, distracted, inactive or already reserved units are excluded. Factorio may
give a previously idle unit a wander command within a few ticks. With the default
settings, that ends its reservation. Check the current operation before relying on it.

## Manage a swarm

Use these calls with the operation ID from a reservation. Inspect or configure a
reserved, scheduled or moving group. Split and merge before scheduling.

| Call | Result |
| --- | --- |
| `get_swarm(owner, id)` | Returns `operation` and a live `swarm` with mean position `center`, outermost distance `radius`, `farthest_id` and `counts` by prototype. |
| `split_swarm(owner, id, selection)` | Returns the remaining `operation` and a new `child`. Select specific member IDs or a number of bugs to separate. |
| `merge_swarms(owner, id, donor_id, max_distance)` | Transfers the donor's members into `operation`. Optionally limit centre distance to 0–256 tiles. |
| `configure_swarm(owner, id, options)` | Sets a survival threshold and optional replacement budget for the current roster. Pass `false` to restore strict handling. |

**Example** — Keep a group of six moving while at least two survive. Recruit up to
four replacements over the trip, keeping two eligible locals free at each search.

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

**Splitting and merging.** For a numeric split, the outermost bug and its closest
neighbours form the child. Ties use the lower unit ID. Both groups must keep at
least one bug. The child inherits the original deadline. Merging requires the same
owner, team, surface and wander setting. The combined group keeps the earlier
deadline and higher `leave` value. The donor ends as `merged` with `merged_into` set
to the receiving ID. Edited groups resume with their exact IDs. These calls issue
no orders and release no members into the recruitment pool.

**Calling for reinforcements.** In 1.3.0, set `manual = true` with a replacement
budget to wait for `request_reinforcements(owner, id)`. Success queues one search
for one missing type. Check the operation's `resilience.added` for the result.
`no_replacements` means there is no eligible vacancy or the group is returning.
`refill_busy` means a request is pending or cooling down. A non-boolean mode
returns `invalid_manual`. Omit manual mode for automatic searches. Set
`visible_to` to an existing force name to require live visibility before adding
a replacement and stop recruitment on the return leg. An unknown force returns
`invalid_force`. Keep permissions and cooldowns in the calling mod.

**Surviving losses.** By default a removed member ends the operation. Set
`min_survivors` from 1 to the current size to continue after removals. Dropping below
it ends the operation immediately on detection, even with replacements available.
Transfers and loss of group control end the operation.

**Keeping a squad moving** · With Bug API 1.3.1 or later, check
`get_capabilities().release_stragglers` before passing `release_stragglers = true`
to `configure_swarm`. For area reservations using `issue_orders` or `schedule_orders`,
a bug that becomes busy before launch or leaves the group is released. The API
leaves its new orders alone. The original `min_units` applies at departure, and
`min_survivors` and the recall threshold still apply during travel. Read
`operation.resilience.detached` for the count. These departures do not consume
replacements. The flag defaults to false. Exact selections, basic moves and
expeditions keep strict handling. Non-boolean values return
`invalid_release_stragglers`.

Recruit away from active combat when queuing several departures. A native
attack distraction can claim a waiting unit even with wanderers enabled.
Use the operation outcome and detached count to check delivery. Damage to a
target can also come from a unit acting independently.

- Omit `replacements` or use zero to continue with survivors alone. A budget of
  1–100 requires a search `radius` of 0.01–256 tiles around the survivors' centre.
  This explicitly allows new members even for an original exact-ID reservation.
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

## Move a swarm

Start with an operation in the `reserved` state. Pass a point on its current surface.
Both single units and groups use the same calls.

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

Advanced orders form around the member nearest the centre. Dispersed groups
have up to 45 ticks to close ranks before departure. Factorio moves each unit
from its current position. `movement.center` is the last sampled mean member
position during travel, and `forming` and `checking` indicate a muster or path check.
A rally point is a target, separate from the current swarm position.

In 1.3.1, advanced orders keep members focused on the route while forming or
regrouping. Nearby enemies can still damage them. Use `attack_area` at a stop
to engage targets there. The API releases control if another script takes over
the group.

### How swarms handle obstacles

Factorio steers the units. Bug API checks the members every ten ticks. A group
following a detour may need to move away from its destination first. Advanced
orders now give it time to do that while the group keeps reaching new positions.
If Factorio is still finding a path, the API allows up to one extra stall interval.
The travel timeout, recall timer and reservation deadline still apply.

- **Exact destination** · Leave `fallback_radius` at zero to keep the goal fixed.
  The arrival radius still applies. A preview checks clearance at the first stop,
  using the member with the largest collision box.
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

**Read the result.** Poll `get_operation` and inspect `operation.movement` for
`waypoint`, `legs`, `arrived`, `retries` and `deadline`. Compare `requested` with
`target` to see whether the destination changed. A fallback may shift the
target by up to `fallback_radius` tiles. Arrival is measured from that target.
Since 1.2.0, `path_checks` counts reachability requests and `path_adjustments`
counts checked approaches actually used on this route. Both can be zero on a
successful trip. Use `operation.state` to confirm completion.

**Movement diagnostics** · In 1.4.0, check `get_capabilities().movement_diagnostics`.
Read these optional ticks on `operation.movement` during travel.

| Field | What it measures |
| --- | --- |
| `leg_started` | Start of this leg, including formation. A new stop, redirect or return starts a new leg. Retries keep the original tick. |
| `sampled_tick` | Last squad centre sample. Samples pause while the squad holds or attacks. |
| `last_motion_tick` | Last time the sampled centre moved at least one tile from the previous movement sample. A roster change resets the measurement point. |

If `leg_started` exists and `last_motion_tick` is absent, no such movement has
been observed yet. Older in-flight saves may lack the start tick. Movement can
include a detour or regrouping. Check arrivals separately.

**Release.** Completion, cancellation or timeout disbands the API group and leaves
survivors alive. A changed group command or extra member causes Bug API to yield
control. Identical replacement commands cannot always be distinguished. Use
`cancel_operation` to stop a trip. Withdraw scheduled orders before suspending.

## Advanced orders

Use a plan when a group needs several temporary jobs. Start with a **reserved**
operation. This example waits one second, goes to a rally point, holds for five
seconds and returns. At 60 updates per second, the recall timer gives the swarm
up to 20 seconds away and the overall deadline allows another 10 seconds to get home.
The reservation must last long enough to cover the delay and trip.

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

| Call | Result |
| --- | --- |
| `preview_orders(owner, id, plan, start)` | Checks the plan, generated destinations and first approach. Returns `orders` and `movement`. |
| `issue_orders(owner, id, plan, start)` | Schedules one reservation. Check `operation.state` for actual departure. |
| `schedule_orders(owner, entries, start, spacing)` | Schedules 1–16 distinct reservations. Each entry is `{id = id, orders = plan}`. Returns `operations` in input order. |
| `withdraw_orders(owner, id)` | Removes pending orders and keeps the reservation. After departure use `return_swarm` or `cancel_operation`. |

**Coordinated departures.** Use an absolute game tick for `start` (default next
tick). Use `spacing = 0` for a shared start or a positive number of ticks between
entries. The whole batch must pass validation before scheduling. Invalid entries
return a one-based `entry` and, where available, `step`. Each swarm is checked again
at launch and can then fail independently. A scheduled reservation still needs
eligible units. For delays, consider the opt-in `allow_wander` setting above.

**Build a plan** with a dense `steps` array of 1–12 entries. Each needs an `action`
and `destination = {x = ..., y = ...}` on the reservation's surface.

| Action | Behaviour after arrival |
| --- | --- |
| `move` | Proceed to the next step. Omit `duration`. |
| `hold` | Stop the group for `duration` ticks. |
| `attack_area` | Request Factorio's area attack around the original destination for `duration` ticks. Set `attack_radius` to 1–64 tiles. Only native hostile targets qualify. |

Duration is 1–216,000 ticks. An early finish of the native area command allows
another attempt at most once per 60 ticks. Set `fallback_radius` for an occupied
approach point. It only shifts the approach. An area attack completing its allotted
time does not guarantee destruction of every target.

Each step accepts the movement settings `radius`, `fallback_radius`, `stall_ticks`
and `retries` above. Use `arrival_percent` (1–100, default 100) to proceed once
that percentage of current members arrives, rounded up. All members still belong
to the swarm. Set `travel_timeout` to cap the approach, excluding the action.

**Squad departures · experimental**

From 1.7.0, check `get_capabilities().squad_departure` before adding
`squad = {formation = "column", preferred_size = 25, spacing = 30}` to the
first native step. Leave it out for ordinary movement. Invalid fields, later
steps and combinations with custom routing return `invalid_squad`.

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

**Navigation profiles · experimental**

From 1.5.0, check `get_capabilities().navigation_modes` for a table of supported
names before setting `navigation` on a step. A preview validates the option
without starting a search.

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

**Regional routes**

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

**Local recovery**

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

| Plan option | Behaviour |
| --- | --- |
| `cycles` | Repeat the sequence 1–16 times. Default 1. |
| `return_home` | Return after the final cycle. Otherwise release the group there. |
| `home_radius` | Require all survivors to reach this radius (2–64 tiles) around the first member's departure point. Defaults to the active step's radius. |
| `recall_after` | Automatically recall this many ticks after the scheduled start. Leave time for the return before the deadline. |
| `recall_below` | Recall when membership falls below this number. Enable survival first and keep its minimum below this threshold. Losing too many still ends the operation. |
| `on_failure` | Default `"fail"`. Use `"return"` to attempt recall after a stall, travel timeout or blocked onward route. Lost ownership always ends control. |
| `timeout` | Hard limit from scheduled start, including the return trip. Expiry releases the group. The original reservation deadline always applies. |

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

### Tactical combat

From 1.8.0, check `get_capabilities(1).tactical_combat` before including a
`tactics` table on an `attack_area` step. Omit the table to keep native area
attacks. For example, `tactics = {mission = "defend", personality = "protective"}`
keeps intercepts close to the guard point. Normal attack permission is required.

| Option | Effect |
| --- | --- |
| `mission` | Required. `attack` favours turrets and nests. `defend` favours approaching units. `escort` favours nearby threats and ignores spawners by default. Move the escort point with `redirect_guard`. |
| `personality` | `balanced` by default. Aggressive favours priority over distance. Cautious and defensive withdraw earlier. Protective and territorial limit pursuit. Coordinated tries a flank. Guerrilla also withdraws after 300 ticks on site. Overwhelming requires local strength. Use lowercase names. |
| `risk` | 1–20 threat points per surviving member before recall, or 0 to disable threat recall. A unit scores 1, a turret scores 4 if active and 1 otherwise. This estimates danger without checking ammunition. |
| `priorities` | Override weights for `turret`, `unit`, `spawner` or `production` from 0 (ignore) to 100. Production targets include furnaces, drills and assemblers on Attack only. |
| `roles` | Up to 16 unit prototype names mapped to role strings. Scouts and tanks depart first in split formations, support and reserve last. Flankers request a side approach. A ranged majority tries to maintain firing distance. Roles never grant abilities. |
| `flank` | Set true to request a side approach when space allows. |
| `breach` | Set true on Attack only to permit targeting a hostile wall on the line to a selected enemy. Off by default. |

Only managed groups on site evaluate targets. Each pass considers up to 48 hostile
candidates inside the mission radius and within 24 tiles of the group centre.
In 2.0.0, at least one member's weapon must allow the target prototype.
The same check applies to breaching a wall. An incompatible enemy still counts
towards threat. The group reassesses when a member leaves or a replacement joins.
This check uses explicit ammo target filters. It cannot guarantee a clear shot
or damage through resistance.
New decisions normally take place every 60 ticks. Checks for lost targets run
on the operation schedule. Either force's friendship or ceasefire disqualifies
the target. Neutral entities are excluded. A role or position is a group-level
preference. Wall checks estimate cover, and physical pathing and projectiles
remain under Factorio's control. After release, vanilla AI and diplomacy apply.
Set mutual friendship for lasting peace.

Read `operation.orders.combat` for the latest mission, personality, role counts,
threat, target category, decision, tick and number of choices. A risk withdrawal
sets `recall_reason` to `risk`. Invalid combinations return `invalid_tactics`
before scheduling. No external combat mod is required.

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

From 1.9.0, use your mod name as `owner`. Check `get_capabilities(1).features`
before calling a new method. Register once during initialisation or configuration
changes. Each owner has up to 32 species and 32 behaviours. Use 1–64 letters,
digits, dots, underscores or hyphens for each name. Pass `false` as the final
registration argument to remove an entry. Removing the owner clears its catalog.

- `register_species(owner, name, members)` maps 1–16 unit prototype names to
  classification overrides. For example, use `{["small-biter"] = {role = "guard"}}`.
  The registration name supplies the species. `get_species(owner, name)` returns
  `members` with the current prototype data and overrides.
- `register_behaviour(owner, name, profile)` accepts a nonempty selection of
  `navigation`, `retries`, first-step `squad`, attack-step `tactics` and a
  registered `species` name. `get_behaviour(owner, name)` returns `profile`.
  Set `behaviour` on the order plan. Each explicit step setting replaces the
  corresponding default. The species restricts membership at planning time and
  supplies default tactical roles. Existing plans keep their resolved settings.
- Possible errors include `invalid_owner`, `invalid_name`, `catalog_limit`,
  `invalid_species`, `unknown_species`, `species_unavailable`, `species_mismatch`,
  `invalid_behaviour`, `unknown_behaviour` and `behaviour_unavailable`.

Set `notify = true` on a plan to receive the public `bug-api-operation-changed`
event via `script.on_event`. Filter by `owner` and `id`. The event also carries
`changed` (tick), `phase`, `step`, `cycle` and an optional final `reason`.
Events report scheduling, withdrawal, observed phase changes and final states.
Several transitions can occur between checks. Read `get_operation` for current
state. Up to 16 notifications dispatch every three ticks. A full 256-entry queue
drops new entries. Inspect `pending_notifications` and `missed_notifications`
in `get_status()`. Non-boolean values return `invalid_notify`.

### Regional memory

Check `regional_memory` and opt in per order with `intelligence = {scope = "team"}`.
Use `squad` for that operation alone, `colony` with a named `colony`, or
`allies` with the other force's name in `ally`. Both sides must select the
same pair and maintain mutual friendship. The owner, surface and optional
`visible_to` force separate channels. If specified, that force must have the
chunk charted. Hidden surfaces are excluded. Invalid options return
`invalid_intelligence`. Regions store observed activity for 1,800 ticks with
linear decay and a global cap of 256 chunks. Expired records are ignored
immediately and swept in batches. See `orders.intelligence` for scope, samples
and reads, and `get_status().memory_regions` for allocated records.

Regional routes with memory enabled can reuse directions from a nearby path
to the same destination. The planner tests every segment again. It can keep
a clear suffix when a crossing changes. `movement.field_hit` identifies a
shared route and `rejoined` identifies a successful repair. The planner
tries to avoid intermediate chunks with recent combat losses, observed threats,
failed approaches or congestion. Successful arrivals and friendly presence
reduce that penalty. `avoided` counts skipped samples. Native movement remains
available if the planner cannot find an alternative within its budget.

## Team policies

A team policy applies to **one source force across all surfaces**. It reserves
that force's Bug API commands for one integrating mod. Other teams keep their
existing behaviour. Configure it before reserving units.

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

Here each player on the existing `player` team may move bugs on the selected
surface. A command blocks everyone from ordering that source for 30 seconds
and its sender for 60 seconds at 60 UPS. Other sources can still receive orders.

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

Use `get_team_status(owner, force, player_index)` for `managed`, `operations`,
`capacity` and the earliest `ready_tick`. The player argument is optional.
Managed teams also report `max_units`, `max_active`, `max_reserved`, `admins_only`,
`allow_move`, `allow_attack`, `allow_automation` and `allow_expansion`. These describe
the policy. Use a preview with the actual player and surface to check a specific
request.

An accepted dispatch starts the cooldown. For future orders, the cooldown
counts from the scheduled start. Cancellation and withdrawal do not refund it. A batch cannot consume
the same active cooldown twice. Recalls remain available.

Use `set_team_policy(owner, force, options)` to replace a policy. Identical settings
keep existing operations. Changed permissions, disconnects, team changes or
lost admin rights end affected work at the next check. Pass `false` to remove
the policy and restore ordinary API access. Installing the first policy on a
busy source returns `team_busy`. Supply the actual event player index. Your
integration must authorise configuration, bind operation IDs to their callers
and enforce visibility. Mod names are cooperative identifiers.

Surface permissions follow the original surface when it is renamed. Use its new
name for subsequent calls. A different surface with the old name needs its own grant.

## Evolution

Since 1.3.0, `taper` (0–1, default 0) gradually reduces timed and pollution growth
near the upper bound, or decay near the lower bound. Nest losses remain independent.
Use `invalid_taper` to detect an out-of-range value.

Call `set_evolution(owner, force, surface, options)` with existing names. This
controls the actual evolution value of that pair. Assign only one evolution
controller to a pair. An update replaces any intervening engine or script changes.

| Setting | Behaviour |
| --- | --- |
| `initial`, `minimum`, `maximum` | Start at the current value unless supplied. Bounds default to 0 and 1. |
| `per_minute` | Change per 3,600 ticks. Negative rates allow decay. |
| `per_pollution`, `position` | Multiply a single sampled chunk's pollution by the rate per minute. A nonzero rate requires a position. |
| `per_nest_lost` | Change per unit-spawner death on that team and surface since the last update. Silent removal does not count. |
| `interval` | Minimum gap of 60–216,000 ticks. Default 300. |

Rates default to zero and each accepts −1 to 1. For example,
`{minimum = 0.1, maximum = 0.7, per_minute = 0.002, per_nest_lost = 0.01}`
adds 0.002 each minute and 0.01 per lost nest. The bounds apply when the API
writes. Native evolution can drift between checks. Pass `false` to stop writes
and let Factorio continue from the current value.

## Expansion

Since 1.3.0, optional integer gates `min_population` and `min_pollution` (0–1,000,000)
and `min_evolution` (0–100 percent) default to zero. Population uses the local
limit radius and must stay below the upper limit. Pollution is sampled at the origin.
Checks run before dispatch and settlement. Inspect `low_population`, `low_pollution`
and `low_evolution` for unmet conditions. Invalid fields return `invalid_<field>`.

Call `set_expansion(owner, force, surface, options)` to send independent groups
from one existing nest. Provide `origin = {x = ..., y = ...}` within two tiles
of the source nest and a unit-spawner prototype such as `spawner = "biter-spawner"`.
Only enable this for a force whose units may be spent on new nests.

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

On a managed team, setup checks the permitted surfaces and the requested maximum
against the team limits. An invalid configuration returns `surface_denied`,
`unit_limit` or `team_limit` without replacing a valid profile. Temporary capacity
and cooldown checks still run at dispatch.

Construction requires generated terrain, a clear site and eligible arrivals.
Checks run at dispatch and again before building. Success converts one recruited
unit into one spawner. Survivors are released. Native spawning and expansion
continue independently. These thresholds only gate Bug API expeditions.

Use `get_profile(owner, force, surface)` for `current`, `evolution` and `expansion`.
Check `pending` for the operation ID, `reason` for the last outcome and `built`
for successful settlements. Cancel or recall pending work before editing a busy
profile. Pass `false` to disable future attempts. Reapply expansion after changing
its team policy. Existing nests stay in the world.

Up to 30 force/surface pairs share a round-robin schedule. One pair is checked
every two ticks while profiles exist. Intervals can run up to one rotation late.
No profiles are installed automatically.

## Integration diagnostics

Use `get_diagnostics(owner)` for a snapshot of your integration. The supplied
mod name must be active or the call returns `invalid_owner`. Results include
`tick`, `active`, `members`, `waiting` (queued or scheduled), `detached`,
`searches`, `cache_hits`, `repairs`, `rejoined`, `avoided` and the number of
registered `species` and `behaviours`. Movement counters cover current legs
only. The call does not check or change orders. Use `get_status()` for shared
totals. Keep polling infrequent and use events for mission transitions.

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
`unit_ids`, `count`, `created` and `expires`. The `reserved`, `scheduled` and `moving` states hold bugs. Other active
states are `queued` and `suspended`. Finished records have a `finished` tick, final state
(`completed`, `cancelled`, `expired`, `merged` or `failed`) and, where applicable, a `reason`.
Historical IDs refer to the former selection.

## Limits and errors

- The save holds up to 64 active operations and the last 64 finished records across
  all integrations. Up to four queue attempts run every ten ticks. The oldest attempt
  goes first, then priority, then operation ID. Immediate requests bypass the queue.
- By default, losing a member or its availability ends the reservation. Background
  checks are staggered over ten ticks. A missing integration, force, surface or
  prototype can also end a request. Upgrades retain 0.1.0 unit IDs, 0.2.0 reservations,
  0.3.0 routes, 0.4.0 swarm policies, 0.5.0 orders and team profiles from 0.6.0 and 0.7.0.
- For `invalid_split`, use a non-empty subset of unique member IDs or a smaller
  positive integer. For `incompatible_swarms`, check both IDs and scopes. For
  `too_far`, check centre distance. A combined group above 100 returns `invalid_size`.
- Check policy settings for `invalid_min_survivors`, `invalid_replacements`,
  `invalid_radius` or `invalid_leave`. Disable an existing policy for `policy_active`.
  The terminal reason `below_minimum` means too few members survived.
- Up to four movement starts or route changes can run per tick across all mods.
  Scheduled launches also share a 160-member budget per tick. Large orders
  queue in order of start tick and operation ID. For
  `movement_limit` or `operation_busy`, try again on a later tick. Group event
  handlers can receive `operation_busy` while the API is changing membership.
  Automatic route changes wait for a free slot. A blocked manual recall leaves the
  existing route in place and does not use a movement slot.
  Check for `not_moving`, `movement_active` or `already_returning`.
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

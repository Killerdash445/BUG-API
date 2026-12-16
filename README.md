# BUG-API
Factorio Bug Pathfinding and Control API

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

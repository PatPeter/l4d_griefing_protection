# L4D Griefing Protection

A SourceMod plugin for Left 4 Dead 2 (L4D1 should work, minus the L4D2-only Jockey/Charger parts).
When a survivor falls into a death zone, the death is cancelled and the survivor is teleported
to the nearest standing teammate. Every death fall is also classified, so admins can see who
jumped on purpose and who was taken off by a Jockey or Charger.

Requires **left4dhooks**.

## What counts as a death fall

- The map's death-fall camera turns on for the survivor (`L4D_OnFatalFalling`). The survivor
  is caught in mid-air, before they land.
- Fall damage greater than `survivor_incap_max_fall_damage` (the game kills instead of
  incapping above this).
- A `trigger_hurt` that would kill the survivor while they are in the air (kill volumes
  under cliffs and below the map).

## How the cause is decided

| Cause | When |
|---|---|
| `infected` | Pinned at that moment (Jockey ride, Charger carry/pummel, Smoker, Hunter), or hit, flung, staggered or grabbed by an SI up to `_window` seconds before leaving the ground |
| `teammate` | Shoved, staggered, flung or shot by another survivor in that same window |
| `ledge` | Fell from a ledge hang |
| `self` | None of the above. They jumped or walked off on purpose. The log says which. |

If both an SI and a teammate touched them, the more recent one counts.

**Charger kills are allowed.** If a Charger is carrying or pummelling the survivor, or hit,
impacted or flung them (for example a ricochet off the map at the start of The Parish) within
`_window` seconds before they left the ground, the fall is let through and the survivor dies. It is
still logged, with `allowed (Charger kill)`. Set `l4d_griefing_protection_charger_allow 0` to
teleport these survivors too.

Pinned survivors are released first (`L4D2_Jockey_EndRide` / `EndCarry` / `EndPummel`), so
the Jockey or Charger keeps falling alone.

## Output

- Server console: always, one line per death fall.
- `logs/l4d_griefing_protection.log`: one line per death fall plus kicks and bans, with SteamID and map.
- Players: `_notify` (client console by default).
- `sm_griefing_protection_status` (admin): what the plugin knows about each survivor.

## ConVars

Written to `cfg/sourcemod/l4d_griefing_protection.cfg` on first load.

| ConVar | Default | Meaning |
|---|---|---|
| `l4d_griefing_protection_enable` | `1` | Master switch |
| `l4d_griefing_protection_self` | `1` | Self jump: 0 = let them die, 1 = teleport |
| `l4d_griefing_protection_infected` | `1` | Taken or knocked off by SI: 0 = let them die, 1 = teleport |
| `l4d_griefing_protection_teammate` | `1` | Knocked off by a survivor: 0 = let them die, 1 = teleport |
| `l4d_griefing_protection_ledge` | `1` | Fell from a ledge hang: 0 = let them die, 1 = teleport |
| `l4d_griefing_protection_charger_allow` | `1` | Let a Charger kill happen (no teleport) if a Charger carried, pummelled, hit or ricocheted the survivor within `_window` seconds of them leaving the ground |
| `l4d_griefing_protection_window` | `3.0` | Seconds before leaving the ground in which an SI/teammate hit still counts |
| `l4d_griefing_protection_fallback` | `1` | No teammate to go to: 1 = put them back where they last stood, 0 = let them die |
| `l4d_griefing_protection_immunity` | `1.5` | Seconds of fall/trigger_hurt immunity after a teleport |
| `l4d_griefing_protection_notify` | `1` | 0 = off, 1 = client console, 2 = chat |
| `l4d_griefing_protection_log` | `1` | Write the log file |
| `l4d_griefing_protection_self_damage` | `0` | Damage dealt to a human self-jumper after the teleport (0 = off) |
| `l4d_griefing_protection_self_kick` | `0` | Kick a human self-jumper after the teleport. A bot takes over the survivor. |
| `l4d_griefing_protection_self_ban` | `0` | Ban a human self-jumper for this many minutes (0 = off, overrides kick) |

The punishments only apply to the `self` cause and to humans, never to bots.

## Build

`./build.sh` compiles, copies the plugin to the server and reloads it. `./build.sh --no-push`
only compiles.

Because the name has no `l4d2_` prefix, `build.sh` pushes to and reloads on **both** the L4D2 server
(`left4dead2`) and the L4D server (`left4dead`). It always compiles with the L4D2 server's compiler and
includes. `SERVER_SM=/path/to/addons/sourcemod` pushes to that one server only; `SERVER_SCREEN=name`
names its screen session.

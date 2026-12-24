# CLAUDE.md

## Project Overview

A SourceMod plugin for L4D2 (`addons/sourcemod/scripting/l4d_griefing_protection.sp`, one file,
needs left4dhooks). It cancels survivor death falls by teleporting the survivor to a teammate. It
labels each fall as self / infected / teammate / ledge and can punish self-jumps with damage, a
kick or a ban (all off by default). A similar plugin was removed from AlliedModders (thread
p=2688328, which can't be fetched automatically), so this one was written from scratch.

## Build

`./build.sh` compiles with the server's own `spcomp`/`spcomp64`, copies the `.smx` to the
server, and types `sm plugins reload l4d_griefing_protection` into the `left4dead2` screen
session. `--no-push` compiles only. `.gitignore` is a whitelist: add new tracked files to it.

Because the name has no `l4d2_` prefix, `build.sh` pushes to and reloads on **both** the L4D2 server
(`left4dead2`) and the L4D server (`left4dead`). It always compiles with the L4D2 server's compiler and
includes. `SERVER_SM=/path/to/addons/sourcemod` pushes to that one server only; `SERVER_SCREEN=name`
names its screen session.

## How it works

- Death fall triggers: `L4D_OnFatalFalling` (death-fall camera, mid-air; return Plugin_Handled
  blocks the camera), DMG_FALL above `survivor_incap_max_fall_damage` (from the server binary:
  "Taking falling damage greater than this will kill survivors outright"), or a lethal
  `trigger_hurt*` while airborne. The last two are caught in SDKHooks OnTakeDamage.
- Cause tracking: `player_hurt`, `player_shoved`, the SI grab events (`jockey_ride`,
  `charger_carry_start`, `charger_pummel_start`, `charger_impact`, `tongue_grab`,
  `lunge_pounce`), and left4dhooks `L4D2_OnStagger_Post` / `L4D2_OnPlayerFling_Post` stamp
  the last SI or teammate interaction. `OnPlayerRunCmdPost` records the last on-ground time and
  position, and whether IN_JUMP was held on the first airborne tick.
- Charger exception (`_charger_allow`, default on): `MarkInfected` also stamps
  `g_fLastChargerTime` when the attacker's `m_zombieClass` is 6 (Charger). `IsChargerFall` is true
  for a current carry/pummel or a Charger touch within `_window` of the last on-ground time. Such
  falls are not teleported, so the survivor dies.
- Pin netprops (`m_jockeyAttacker`, `m_carryAttacker`, `m_pummelAttacker`, `m_tongueOwner`,
  `m_pounceAttacker`) are checked at decision time, then released before teleporting.
- The "voluntary fall scream" idea was checked: the game files only have the generic
  `*_DeathScream*` lines, and no concept is unique to voluntary jumps, so it isn't used.

## Unverified assumptions (test in-game)

- That teleporting from inside `L4D_OnFatalFalling` / OnTakeDamage is safe, and that
  `SetClientViewEntity(client, client)` undoes a camera that has already turned on.
- That the left4dhooks EndRide/EndCarry/EndPummel natives cleanly free a survivor in mid-air.
- How a ledge-hang fall kills (it may not go through OnTakeDamage at all).
- The trigger_hurt check (lethal damage + airborne) may miss maps whose kill volume reaches the
  ground, or catch a non-fall hazard that hits someone in mid-jump.

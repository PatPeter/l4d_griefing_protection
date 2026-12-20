/**
 * L4D Griefing Protection
 *
 * When a survivor falls into a death zone (a fatal fall, a map's death-fall camera,
 * or a trigger_hurt kill volume while airborne), the death is cancelled and the
 * survivor is teleported back up to a teammate.
 *
 * Each fall is classified so admins can tell griefing from bad luck:
 *   self      - nobody touched them: they jumped or walked off on purpose
 *   infected  - a Jockey/Charger/Smoker/Hunter had them pinned, or an SI hit,
 *               flung or staggered them just before they left the ground
 *   teammate  - another survivor shoved, staggered or shot them just before
 *   ledge     - they let go of / fell from a ledge hang
 *
 * Requires left4dhooks.
 */
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>

#define PLUGIN_VERSION "1.1"
#define PLUGIN_PREFIX  "[Griefing Protection]"
#define LOG_FILE       "logs/l4d_griefing_protection.log"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3
#define ZC_CHARGER    6

enum FallCause
{
	Cause_Self = 0,
	Cause_Infected,
	Cause_Teammate,
	Cause_Ledge,
	Cause_Count
}

static const char g_sCauseName[Cause_Count][] = { "self", "infected", "teammate", "ledge" };

public Plugin myinfo =
{
	name        = "L4D Griefing Protection",
	author      = "unigamia",
	description = "Saves survivors from death falls and tells self-jumps apart from SI/teammate pushes",
	version     = PLUGIN_VERSION,
	url         = ""
};

ConVar g_cvEnable;
ConVar g_cvAction[Cause_Count];
ConVar g_cvWindow;
ConVar g_cvNotify;
ConVar g_cvLog;
ConVar g_cvImmunity;
ConVar g_cvFallback;
ConVar g_cvSelfDamage;
ConVar g_cvSelfKick;
ConVar g_cvSelfBan;
ConVar g_cvChargerAllow;
ConVar g_cvIncapMaxFall;   // game ConVar survivor_incap_max_fall_damage

// Per-client tracking
float g_fLastGround[MAXPLAYERS + 1];      // last tick the survivor was on the ground
float g_vLastGroundPos[MAXPLAYERS + 1][3];
bool  g_bJumpedOff[MAXPLAYERS + 1];        // pressed jump on the tick they left the ground
float g_fLastSITime[MAXPLAYERS + 1];
int   g_iLastSIUser[MAXPLAYERS + 1];       // userid
char  g_sLastSIHow[MAXPLAYERS + 1][32];
float g_fLastMateTime[MAXPLAYERS + 1];
float g_fLastChargerTime[MAXPLAYERS + 1];  // last Charger hit/impact/carry/fling
int   g_iLastChargerUser[MAXPLAYERS + 1];
int   g_iLastMateUser[MAXPLAYERS + 1];
char  g_sLastMateHow[MAXPLAYERS + 1][32];
float g_fProtectUntil[MAXPLAYERS + 1];     // ignore fall/trigger damage until then
bool  g_bOnGround[MAXPLAYERS + 1];
float g_fLastUnsaved[MAXPLAYERS + 1];      // last death fall we let through

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2 && GetEngineVersion() != Engine_Left4Dead)
	{
		strcopy(error, err_max, "This plugin only supports Left 4 Dead and Left 4 Dead 2.");
		return APLRes_SilentFailure;
	}
	return APLRes_Success;
}

public void OnPluginStart()
{
	CreateConVar("l4d_griefing_protection_version", PLUGIN_VERSION, "Plugin version", FCVAR_DONTRECORD);

	g_cvEnable = CreateConVar("l4d_griefing_protection_enable", "1",
		"Master switch.", 0, true, 0.0, true, 1.0);
	g_cvAction[Cause_Self] = CreateConVar("l4d_griefing_protection_self", "1",
		"Survivor jumped or walked off by themself: 0 = let them die, 1 = teleport to a teammate.", 0, true, 0.0, true, 1.0);
	g_cvAction[Cause_Infected] = CreateConVar("l4d_griefing_protection_infected", "1",
		"Survivor was taken or knocked off by special infected: 0 = let them die, 1 = teleport to a teammate.", 0, true, 0.0, true, 1.0);
	g_cvAction[Cause_Teammate] = CreateConVar("l4d_griefing_protection_teammate", "1",
		"Survivor was shoved/staggered/shot off by another survivor: 0 = let them die, 1 = teleport to a teammate.", 0, true, 0.0, true, 1.0);
	g_cvAction[Cause_Ledge] = CreateConVar("l4d_griefing_protection_ledge", "1",
		"Survivor fell from a ledge hang: 0 = let them die, 1 = teleport to a teammate.", 0, true, 0.0, true, 1.0);
	g_cvWindow = CreateConVar("l4d_griefing_protection_window", "3.0",
		"Seconds before leaving the ground in which an SI/teammate hit still counts as the cause of the fall.", 0, true, 0.0, true, 30.0);
	g_cvNotify = CreateConVar("l4d_griefing_protection_notify", "1",
		"Tell players about a rescued fall: 0 = off, 1 = client console, 2 = chat.", 0, true, 0.0, true, 2.0);
	g_cvLog = CreateConVar("l4d_griefing_protection_log", "1",
		"Write every death fall to " ... LOG_FILE ... ": 0 = off, 1 = on.", 0, true, 0.0, true, 1.0);
	g_cvImmunity = CreateConVar("l4d_griefing_protection_immunity", "1.5",
		"Seconds of fall/trigger_hurt immunity after a teleport.", 0, true, 0.0, true, 10.0);
	g_cvChargerAllow = CreateConVar("l4d_griefing_protection_charger_allow", "1",
		"Let a fall kill the survivor if a Charger carried, pummelled, hit or ricocheted them within _window seconds of leaving the ground: 0 = no (teleport as usual), 1 = yes.", 0, true, 0.0, true, 1.0);
	g_cvFallback = CreateConVar("l4d_griefing_protection_fallback", "1",
		"No teammate to teleport to: 0 = let them die, 1 = put them back where they last stood.", 0, true, 0.0, true, 1.0);

	g_cvSelfDamage = CreateConVar("l4d_griefing_protection_self_damage", "0",
		"Damage dealt to a human who jumped/walked off on purpose, after the teleport (0 = off).", 0, true, 0.0);
	g_cvSelfKick = CreateConVar("l4d_griefing_protection_self_kick", "0",
		"Kick a human who jumped/walked off on purpose, after the teleport; a bot takes over the survivor: 0 = off, 1 = on.", 0, true, 0.0, true, 1.0);
	g_cvSelfBan = CreateConVar("l4d_griefing_protection_self_ban", "0",
		"Ban a human who jumped/walked off on purpose for this many minutes, after the teleport (0 = off). Overrides _self_kick.", 0, true, 0.0);

	AutoExecConfig(true, "l4d_griefing_protection");

	HookEvent("player_hurt",          Event_PlayerHurt);
	HookEvent("player_shoved",        Event_PlayerShoved);
	HookEvent("jockey_ride",          Event_SIGrab);
	HookEvent("charger_carry_start",  Event_SIGrab);
	HookEvent("charger_pummel_start", Event_SIGrab);
	HookEvent("charger_impact",       Event_SIGrab);
	HookEvent("tongue_grab",          Event_SIGrab);
	HookEvent("lunge_pounce",         Event_SIGrab);
	HookEvent("round_start",          Event_RoundStart, EventHookMode_PostNoCopy);

	RegAdminCmd("sm_griefing_protection_status", Cmd_Status, ADMFLAG_GENERIC,
		"Show what the plugin currently knows about each survivor.");

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
			OnClientPutInServer(i);
	}
}

public void OnConfigsExecuted()
{
	g_cvIncapMaxFall = FindConVar("survivor_incap_max_fall_damage");
}

public void OnClientPutInServer(int client)
{
	ResetClient(client);
	SDKHook(client, SDKHook_OnTakeDamage, OnTakeDamage);
}

void ResetClient(int client)
{
	g_fLastGround[client]   = GetGameTime();
	g_vLastGroundPos[client][0] = 0.0;
	g_vLastGroundPos[client][1] = 0.0;
	g_vLastGroundPos[client][2] = 0.0;
	g_bJumpedOff[client]    = false;
	g_fLastSITime[client]   = -1000.0;
	g_iLastSIUser[client]   = 0;
	g_sLastSIHow[client][0] = '\0';
	g_fLastMateTime[client] = -1000.0;
	g_fLastChargerTime[client] = -1000.0;
	g_iLastChargerUser[client] = 0;
	g_iLastMateUser[client] = 0;
	g_sLastMateHow[client][0] = '\0';
	g_fProtectUntil[client] = 0.0;
	g_bOnGround[client]     = false;
	g_fLastUnsaved[client]  = -1000.0;
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	for (int i = 1; i <= MaxClients; i++)
		ResetClient(i);
}

// ---------------------------------------------------------------------------
// Tracking: ground contact and who touched whom
// ---------------------------------------------------------------------------

public void OnPlayerRunCmdPost(int client, int buttons)
{
	if (!IsPlayerAlive(client) || GetClientTeam(client) != TEAM_SURVIVOR)
		return;

	bool onGround = (GetEntityFlags(client) & FL_ONGROUND) != 0;
	if (onGround)
	{
		g_fLastGround[client] = GetGameTime();
		GetClientAbsOrigin(client, g_vLastGroundPos[client]);
		g_bJumpedOff[client] = false;
	}
	else if (g_bOnGround[client])
	{
		// First airborne tick: remember whether they jumped or walked off.
		g_bJumpedOff[client] = (buttons & IN_JUMP) != 0;
	}
	g_bOnGround[client] = onGround;
}

void MarkInfected(int victim, int attacker, const char[] how)
{
	if (!IsSurvivor(victim))
		return;
	g_fLastSITime[victim] = GetGameTime();
	if (IsCharger(attacker))
	{
		g_fLastChargerTime[victim] = GetGameTime();
		g_iLastChargerUser[victim] = GetClientUserId(attacker);
	}
	g_iLastSIUser[victim] = (attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker)) ? GetClientUserId(attacker) : 0;
	strcopy(g_sLastSIHow[victim], sizeof(g_sLastSIHow[]), how);
}

void MarkTeammate(int victim, int attacker, const char[] how)
{
	if (!IsSurvivor(victim) || attacker == victim)
		return;
	g_fLastMateTime[victim] = GetGameTime();
	g_iLastMateUser[victim] = GetClientUserId(attacker);
	strcopy(g_sLastMateHow[victim], sizeof(g_sLastMateHow[]), how);
}

void MarkBy(int victim, int attacker, const char[] how)
{
	if (attacker <= 0 || attacker > MaxClients || !IsClientInGame(attacker))
		return;
	int team = GetClientTeam(attacker);
	if (team == TEAM_INFECTED)
		MarkInfected(victim, attacker, how);
	else if (team == TEAM_SURVIVOR)
		MarkTeammate(victim, attacker, how);
}

void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));
	if (victim <= 0 || attacker <= 0)
		return;
	char weapon[32];
	event.GetString("weapon", weapon, sizeof(weapon));
	if (!weapon[0])
		strcopy(weapon, sizeof(weapon), "damage");
	MarkBy(victim, attacker, weapon);
}

void Event_PlayerShoved(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));
	if (victim > 0)
		MarkBy(victim, attacker, "shove");
}

void Event_SIGrab(Event event, const char[] name, bool dontBroadcast)
{
	int attacker = GetClientOfUserId(event.GetInt("userid"));
	int victim = GetClientOfUserId(event.GetInt("victim"));
	if (victim > 0)
		MarkInfected(victim, attacker, name);
}

public void L4D2_OnStagger_Post(int client, int source)
{
	if (source > 0 && source <= MaxClients)
		MarkBy(client, source, "stagger");
}

public void L4D2_OnPlayerFling_Post(int client, int attacker, const float vecDir[3])
{
	MarkBy(client, attacker, "fling");
}

// ---------------------------------------------------------------------------
// Death-fall interception
// ---------------------------------------------------------------------------

// The map's death-fall camera fires while the survivor is still in the air.
public Action L4D_OnFatalFalling(int client, int camera)
{
	if (!g_cvEnable.BoolValue || !IsSurvivor(client) || !IsPlayerAlive(client))
		return Plugin_Continue;

	return HandleDeathFall(client, "fall camera") ? Plugin_Handled : Plugin_Continue;
}

// Backup for falls without a death camera: lethal fall damage on landing, or a
// trigger_hurt kill volume touched while airborne.
Action OnTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	if (!g_cvEnable.BoolValue || !IsSurvivor(victim) || !IsPlayerAlive(victim))
		return Plugin_Continue;

	bool fall = (damagetype & DMG_FALL) != 0;
	bool trigger = IsTriggerHurt(inflictor) || IsTriggerHurt(attacker);
	if (!fall && !trigger)
		return Plugin_Continue;

	// Shortly after a rescue, swallow any landing/trigger damage left over.
	if (GetGameTime() < g_fProtectUntil[victim])
	{
		damage = 0.0;
		return Plugin_Handled;
	}

	if (fall)
	{
		// Fall damage above survivor_incap_max_fall_damage kills instead of incapping.
		float maxFall = g_cvIncapMaxFall != null ? g_cvIncapMaxFall.FloatValue : 200.0;
		bool lethal = damage > maxFall || (IsIncapped(victim) && damage >= float(GetClientHealth(victim)));
		if (!lethal)
			return Plugin_Continue;
		if (HandleDeathFall(victim, "fall damage"))
		{
			damage = 0.0;
			return Plugin_Handled;
		}
		return Plugin_Continue;
	}

	// trigger_hurt: only treat it as a kill zone if it would kill and they're falling.
	if (damage < float(GetClientHealth(victim)) + GetTempHealth(victim))
		return Plugin_Continue;
	if (g_bOnGround[victim] && !IsIncapped(victim))
		return Plugin_Continue;
	if (HandleDeathFall(victim, "trigger_hurt"))
	{
		damage = 0.0;
		return Plugin_Handled;
	}
	return Plugin_Continue;
}

/** Classify, maybe teleport. Returns true if the survivor was saved. */
bool HandleDeathFall(int client, const char[] via)
{
	// A fall we already let through (action 0 / no spot) can fire the camera and then
	// the landing damage: report and punish it only once.
	if (GetGameTime() - g_fLastUnsaved[client] < 5.0)
		return false;

	char who[64];
	FallCause cause = ClassifyFall(client, who, sizeof(who));

	char name[MAX_NAME_LENGTH];
	GetClientName(client, name, sizeof(name));

	// A Charger kill (carry off a ledge, or a ricochet off the map) is a legit play: let it happen.
	int charger = 0;
	bool chargerKill = g_cvChargerAllow.BoolValue && IsChargerFall(client, charger);
	if (chargerKill)
	{
		cause = Cause_Infected;
		if (charger > 0)
			FormatEx(who, sizeof(who), "Charger %N", charger);
		else
			strcopy(who, sizeof(who), "a Charger");
	}

	bool saved = false;
	int target = 0;
	if (g_cvAction[cause].BoolValue && !chargerKill)
	{
		ReleasePins(client);
		target = FindTeleportTarget(client);
		if (target > 0)
		{
			float pos[3];
			GetClientAbsOrigin(target, pos);
			RescueTo(client, pos);
			saved = true;
		}
		else if (g_cvFallback.BoolValue && !IsZeroVector(g_vLastGroundPos[client]))
		{
			RescueTo(client, g_vLastGroundPos[client]);
			saved = true;
		}
	}

	if (!saved)
		g_fLastUnsaved[client] = GetGameTime();

	char what[128];
	switch (cause)
	{
		case Cause_Self:     FormatEx(what, sizeof(what), "%s off on purpose", g_bJumpedOff[client] ? "jumped" : "walked");
		case Cause_Infected: FormatEx(what, sizeof(what), "was taken off by %s", who);
		case Cause_Teammate: FormatEx(what, sizeof(what), "was knocked off by teammate %s", who);
		case Cause_Ledge:    strcopy(what, sizeof(what), "fell from a ledge");
	}

	char result[96];
	if (chargerKill)
		strcopy(result, sizeof(result), "allowed (Charger kill)");
	else if (!saved)
		strcopy(result, sizeof(result), g_cvAction[cause].BoolValue ? "no safe spot, not saved" : "not saved");
	else if (target > 0)
		FormatEx(result, sizeof(result), "teleported to %N", target);
	else
		strcopy(result, sizeof(result), "put back where they last stood");

	char steamId[32];
	if (IsFakeClient(client) || !GetClientAuthId(client, AuthId_Steam2, steamId, sizeof(steamId)))
		strcopy(steamId, sizeof(steamId), "BOT");

	PrintToServer("%s %s (%s) %s [cause=%s, via %s] - %s", PLUGIN_PREFIX, name, steamId, what, g_sCauseName[cause], via, result);
	if (g_cvLog.BoolValue)
	{
		char path[PLATFORM_MAX_PATH], map[64];
		BuildPath(Path_SM, path, sizeof(path), LOG_FILE);
		GetCurrentMap(map, sizeof(map));
		LogToFileEx(path, "[%s] %s (%s) %s [cause=%s, via %s] - %s", map, name, steamId, what, g_sCauseName[cause], via, result);
	}

	if (saved)
		Notify("%s %s %s and was brought back.", PLUGIN_PREFIX, name, what);

	if (cause == Cause_Self && !IsFakeClient(client))
		QueuePunishment(client, saved);

	return saved;
}

/**
 * Self-jump punishments run on the next frame, after the teleport and outside the
 * damage hook. Damage only applies if they were saved (otherwise they're dead).
 */
void QueuePunishment(int client, bool saved)
{
	float dmg = saved ? g_cvSelfDamage.FloatValue : 0.0;
	int banMinutes = g_cvSelfBan.IntValue;
	bool kick = g_cvSelfKick.BoolValue;
	if (dmg <= 0.0 && banMinutes <= 0 && !kick)
		return;

	DataPack pack = new DataPack();
	pack.WriteCell(GetClientUserId(client));
	pack.WriteFloat(dmg);
	pack.WriteCell(banMinutes);
	pack.WriteCell(kick);
	RequestFrame(Frame_Punish, pack);
}

void Frame_Punish(DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	float dmg = pack.ReadFloat();
	int banMinutes = pack.ReadCell();
	bool kick = pack.ReadCell();
	delete pack;

	if (client <= 0 || !IsClientInGame(client))
		return;

	if (dmg > 0.0 && IsPlayerAlive(client))
	{
		// DMG_GENERIC from the world, so OnTakeDamage's fall/trigger checks ignore it.
		SDKHooks_TakeDamage(client, 0, 0, dmg, DMG_GENERIC);
		PrintToServer("%s %N took %.0f damage for jumping off on purpose.", PLUGIN_PREFIX, client, dmg);
	}

	if (banMinutes > 0)
	{
		PrintToServer("%s Banning %N for %d minute(s) for jumping off on purpose.", PLUGIN_PREFIX, client, banMinutes);
		LogPunishment(client, "banned for %d minute(s)", banMinutes);
		BanClient(client, banMinutes, BANFLAG_AUTO, "Griefing: jumped off on purpose",
			"Banned for jumping off on purpose", "l4d_griefing_protection");
	}
	else if (kick)
	{
		PrintToServer("%s Kicking %N for jumping off on purpose.", PLUGIN_PREFIX, client);
		LogPunishment(client, "kicked");
		KickClient(client, "Kicked for jumping off on purpose");
	}
}

void LogPunishment(int client, const char[] format, any ...)
{
	if (!g_cvLog.BoolValue)
		return;
	char what[64], path[PLATFORM_MAX_PATH], steamId[32];
	VFormat(what, sizeof(what), format, 3);
	BuildPath(Path_SM, path, sizeof(path), LOG_FILE);
	if (!GetClientAuthId(client, AuthId_Steam2, steamId, sizeof(steamId)))
		strcopy(steamId, sizeof(steamId), "unknown");
	LogToFileEx(path, "%N (%s) %s", client, steamId, what);
}

FallCause ClassifyFall(int client, char[] who, int maxlen)
{
	who[0] = '\0';

	// 1. Currently pinned by an SI (Jockey ride, Charger carry, Smoker drag...).
	static const char pinProps[][] = { "m_jockeyAttacker", "m_carryAttacker", "m_pummelAttacker", "m_tongueOwner", "m_pounceAttacker" };
	static const char pinNames[][] = { "Jockey", "Charger", "Charger", "Smoker", "Hunter" };
	for (int i = 0; i < sizeof(pinProps); i++)
	{
		if (!HasEntProp(client, Prop_Send, pinProps[i]))
			continue;
		int si = GetEntPropEnt(client, Prop_Send, pinProps[i]);
		if (si > 0 && si <= MaxClients && IsClientInGame(si))
		{
			FormatEx(who, maxlen, "%s %N", pinNames[i], si);
			return Cause_Infected;
		}
	}

	// 2. Let go of a ledge hang.
	if (HasEntProp(client, Prop_Send, "m_isFallingFromLedge") && GetEntProp(client, Prop_Send, "m_isFallingFromLedge"))
		return Cause_Ledge;

	// 3. Hit/flung/staggered just before (or since) leaving the ground.
	float since = g_fLastGround[client] - g_cvWindow.FloatValue;
	bool bySI = g_fLastSITime[client] >= since;
	bool byMate = g_fLastMateTime[client] >= since;

	// Most recent one wins if both happened.
	if (bySI && (!byMate || g_fLastSITime[client] >= g_fLastMateTime[client]))
	{
		DescribeAttacker(g_iLastSIUser[client], g_sLastSIHow[client], "special infected", who, maxlen);
		return Cause_Infected;
	}
	if (byMate)
	{
		DescribeAttacker(g_iLastMateUser[client], g_sLastMateHow[client], "a survivor", who, maxlen);
		return Cause_Teammate;
	}

	return Cause_Self;
}

/**
 * True if a Charger is carrying/pummelling the survivor, or hit, impacted or flung
 * them within _window seconds before they left the ground. charger = that Charger, if known.
 */
bool IsChargerFall(int client, int &charger)
{
	static const char props[][] = { "m_carryAttacker", "m_pummelAttacker" };
	for (int i = 0; i < sizeof(props); i++)
	{
		if (!HasEntProp(client, Prop_Send, props[i]))
			continue;
		int si = GetEntPropEnt(client, Prop_Send, props[i]);
		if (si > 0 && si <= MaxClients && IsClientInGame(si))
		{
			charger = si;
			return true;
		}
	}

	if (g_fLastChargerTime[client] >= g_fLastGround[client] - g_cvWindow.FloatValue)
	{
		charger = GetClientOfUserId(g_iLastChargerUser[client]);
		return true;
	}
	return false;
}

bool IsCharger(int client)
{
	return client > 0 && client <= MaxClients && IsClientInGame(client)
		&& GetClientTeam(client) == TEAM_INFECTED
		&& HasEntProp(client, Prop_Send, "m_zombieClass")
		&& GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_CHARGER;
}

void DescribeAttacker(int userid, const char[] how, const char[] unknown, char[] who, int maxlen)
{
	int attacker = GetClientOfUserId(userid);
	if (attacker > 0)
		FormatEx(who, maxlen, "%N (%s)", attacker, how);
	else
		FormatEx(who, maxlen, "%s (%s)", unknown, how);
}

/** Make any SI holding the survivor let go, so it falls alone. */
void ReleasePins(int client)
{
	int si;
	if (HasEntProp(client, Prop_Send, "m_jockeyAttacker") && (si = GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker")) > 0)
		L4D2_Jockey_EndRide(client, si);
	if (HasEntProp(client, Prop_Send, "m_carryAttacker") && (si = GetEntPropEnt(client, Prop_Send, "m_carryAttacker")) > 0)
		L4D2_Charger_EndCarry(client, si);
	if (HasEntProp(client, Prop_Send, "m_pummelAttacker") && (si = GetEntPropEnt(client, Prop_Send, "m_pummelAttacker")) > 0)
		L4D2_Charger_EndPummel(client, si);
	// A Smoker's tongue breaks on its own once the survivor is teleported away.
}

/** Closest standing, free survivor to where the faller last stood. */
int FindTeleportTarget(int client)
{
	float from[3];
	from = g_vLastGroundPos[client];
	if (IsZeroVector(from))
		GetClientAbsOrigin(client, from);

	int best = 0;
	float bestDist = 0.0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == client || !IsSurvivor(i) || !IsPlayerAlive(i))
			continue;
		if (IsIncapped(i) || !(GetEntityFlags(i) & FL_ONGROUND))
			continue;
		if (L4D_GetPinnedInfected(i) > 0)
			continue;

		float pos[3];
		GetClientAbsOrigin(i, pos);
		float d = GetVectorDistance(from, pos, true);
		if (best == 0 || d < bestDist)
		{
			best = i;
			bestDist = d;
		}
	}
	return best;
}

void RescueTo(int client, const float pos[3])
{
	float dest[3];
	dest = pos;
	dest[2] += 2.0;

	float stop[3];
	TeleportEntity(client, dest, NULL_VECTOR, stop);
	SetEntPropFloat(client, Prop_Send, "m_flFallVelocity", 0.0);
	SetClientViewEntity(client, client);   // in case a death-fall camera already took the view

	g_fProtectUntil[client] = GetGameTime() + g_cvImmunity.FloatValue;
	g_fLastGround[client] = GetGameTime();
	g_vLastGroundPos[client] = dest;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

void Notify(const char[] format, any ...)
{
	int mode = g_cvNotify.IntValue;
	if (mode == 0)
		return;

	char msg[256];
	VFormat(msg, sizeof(msg), format, 2);
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i))
			continue;
		if (mode == 2)
			PrintToChat(i, "%s", msg);
		else
			PrintToConsole(i, "%s", msg);
	}
}

bool IsSurvivor(int client)
{
	return client > 0 && client <= MaxClients && IsClientInGame(client) && GetClientTeam(client) == TEAM_SURVIVOR;
}

bool IsIncapped(int client)
{
	return GetEntProp(client, Prop_Send, "m_isIncapacitated") != 0;
}

bool IsTriggerHurt(int entity)
{
	if (entity <= MaxClients || !IsValidEntity(entity))
		return false;
	char cls[32];
	GetEntityClassname(entity, cls, sizeof(cls));
	return strncmp(cls, "trigger_hurt", 12) == 0;
}

float GetTempHealth(int client)
{
	float buffer = GetEntPropFloat(client, Prop_Send, "m_healthBuffer");
	if (buffer <= 0.0)
		return 0.0;
	ConVar decay = FindConVar("pain_pills_decay_rate");
	float elapsed = GetGameTime() - GetEntPropFloat(client, Prop_Send, "m_healthBufferTime");
	float temp = buffer - elapsed * (decay != null ? decay.FloatValue : 0.27);
	return temp > 0.0 ? temp : 0.0;
}

bool IsZeroVector(const float v[3])
{
	return v[0] == 0.0 && v[1] == 0.0 && v[2] == 0.0;
}

Action Cmd_Status(int client, int args)
{
	float now = GetGameTime();
	ReplyToCommand(client, "%s now=%.1f", PLUGIN_PREFIX, now);
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsSurvivor(i))
			continue;
		ReplyToCommand(client, "  %N: ground %.1fs ago, SI %.1fs ago (%s), teammate %.1fs ago (%s), protected %s",
			i, now - g_fLastGround[i],
			now - g_fLastSITime[i], g_sLastSIHow[i],
			now - g_fLastMateTime[i], g_sLastMateHow[i],
			now < g_fProtectUntil[i] ? "yes" : "no");
	}
	return Plugin_Handled;
}

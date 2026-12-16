#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>

public Plugin myinfo = {
	name = "Atlas Bot Skills",
	author = "RedeEternalBR",
	description = "Teamwork and tricks for TF2 bots: call-outs, taunt interactions, pyro extinguish/Axtinguisher, support self-defense",
	version = "2.0"
};

#define CALL_SPY 0
#define CALL_SENTRY 1

float g_VoiceNext[MAXPLAYERS + 1];
float g_TeamCallNext[4][2];
bool g_UberCalled[MAXPLAYERS + 1];
float g_ReactNext[MAXPLAYERS + 1];        // per human: next taunt reaction
int g_Approach[MAXPLAYERS + 1];           // per bot: userid of the partner-taunting player it is walking to
float g_ApproachUntil[MAXPLAYERS + 1];
int g_PyroTarget[MAXPLAYERS + 1];
int g_PyroMode[MAXPLAYERS + 1];           // 0 none, 1 extinguish a teammate, 2 axe a burning enemy
float g_PyroCheck[MAXPLAYERS + 1];
float g_AirblastNext[MAXPLAYERS + 1];
int g_Attacker[MAXPLAYERS + 1];
float g_HurtTime[MAXPLAYERS + 1];
float g_FightCheck[MAXPLAYERS + 1];
int g_FightTarget[MAXPLAYERS + 1];
int g_NestSentry[MAXPLAYERS + 1];         // per engineer: entref of its finished sentry, 0 while work remains
float g_LastPos[MAXPLAYERS + 1][3];       // where each player was when it last moved 48u
float g_StillSince[MAXPLAYERS + 1];
float g_HealPause[MAXPLAYERS + 1];        // per medic: let go of the patient until this time
float g_StuckSince[MAXPLAYERS + 1];      // per bot: pressing to move without moving since
float g_LastSpot[MAXPLAYERS + 1][3];
float g_SideStep[MAXPLAYERS + 1];         // per bot: strafe direction while wiggling free (0 = none)
bool g_StuckLogged[MAXPLAYERS + 1];
char g_StuckLog[PLATFORM_MAX_PATH];
int g_CheckTarget[MAXPLAYERS + 1];       // per pyro/engineer: userid being spy-checked
float g_CheckUntil[MAXPLAYERS + 1];
float g_CheckNext[MAXPLAYERS + 1];
int g_Abandoned[MAXPLAYERS + 1];          // per medic: userid of a pocket that stood still too long
float g_AbandonUntil[MAXPLAYERS + 1];
float g_AimJitter[MAXPLAYERS + 1][3];     // per bot: current aim error offset
float g_JitterNext[MAXPLAYERS + 1];

bool IsBot(int c)
{
	return c > 0 && c <= MaxClients && IsClientInGame(c) && IsFakeClient(c) && IsPlayerAlive(c) && !IsClientSourceTV(c) && !IsClientReplay(c);
}

bool IsHuman(int c)
{
	return c > 0 && c <= MaxClients && IsClientInGame(c) && !IsFakeClient(c);
}

public void OnPluginStart()
{
	BuildPath(Path_SM, g_StuckLog, sizeof(g_StuckLog), "logs/atlas_stuck.log");
	HookEvent("player_calledformedic", Event_CallMedic);
	HookEvent("player_healed", Event_Healed);
	HookEvent("player_death", Event_Death);
	HookEvent("player_hurt", Event_Hurt);
	AddCommandListener(Cmd_Voice, "voicemenu");
	CreateTimer(1.0, Timer_Think, _, TIMER_REPEAT);
}

public void OnMapStart()
{
	BuildPath(Path_SM, g_StuckLog, sizeof(g_StuckLog), "logs/atlas_stuck.log");
	for (int t = 0; t < 4; t++) g_TeamCallNext[t][0] = g_TeamCallNext[t][1] = 0.0;
	for (int i = 0; i <= MaxClients; i++) ResetClient(i);
}

public void OnClientDisconnect(int client) { ResetClient(client); }

void ResetClient(int i)
{
	g_VoiceNext[i] = 0.0; g_UberCalled[i] = false; g_ReactNext[i] = 0.0; g_Approach[i] = 0; g_ApproachUntil[i] = 0.0;
	g_PyroTarget[i] = 0; g_PyroMode[i] = 0; g_PyroCheck[i] = 0.0; g_AirblastNext[i] = 0.0;
	g_Attacker[i] = 0; g_HurtTime[i] = 0.0; g_FightCheck[i] = 0.0; g_FightTarget[i] = 0; g_NestSentry[i] = 0;
	g_StillSince[i] = 0.0; g_HealPause[i] = 0.0; g_JitterNext[i] = 0.0; g_Abandoned[i] = 0; g_AbandonUntil[i] = 0.0;
	g_CheckTarget[i] = 0; g_CheckUntil[i] = 0.0; g_CheckNext[i] = 0.0;
	g_StuckSince[i] = 0.0; g_SideStep[i] = 0.0; g_StuckLogged[i] = false;
}

void Voice(int bot, const char[] menu, float cooldown = 6.0)
{
	float now = GetGameTime();
	if (now < g_VoiceNext[bot]) return;
	g_VoiceNext[bot] = now + cooldown;
	FakeClientCommand(bot, "voicemenu %s", menu);
}

public bool WorldOnly(int entity, int mask) { return entity > MaxClients && !HasEntProp(entity, Prop_Send, "m_iUpgradeLevel"); }

bool CanSeePos(int a, const float q[3])
{
	float p[3];
	GetClientEyePosition(a, p);
	TR_TraceRayFilter(p, q, MASK_VISIBLE, RayType_EndPoint, WorldOnly);
	return !TR_DidHit();
}

bool CanSee(int a, int b)
{
	float q[3];
	GetClientEyePosition(b, q);
	return CanSeePos(a, q);
}

float Dist(int a, int b)
{
	float p[3], q[3];
	GetClientAbsOrigin(a, p);
	GetClientAbsOrigin(b, q);
	return GetVectorDistance(p, q);
}

bool EnemiesNearExcept(int who, int except, float range)
{
	int team = GetClientTeam(who);
	for (int e = 1; e <= MaxClients; e++)
		if (e != except && IsClientInGame(e) && IsPlayerAlive(e) && GetClientTeam(e) >= 2 && GetClientTeam(e) != team && Dist(who, e) < range)
			return true;
	return false;
}

bool EnemiesNear(int who, float range) { return EnemiesNearExcept(who, 0, range); }

bool EnemyInSight(int who, float range)
{
	int team = GetClientTeam(who);
	for (int e = 1; e <= MaxClients; e++)
		if (IsClientInGame(e) && IsPlayerAlive(e) && GetClientTeam(e) != team && GetClientTeam(e) > 1 && Dist(who, e) < range && CanSee(who, e))
			return true;
	return false;
}

int NearestBot(int to, int team, float maxDist, TFClassType cls = TFClass_Unknown, bool needSight = false)
{
	int best = 0;
	float bd = maxDist;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (c == to || !IsBot(c) || GetClientTeam(c) != team) continue;
		if (cls != TFClass_Unknown && TF2_GetPlayerClass(c) != cls) continue;
		float d = Dist(to, c);
		if (d < bd && (!needSight || CanSee(c, to))) { bd = d; best = c; }
	}
	return best;
}

// answering players
public void Event_CallMedic(Event event, const char[] name, bool dontBroadcast)
{
	int caller = GetClientOfUserId(event.GetInt("userid"));
	if (!IsHuman(caller) || !IsPlayerAlive(caller)) return;
	// TF2 medics already come to calls; the nearest one acknowledges it
	int medic = NearestBot(caller, GetClientTeam(caller), 1500.0, TFClass_Medic);
	if (medic) Voice(medic, "0 7", 4.0);   // "Yes"
}

public Action Cmd_Voice(int client, const char[] command, int argc)
{
	if (!IsHuman(client) || !IsPlayerAlive(client) || argc < 2) return Plugin_Continue;
	char a[4], b[4];
	GetCmdArg(1, a, sizeof(a));
	GetCmdArg(2, b, sizeof(b));
	int bot = NearestBot(client, GetClientTeam(client), 1200.0);
	if (!bot) return Plugin_Continue;
	if (StrEqual(a, "2") && StrEqual(b, "0")) Voice(bot, "0 7", 4.0);        // Help! -> Yes
	else if (StrEqual(a, "0") && StrEqual(b, "2")) Voice(bot, "2 1", 6.0);   // Go go go! -> battle cry
	else if (StrEqual(a, "0") && StrEqual(b, "1")) Voice(bot, "2 4", 8.0);   // Thanks -> positive
	return Plugin_Continue;
}

public void Event_Healed(Event event, const char[] name, bool dontBroadcast)
{
	int patient = GetClientOfUserId(event.GetInt("patient"));
	int healer = GetClientOfUserId(event.GetInt("healer"));
	if (!IsBot(patient) || healer <= 0 || healer == patient || event.GetInt("amount") < 60) return;
	if (GetRandomInt(0, 3) == 0) Voice(patient, "0 1", 40.0);   // Thanks!
}

public void Event_Hurt(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));
	if (victim <= 0 || attacker <= 0 || attacker == victim || !IsClientInGame(attacker)) return;
	if (GetClientTeam(attacker) == GetClientTeam(victim)) return;
	g_Attacker[victim] = attacker;
	g_HurtTime[victim] = GetGameTime();
}

public void Event_Death(Event event, const char[] name, bool dontBroadcast)
{
	int killer = GetClientOfUserId(event.GetInt("attacker"));
	int victim = GetClientOfUserId(event.GetInt("userid"));
	if (!IsBot(killer) || !IsHuman(victim)) return;
	// a melee kill with nobody else around: taunt, like players do
	int w = GetEntPropEnt(killer, Prop_Send, "m_hActiveWeapon");
	if (w <= MaxClients || w != GetPlayerWeaponSlot(killer, 2) || GetRandomInt(0, 3) != 0 || EnemiesNear(killer, 1200.0)) return;
	FakeClientCommand(killer, "taunt");
}

// taunts
bool PartnerTaunting(int h)
{
	return HasEntProp(h, Prop_Send, "m_bIsReadyToHighFive") && GetEntProp(h, Prop_Send, "m_bIsReadyToHighFive") != 0;
}

void ReactToTaunts(float now)
{
	for (int h = 1; h <= MaxClients; h++)
	{
		if (!IsHuman(h) || !IsPlayerAlive(h) || !TF2_IsPlayerInCondition(h, TFCond_Taunting)) continue;
		int team = GetClientTeam(h);

		if (PartnerTaunting(h))
		{
			bool taken = false;
			for (int c = 1; c <= MaxClients; c++)
				if (IsBot(c) && GetClientOfUserId(g_Approach[c]) == h) { taken = true; break; }
			if (taken) continue;
			// a teammate first; an enemy only sometimes and only when it is not in a fight
			int bot = NearestBot(h, team, 320.0, TFClass_Unknown, true);
			if (!bot && GetRandomInt(0, 9) < 3)
			{
				int enemy = NearestBot(h, team == 2 ? 3 : 2, 320.0, TFClass_Unknown, true);
				if (enemy && !EnemiesNearExcept(enemy, h, 1500.0)) bot = enemy;
			}
			if (bot && !TF2_IsPlayerInCondition(bot, TFCond_Taunting))
			{
				g_Approach[bot] = GetClientUserId(h);
				g_ApproachUntil[bot] = now + 3.0;
			}
			continue;
		}

		if (now < g_ReactNext[h]) continue;
		g_ReactNext[h] = now + 8.0;
		for (int c = 1; c <= MaxClients; c++)
		{
			if (!IsBot(c) || Dist(c, h) > 900.0 || !CanSee(c, h)) continue;
			if (GetClientTeam(c) == team)
			{
				// join the celebration when it is safe, otherwise cheer
				if (GetRandomInt(0, 3) == 0 && !EnemiesNear(c, 1500.0)) FakeClientCommand(c, "taunt");
				else Voice(c, "2 2", 6.0);   // Cheers
			}
			else Voice(c, "2 3", 6.0);         // Jeers
			break;
		}
	}
}

// walk a bot to a partner-taunting player and accept (movement override, never longer than 3 s)
bool Approach(int bot, int &buttons, float vel[3], float angles[3])
{
	int h = GetClientOfUserId(g_Approach[bot]);
	float now = GetGameTime();
	if (h <= 0 || now > g_ApproachUntil[bot] || !IsClientInGame(h) || !IsPlayerAlive(h) || !PartnerTaunting(h) || !CanSee(bot, h))
	{
		g_Approach[bot] = 0;
		return false;
	}
	float bp[3], hp[3], dir[3], ang[3];
	GetClientAbsOrigin(bot, bp);
	GetClientAbsOrigin(h, hp);
	SubtractVectors(hp, bp, dir);
	GetVectorAngles(dir, ang);
	ang[0] = 0.0;
	angles = ang;
	TeleportEntity(bot, NULL_VECTOR, ang, NULL_VECTOR);
	buttons &= ~(IN_ATTACK | IN_ATTACK2 | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT);
	if (GetVectorDistance(bp, hp) > 85.0)
	{
		vel[0] = 300.0; vel[1] = 0.0;
		buttons |= IN_FORWARD;
	}
	else
	{
		vel[0] = 0.0; vel[1] = 0.0;
		FakeClientCommand(bot, "taunt");   // accepts the partner taunt it is facing
		g_Approach[bot] = 0;
	}
	return true;
}

// once a second: call-outs and taunt reactions
public Action Timer_Think(Handle timer)
{
	float now = GetGameTime();
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c)) continue;
		float p[3];
		GetClientAbsOrigin(c, p);
		if (g_StillSince[c] == 0.0 || GetVectorDistance(p, g_LastPos[c]) > 48.0)
		{
			g_LastPos[c] = p;
			g_StillSince[c] = now;
		}
	}
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsBot(c)) continue;
		int team = GetClientTeam(c);
		if (team < 2) continue;
		float bp[3];
		GetClientAbsOrigin(c, bp);

		if (TF2_GetPlayerClass(c) == TFClass_Medic)
		{
			int gun = GetPlayerWeaponSlot(c, 1);
			if (gun > MaxClients && HasEntProp(gun, Prop_Send, "m_flChargeLevel"))
			{
				float charge = GetEntPropFloat(gun, Prop_Send, "m_flChargeLevel");
				if (charge >= 0.99 && !g_UberCalled[c]) { g_UberCalled[c] = true; Voice(c, "1 7", 3.0); }   // Charge ready
				else if (charge < 0.5) g_UberCalled[c] = false;
			}
			LeaveIdlePocket(c, gun, now);
		}

		if (now >= g_TeamCallNext[team][CALL_SPY])
		{
			for (int e = 1; e <= MaxClients; e++)
			{
				if (!IsClientInGame(e) || !IsPlayerAlive(e) || GetClientTeam(e) == team || GetClientTeam(e) < 2) continue;
				if (TF2_GetPlayerClass(e) != TFClass_Spy || TF2_IsPlayerInCondition(e, TFCond_Cloaked)) continue;
				if (Dist(c, e) > 700.0 || !CanSee(c, e)) continue;
				if (TF2_IsPlayerInCondition(e, TFCond_Disguised) && GetRandomInt(0, 4) != 0) continue;
				Voice(c, "1 1", 5.0);   // Spy!
				g_TeamCallNext[team][CALL_SPY] = now + 8.0;
				break;
			}
		}

		if (now >= g_TeamCallNext[team][CALL_SENTRY])
		{
			int s = -1;
			while ((s = FindEntityByClassname(s, "obj_sentrygun")) != -1)
			{
				if (GetEntProp(s, Prop_Send, "m_iTeamNum") == team) continue;
				float sp[3];
				GetEntPropVector(s, Prop_Send, "m_vecOrigin", sp);
				sp[2] += 40.0;
				if (GetVectorDistance(bp, sp) > 1500.0 || !CanSeePos(c, sp)) continue;
				Voice(c, "1 2", 5.0);   // Sentry ahead!
				g_TeamCallNext[team][CALL_SENTRY] = now + 20.0;
				break;
			}
		}
	}
	ReactToTaunts(now);
	return Plugin_Continue;
}

// per tick
// stuck: a bot pressing to move that has not moved is caught on geometry or a bad nav link.
// Crouch-jump after 2 s, add a sidestep after 4 s, like a player wiggling free; every case is logged
// with its position so recurring spots point at the navs that need fixing.
bool Unstick(int bot, int &buttons, float vel[3])
{
	float now = GetGameTime(), pos[3];
	GetClientAbsOrigin(bot, pos);
	bool pressing = (buttons & (IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT)) != 0 || FloatAbs(vel[0]) > 1.0 || FloatAbs(vel[1]) > 1.0;
	if (!pressing || GetVectorDistance(pos, g_LastSpot[bot]) > 24.0 || TF2_IsPlayerInCondition(bot, TFCond_Taunting))
	{
		g_LastSpot[bot] = pos;
		g_StuckSince[bot] = now;
		g_SideStep[bot] = 0.0;
		g_StuckLogged[bot] = false;
		return false;
	}
	float stuck = now - g_StuckSince[bot];
	if (stuck < 2.0) return false;
	if (!g_StuckLogged[bot])
	{
		g_StuckLogged[bot] = true;
		char map[64];
		GetCurrentMap(map, sizeof(map));
		LogToFileEx(g_StuckLog, "%s %.0f %.0f %.0f class=%d", map, pos[0], pos[1], pos[2], view_as<int>(TF2_GetPlayerClass(bot)));
	}
	// hop every half second while stuck
	if (RoundToFloor(stuck * 2.0) % 2 == 0) buttons |= IN_JUMP | IN_DUCK;
	if (stuck >= 4.0)
	{
		if (g_SideStep[bot] == 0.0) g_SideStep[bot] = GetRandomInt(0, 1) ? 400.0 : -400.0;
		vel[1] = g_SideStep[bot];
	}
	if (stuck >= 7.0) { g_StuckSince[bot] = now; g_SideStep[bot] = 0.0; }   // start over from here
	return true;
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
	if (!IsFakeClient(client) || !IsPlayerAlive(client)) return Plugin_Continue;
	if (Unstick(client, buttons, vel)) return Plugin_Changed;
	if (g_Approach[client] && Approach(client, buttons, vel, angles)) return Plugin_Changed;
	TFClassType cls = TF2_GetPlayerClass(client);
	if (cls == TFClass_Pyro) return PyroTricks(client, buttons, vel, angles, weapon);
	if (cls == TFClass_Engineer || cls == TFClass_Medic) return FightBack(client, cls, buttons, vel, angles, weapon);
	if (cls == TFClass_Scout) return ScoutAim(client, buttons, angles);
	return Plugin_Continue;
}

// TFBot tracks its target almost every tick, and with a scattergun up close that never misses.
// While a scout bot fires, its aim drifts a few degrees and settles somewhere else every few
// tenths of a second, the way a hand does: close shots still land, longer ones spread out.
float g_ScoutDrift[MAXPLAYERS + 1][2];
float g_ScoutDriftNext[MAXPLAYERS + 1];

Action ScoutAim(int client, int buttons, float angles[3])
{
	if (!(buttons & IN_ATTACK)) return Plugin_Continue;
	float now = GetGameTime();
	if (now >= g_ScoutDriftNext[client])
	{
		g_ScoutDrift[client][0] = GetRandomFloat(-3.0, 3.0);
		g_ScoutDrift[client][1] = GetRandomFloat(-4.5, 4.5);
		g_ScoutDriftNext[client] = now + GetRandomFloat(0.2, 0.4);
	}
	angles[0] += g_ScoutDrift[client][0];
	angles[1] += g_ScoutDrift[client][1];
	return Plugin_Changed;
}

// spy checks: now and then, out of a fight, a pyro puffs fire at a teammate near him and an engineer
// fires one shot at one. Real teammates take nothing; a disguised spy burns or bleeds and gets exposed
// (atlas_perception then makes every bot that saw it hunt it). The pick is among everyone who looks like
// a teammate, so the bot knows no more than a player would.
int SpyCheckWeapon(int bot, TFClassType cls)
{
	if (cls == TFClass_Pyro) return GetPlayerWeaponSlot(bot, 0);
	char c[40];
	int pistol = GetPlayerWeaponSlot(bot, 1);
	if (pistol > MaxClients) { GetEntityClassname(pistol, c, sizeof(c)); if (StrEqual(c, "tf_weapon_pistol")) return pistol; }
	int primary = GetPlayerWeaponSlot(bot, 0);
	if (primary > MaxClients) { GetEntityClassname(primary, c, sizeof(c)); if (StrContains(c, "shotgun") != -1 || StrEqual(c, "tf_weapon_sentry_revenge")) return primary; }
	return -1;
}

bool SpyCheck(int bot, TFClassType cls, int active, int &buttons, float angles[3], int &weapon)
{
	float now = GetGameTime();
	int gun = SpyCheckWeapon(bot, cls);
	if (gun <= MaxClients) return false;
	if (now < g_CheckUntil[bot])
	{
		int t = GetClientOfUserId(g_CheckTarget[bot]);
		if (t <= 0 || !IsPlayerAlive(t)) { g_CheckUntil[bot] = 0.0; return false; }
		if (active != gun) { weapon = gun; return true; }
		AimAt(bot, t, angles);
		buttons |= IN_ATTACK;
		// an engineer fires a single shot
		if (cls == TFClass_Engineer) g_CheckUntil[bot] = 0.0;
		return true;
	}
	if (now < g_CheckNext[bot]) return false;
	g_CheckNext[bot] = now + (cls == TFClass_Pyro ? GetRandomFloat(6.0, 14.0) : GetRandomFloat(10.0, 20.0));
	if (EnemyInSight(bot, 1500.0)) return false;
	int team = GetClientTeam(bot);
	float range = cls == TFClass_Pyro ? 260.0 : 500.0;
	int picks[MAXPLAYERS], n = 0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (c == bot || !IsClientInGame(c) || !IsPlayerAlive(c) || Dist(bot, c) > range || !CanSee(bot, c)) continue;
		bool looksAlly = GetClientTeam(c) == team;
		if (!looksAlly && TF2_GetPlayerClass(c) == TFClass_Spy && TF2_IsPlayerInCondition(c, TFCond_Disguised)
			&& !TF2_IsPlayerInCondition(c, TFCond_Cloaked) && GetEntProp(c, Prop_Send, "m_nDisguiseTeam") == team)
			looksAlly = true;
		if (looksAlly) picks[n++] = c;
	}
	if (n == 0) return false;
	g_CheckTarget[bot] = GetClientUserId(picks[GetRandomInt(0, n - 1)]);
	g_CheckUntil[bot] = now + (cls == TFClass_Pyro ? 1.0 : 1.2);   // includes the weapon switch
	return false;
}

// pyro: shot at from beyond flame range, answer with the shotgun or flare gun like players do
bool PyroSecondaryUsable(int w)
{
	if (w <= MaxClients || !IsValidEntity(w)) return false;
	char cls[40];
	GetEntityClassname(w, cls, sizeof(cls));
	if (StrContains(cls, "tf_weapon_shotgun") != 0 && StrContains(cls, "tf_weapon_flaregun") != 0) return false;
	int type = GetEntProp(w, Prop_Send, "m_iPrimaryAmmoType");
	int owner = GetEntPropEnt(w, Prop_Send, "m_hOwnerEntity");
	return GetEntProp(w, Prop_Send, "m_iClip1") > 0 || (type >= 0 && owner > 0 && owner <= MaxClients && IsClientInGame(owner) && GetEntProp(owner, Prop_Send, "m_iAmmo", _, type) > 0);
}

Action PyroRanged(int pyro, int active, int &buttons, float angles[3], int &weapon)
{
	float now = GetGameTime();
	int a = g_Attacker[pyro];
	if (now - g_HurtTime[pyro] > 2.5 || a <= 0 || !IsClientInGame(a) || !IsPlayerAlive(a) || TF2_IsPlayerInCondition(a, TFCond_Ubercharged))
		return Plugin_Continue;
	float d = Dist(pyro, a);
	if (d < 450.0 || d > 1600.0 || !CanSee(pyro, a)) return Plugin_Continue;
	int sec = GetPlayerWeaponSlot(pyro, 1);
	if (!PyroSecondaryUsable(sec)) return Plugin_Continue;
	if (active != sec) weapon = sec;
	AimAt(pyro, a, angles);
	buttons |= IN_ATTACK;
	buttons &= ~IN_ATTACK2;
	return Plugin_Changed;
}

// pyro: put out burning teammates, finish burning enemies with the Axtinguisher
bool IsAxtinguisher(int w)
{
	if (w <= MaxClients || !IsValidEntity(w)) return false;
	int idx = GetEntProp(w, Prop_Send, "m_iItemDefinitionIndex");
	return idx == 38 || idx == 457 || idx == 1000;   // Axtinguisher, Postal Pummeler, Festive Axtinguisher
}

bool CanAirblast(int w)
{
	if (w <= MaxClients || !IsValidEntity(w)) return false;
	char cls[40];
	GetEntityClassname(w, cls, sizeof(cls));
	return StrEqual(cls, "tf_weapon_flamethrower") && GetEntProp(w, Prop_Send, "m_iItemDefinitionIndex") != 594;   // not the Phlogistinator
}

void PickPyroTarget(int pyro)
{
	g_PyroMode[pyro] = 0;
	g_PyroTarget[pyro] = 0;
	int team = GetClientTeam(pyro);
	bool axe = IsAxtinguisher(GetPlayerWeaponSlot(pyro, 2));
	float myHp = float(GetClientHealth(pyro)) / 175.0;
	float bestAlly = 220.0, bestEnemy = 150.0;
	int ally = 0, enemy = 0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (c == pyro || !IsClientInGame(c) || !IsPlayerAlive(c) || !TF2_IsPlayerInCondition(c, TFCond_OnFire)) continue;
		float d = Dist(pyro, c);
		if (GetClientTeam(c) == team)
		{
			if (d < bestAlly && CanSee(pyro, c)) { bestAlly = d; ally = c; }
		}
		else if (axe && d < bestEnemy && !TF2_IsPlayerInCondition(c, TFCond_Ubercharged) && CanSee(pyro, c)
			&& (GetClientHealth(c) <= 150 || myHp >= 0.5))
		{
			bestEnemy = d; enemy = c;
		}
	}
	if (enemy) { g_PyroMode[pyro] = 2; g_PyroTarget[pyro] = enemy; }
	else if (ally && CanAirblast(GetPlayerWeaponSlot(pyro, 0))) { g_PyroMode[pyro] = 1; g_PyroTarget[pyro] = ally; }
}

float AngleDiff(float a, float b)
{
	float d = a - b;
	while (d > 180.0) d -= 360.0;
	while (d < -180.0) d += 360.0;
	return d;
}

// turn toward a view angle the way a player's mouse does: a third of the gap per tick, at most 15 degrees
void TurnTo(int client, const float want[3], float angles[3])
{
	float cur[3];
	GetClientEyeAngles(client, cur);
	for (int i = 0; i < 2; i++)
	{
		float step = AngleDiff(want[i], cur[i]) * 0.35;
		if (step > 15.0) step = 15.0;
		else if (step < -15.0) step = -15.0;
		cur[i] += step;
	}
	cur[2] = 0.0;
	angles = cur;
	TeleportEntity(client, NULL_VECTOR, cur, NULL_VECTOR);
}

void AimAt(int client, int t, float angles[3])
{
	float eye[3], tp[3], dir[3], ang[3];
	GetClientEyePosition(client, eye);
	GetClientAbsOrigin(t, tp);
	tp[2] += 40.0;
	// a hand is never exact: the error grows with distance and drifts a few times a second
	float now = GetGameTime();
	if (now >= g_JitterNext[client])
	{
		float spread = 12.0 + GetVectorDistance(eye, tp) * 0.035;
		for (int i = 0; i < 3; i++) g_AimJitter[client][i] = GetRandomFloat(-spread, spread);
		g_JitterNext[client] = now + GetRandomFloat(0.25, 0.45);
	}
	AddVectors(tp, g_AimJitter[client], tp);
	SubtractVectors(tp, eye, dir);
	GetVectorAngles(dir, ang);
	if (ang[0] > 180.0) ang[0] -= 360.0;
	TurnTo(client, ang, angles);
}

// medic: a pocket that stands still for 10 s outside a fight is left for someone who is playing.
// The medic stops healing them for a while and a moving teammate calls MEDIC!, which bot medics answer.
void LeaveIdlePocket(int medic, int gun, float now)
{
	if (now < g_AbandonUntil[medic] || gun <= MaxClients || !HasEntProp(gun, Prop_Send, "m_hHealingTarget")) return;
	int pat = GetEntPropEnt(gun, Prop_Send, "m_hHealingTarget");
	if (pat < 1 || pat > MaxClients || !IsClientInGame(pat) || !IsPlayerAlive(pat)) return;
	if (now - g_StillSince[pat] < 10.0 || now - g_HurtTime[pat] < 3.0 || EnemyInSight(pat, 1500.0)) return;
	g_Abandoned[medic] = GetClientUserId(pat);
	g_AbandonUntil[medic] = now + 12.0;
	int team = GetClientTeam(medic), caller = 0;
	float best = 2500.0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (c == pat || !IsBot(c) || !IsPlayerAlive(c) || GetClientTeam(c) != team) continue;
		TFClassType cls = TF2_GetPlayerClass(c);
		if (cls == TFClass_Medic || cls == TFClass_Engineer || cls == TFClass_Sniper || cls == TFClass_Spy) continue;
		if (now - g_StillSince[c] > 3.0) continue;
		float d = Dist(medic, c);
		if (d < best) { best = d; caller = c; }
	}
	if (caller) Voice(caller, "0 0", 10.0);   // MEDIC!
}

// medic: a bot that retreated to cover waits there while it is being healed, and a medic bot
// never stops healing a patient, so both stood still for the rest of the round. When the patient
// is full and neither has moved for 4 s with no enemy around, let go briefly so it moves on.
bool MedicLetGo(int medic, int active, int &buttons, float now)
{
	if (now < g_HealPause[medic])
	{
		buttons &= ~IN_ATTACK;
		return true;
	}
	int gun = GetPlayerWeaponSlot(medic, 1);
	if (gun <= MaxClients || active != gun || !HasEntProp(gun, Prop_Send, "m_hHealingTarget")) return false;
	int pat = GetEntPropEnt(gun, Prop_Send, "m_hHealingTarget");
	if (now < g_AbandonUntil[medic] && pat > 0 && pat <= MaxClients && GetClientUserId(pat) == g_Abandoned[medic])
	{
		buttons &= ~IN_ATTACK;   // walked away from this pocket; do not latch back on
		return true;
	}
	if (!IsBot(pat) || !IsPlayerAlive(pat)) return false;
	if (GetClientHealth(pat) < GetEntProp(pat, Prop_Data, "m_iMaxHealth")) return false;
	if (now - g_StillSince[pat] < 4.0 || now - g_StillSince[medic] < 4.0 || EnemiesNear(pat, 1500.0)) return false;
	g_HealPause[medic] = now + 0.7;
	g_StillSince[pat] = now;
	buttons &= ~IN_ATTACK;
	return true;
}

// engineer: a finished nest needs nothing, so stop hitting it and watch the sentry's field of fire

bool BuildingDone(int b)
{
	if (GetEntProp(b, Prop_Send, "m_bBuilding") || GetEntProp(b, Prop_Send, "m_bPlacing") || GetEntProp(b, Prop_Send, "m_bHasSapper")) return false;
	if (GetEntProp(b, Prop_Send, "m_iUpgradeLevel") < 3 || GetEntProp(b, Prop_Send, "m_iHealth") < GetEntProp(b, Prop_Send, "m_iMaxHealth")) return false;
	return true;
}

void CheckNest(int bot)
{
	g_NestSentry[bot] = 0;
	float bp[3], op[3];
	GetClientAbsOrigin(bot, bp);
	int sentry = -1, ent = -1;
	static const char kinds[][] = { "obj_sentrygun", "obj_dispenser", "obj_teleporter" };
	for (int k = 0; k < sizeof(kinds); k++)
	{
		ent = -1;
		while ((ent = FindEntityByClassname(ent, kinds[k])) != -1)
		{
			if (GetEntPropEnt(ent, Prop_Send, "m_hBuilder") != bot) continue;
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", op);
			if (GetVectorDistance(bp, op) > 250.0) continue;
			if (!BuildingDone(ent)) return;
			if (k == 0)
			{
				if (GetEntProp(ent, Prop_Send, "m_iAmmoShells") < 200 || GetEntProp(ent, Prop_Send, "m_iAmmoRockets") < 20) return;
				sentry = ent;
			}
		}
	}
	if (sentry != -1) g_NestSentry[bot] = EntIndexToEntRef(sentry);
}

// can this building take a wrench hit right now: sapper, repair, upgrade or sentry ammo
bool NeedsWork(int b, int metal)
{
	if (GetEntProp(b, Prop_Send, "m_bBuilding") || GetEntProp(b, Prop_Send, "m_bPlacing") || GetEntProp(b, Prop_Send, "m_bCarried")) return false;
	if (GetEntProp(b, Prop_Send, "m_bHasSapper")) return true;
	if (metal <= 0) return false;
	if (GetEntProp(b, Prop_Send, "m_iHealth") < GetEntProp(b, Prop_Send, "m_iMaxHealth")) return true;
	if (!GetEntProp(b, Prop_Send, "m_bMiniBuilding") && GetEntProp(b, Prop_Send, "m_iUpgradeLevel") < 3) return true;
	char cls[32];
	GetEntityClassname(b, cls, sizeof(cls));
	if (!StrEqual(cls, "obj_sentrygun") || GetEntProp(b, Prop_Send, "m_bMiniBuilding")) return false;
	int level = GetEntProp(b, Prop_Send, "m_iUpgradeLevel");
	return GetEntProp(b, Prop_Send, "m_iAmmoShells") < (level == 1 ? 150 : 200) || (level == 3 && GetEntProp(b, Prop_Send, "m_iAmmoRockets") < 20);
}

// Engineers work their own buildings in wrench reach first; with those done they walk over and help
// a teammate's building nearby (nests upgrade each other), like players do. Never during a fight and
// never while TFBot is placing a blueprint (builder or PDA out).
bool Maintain(int bot, int active, int &buttons, float vel[3], float angles[3], int &weapon)
{
	int wrench = GetPlayerWeaponSlot(bot, 2);
	if (wrench <= MaxClients || GetGameTime() - g_HurtTime[bot] < 1.0) return false;
	if (active > MaxClients)
	{
		char held[40];
		GetEntityClassname(active, held, sizeof(held));
		if (StrContains(held, "tf_weapon_builder") == 0 || StrContains(held, "tf_weapon_pda") == 0) return false;
	}
	int metal = GetEntProp(bot, Prop_Send, "m_iAmmo", _, 3);
	int team = GetClientTeam(bot);
	float feet[3], op[3];
	GetClientAbsOrigin(bot, feet);
	int best = -1;
	float bestScore = 1.0e9, bestDist = 0.0;
	static const char kinds[][] = { "obj_sentrygun", "obj_dispenser", "obj_teleporter" };
	for (int k = 0; k < sizeof(kinds); k++)
	{
		int ent = -1;
		while ((ent = FindEntityByClassname(ent, kinds[k])) != -1)
		{
			if (GetEntProp(ent, Prop_Send, "m_iTeamNum") != team) continue;
			bool mine = GetEntPropEnt(ent, Prop_Send, "m_hBuilder") == bot;
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", op);
			if (FloatAbs(op[2] - feet[2]) > 72.0) continue;
			float d = SquareRoot((op[0] - feet[0]) * (op[0] - feet[0]) + (op[1] - feet[1]) * (op[1] - feet[1]));
			if (d > (mine ? 95.0 : 400.0) || !NeedsWork(ent, metal)) continue;
			// own buildings in reach first, then sentries before the rest, then the closest
			float score = (mine ? 0.0 : 10000.0) + k * 1000.0 + d;
			if (score < bestScore) { bestScore = score; best = ent; bestDist = d; }
		}
	}
	if (best == -1) return false;
	if (bestDist > 95.0 && EnemyInSight(bot, 1500.0)) return false;
	if (active != wrench) weapon = wrench;
	float eye[3], dir[3], ang[3];
	GetClientEyePosition(bot, eye);
	GetEntPropVector(best, Prop_Send, "m_vecOrigin", op);
	op[2] += 24.0;
	SubtractVectors(op, eye, dir);
	GetVectorAngles(dir, ang);
	if (ang[0] > 180.0) ang[0] -= 360.0;
	TurnTo(bot, ang, angles);
	if (bestDist > 80.0)
	{
		// only ever walking to a teammate's building: own ones are already within reach
		vel[0] = 250.0; vel[1] = 0.0;
		buttons |= IN_FORWARD;
		return true;
	}
	vel[0] = 0.0; vel[1] = 0.0;
	buttons &= ~(IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT);
	buttons |= IN_ATTACK;
	return true;
}

bool WatchNest(int bot, int active, int &buttons, float angles[3])
{
	int sentry = EntRefToEntIndex(g_NestSentry[bot]);
	if (sentry == INVALID_ENT_REFERENCE || active != GetPlayerWeaponSlot(bot, 2) || GetGameTime() - g_HurtTime[bot] < 3.0) return false;
	float rot[3];
	GetEntPropVector(sentry, Prop_Send, "m_angRotation", rot);
	rot[0] = 0.0;
	buttons &= ~IN_ATTACK;
	TurnTo(bot, rot, angles);
	return true;
}

Action PyroTricks(int client, int &buttons, float vel[3], float angles[3], int &weapon)
{
	float now = GetGameTime();
	if (now >= g_PyroCheck[client])
	{
		g_PyroCheck[client] = now + 0.2;
		PickPyroTarget(client);
	}
	int t = g_PyroTarget[client];
	int active = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
	if (!g_PyroMode[client] || t <= 0 || !IsClientInGame(t) || !IsPlayerAlive(t))
	{
		Action r = PyroRanged(client, active, buttons, angles, weapon);
		if (r == Plugin_Continue && SpyCheck(client, TFClass_Pyro, active, buttons, angles, weapon)) return Plugin_Changed;
		return r;
	}
	if (g_PyroMode[client] == 1)
	{
		if (now < g_AirblastNext[client]) return Plugin_Continue;
		int flamer = GetPlayerWeaponSlot(client, 0);
		if (active != flamer) { weapon = flamer; return Plugin_Changed; }
		AimAt(client, t, angles);
		buttons |= IN_ATTACK2;
		buttons &= ~IN_ATTACK;
		g_AirblastNext[client] = now + 1.5;
		g_PyroMode[client] = 0;
		return Plugin_Changed;
	}
	int melee = GetPlayerWeaponSlot(client, 2);
	if (active != melee) weapon = melee;
	AimAt(client, t, angles);
	buttons |= IN_ATTACK;
	buttons &= ~IN_ATTACK2;
	vel[0] = 400.0;
	return Plugin_Changed;
}

// engineers and medics defending themselves
bool TeammateNeedsHealing(int medic)
{
	int team = GetClientTeam(medic);
	int res = GetPlayerResourceEntity();
	for (int c = 1; c <= MaxClients; c++)
	{
		if (c == medic || !IsClientInGame(c) || !IsPlayerAlive(c) || GetClientTeam(c) != team || Dist(medic, c) > 600.0) continue;
		int maxhp = res != -1 ? GetEntProp(res, Prop_Send, "m_iMaxHealth", _, c) : 150;
		if (GetClientHealth(c) < RoundToFloor(maxhp * 0.9)) return true;
	}
	return false;
}

int PickFightTarget(int bot, TFClassType cls)
{
	float now = GetGameTime();
	int a = g_Attacker[bot];
	bool hurt = now - g_HurtTime[bot] < (cls == TFClass_Medic ? 1.5 : 2.0) && a > 0 && IsClientInGame(a) && IsPlayerAlive(a)
		&& !TF2_IsPlayerInCondition(a, TFCond_Ubercharged) && CanSee(bot, a);
	if (cls == TFClass_Medic)
	{
		// a medic's job is healing: only fight someone on top of him, and only when nobody near needs him
		if (!hurt || Dist(bot, a) > 350.0 || TeammateNeedsHealing(bot)) return 0;
		return a;
	}
	if (hurt) return a;
	// engineers also shoot anything that walks up to their nest
	int best = 0;
	float bd = 600.0;
	for (int e = 1; e <= MaxClients; e++)
	{
		if (!IsClientInGame(e) || !IsPlayerAlive(e) || GetClientTeam(e) == GetClientTeam(bot) || GetClientTeam(e) < 2) continue;
		if (TF2_IsPlayerInCondition(e, TFCond_Cloaked) || TF2_IsPlayerInCondition(e, TFCond_Disguised)) continue;
		float d = Dist(bot, e);
		if (d < bd && CanSee(bot, e)) { bd = d; best = e; }
	}
	return best;
}

Action FightBack(int bot, TFClassType cls, int &buttons, float vel[3], float angles[3], int &weapon)
{
	float now = GetGameTime();
	int active = GetEntPropEnt(bot, Prop_Send, "m_hActiveWeapon");
	if (cls == TFClass_Medic)
	{
		// under fire at low health with a full charge: pop it instead of dying with it
		int gun = GetPlayerWeaponSlot(bot, 1);
		if (gun > MaxClients && HasEntProp(gun, Prop_Send, "m_flChargeLevel") && GetEntPropFloat(gun, Prop_Send, "m_flChargeLevel") >= 0.99
			&& GetClientHealth(bot) < 110 && now - g_HurtTime[bot] < 1.5)
		{
			if (active != gun) { weapon = gun; return Plugin_Changed; }
			buttons |= IN_ATTACK2;
			return Plugin_Changed;
		}
	}
	if (cls == TFClass_Medic && MedicLetGo(bot, active, buttons, now)) return Plugin_Changed;
	if (now >= g_FightCheck[bot])
	{
		g_FightCheck[bot] = now + 0.25;
		g_FightTarget[bot] = PickFightTarget(bot, cls);
		if (cls == TFClass_Engineer) CheckNest(bot);
	}
	int t = g_FightTarget[bot];
	if (t <= 0 || !IsClientInGame(t) || !IsPlayerAlive(t))
	{
		if (cls != TFClass_Engineer) return Plugin_Continue;
		if (Maintain(bot, active, buttons, vel, angles, weapon) || SpyCheck(bot, cls, active, buttons, angles, weapon)
			|| WatchNest(bot, active, buttons, angles)) return Plugin_Changed;
		return Plugin_Continue;
	}
	float dist = Dist(bot, t);
	int use = dist < 130.0 ? GetPlayerWeaponSlot(bot, 2) : GetPlayerWeaponSlot(bot, 0);
	if (cls == TFClass_Engineer && dist > 700.0) use = GetPlayerWeaponSlot(bot, 1);   // pistol at range
	if (use <= MaxClients) return Plugin_Continue;
	if (active != use) weapon = use;
	AimAt(bot, t, angles);
	buttons |= IN_ATTACK;
	return Plugin_Changed;
}

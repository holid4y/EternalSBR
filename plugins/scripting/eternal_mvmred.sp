#include <sourcemod>
#include <sdkhooks>
#include <sdktools>
#include <tf2_stocks>
#include <tf2utils>

#pragma semicolon 1
#pragma newdecls required

// MvM: where RED bots go. A TFBot on RED in MvM runs the robots' FetchFlag behaviour, so it walks to
// a flag nobody can pick up. The flag waits on the robots' way until they leave their spawn, then goes
// to whichever robot or tank is closest to the hatch. atlas_mapintel picks the spot. Engineers build
// and medics heal on their own.
//
// It also keeps them usable: wave leftovers (melee only, easy) are cleared on spawn, and they ready
// up along with the people. The tank's health follows how many people are on RED.

public Plugin myinfo =
{
	name = "Eternal MvM defenders",
	author = "RedeEternalBR",
	description = "Moves RED bots in Mann vs. Machine between the defence spot and the robots",
	version = "1.0"
};

#define FLAG_NAME "eternal_redflag"

int g_Flag = INVALID_ENT_REFERENCE;
ConVar g_cvDifficulty, g_cvTankBot, g_cvTankMin;
int g_TankRef = INVALID_ENT_REFERENCE;
bool g_bShootTank[MAXPLAYERS + 1];
float g_fTankCheck[MAXPLAYERS + 1];
bool g_bTimers;

// Not from OnPluginStart: during a map change the gamerules don't exist yet.
void StartTimers()
{
	if (g_bTimers || !GameRules_GetProp("m_bPlayingMannVsMachine")) return;
	g_bTimers = true;
	int ent = -1;
	char name[32];
	while ((ent = FindEntityByClassname(ent, "item_teamflag")) != -1)
	{
		GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
		if (StrEqual(name, FLAG_NAME)) RemoveEntity(ent);
	}
	for (int c = 1; c <= MaxClients; c++)
	{
		if (IsRedBot(c)) CleanBot(c);
	}
	CreateTimer(0.5, Timer_Move, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
	CreateTimer(1.0, Timer_Ready, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public void OnPluginStart()
{
	g_cvDifficulty = FindConVar("tf_bot_difficulty");
	g_cvTankBot = CreateConVar("eternal_tank_bot_share", "0.35", "MvM: quanto um bot do RED conta na vida do tanque (uma pessoa conta 1.0; 6.0 no total é a vida normal).", _, true, 0.0, true, 1.0);
	g_cvTankMin = CreateConVar("eternal_tank_health_min", "0.3", "MvM: menor fração da vida normal que o tanque pode ter.", _, true, 0.05, true, 1.0);
	HookEvent("player_spawn", Event_Spawn);
	for (int c = 1; c <= MaxClients; c++)
	{
		if (IsClientInGame(c)) OnClientPutInServer(c);
	}
}

public void OnMapStart()
{
	g_Flag = INVALID_ENT_REFERENCE;
	g_bTimers = false;
	StartTimers();
}

public void OnConfigsExecuted()
{
	StartTimers();
}

public void OnPluginEnd()
{
	int ent = EntRefToEntIndex(g_Flag);
	if (ent != INVALID_ENT_REFERENCE) RemoveEntity(ent);
}

public void OnClientPutInServer(int client)
{
	if (IsFakeClient(client)) SDKHook(client, SDKHook_OnTakeDamage, OnTakeDamage);
}

public void OnEntityCreated(int entity, const char[] classname)
{
	// the mission sets the health while it spawns the tank
	if (StrEqual(classname, "tank_boss")) RequestFrame(Frame_Tank, EntIndexToEntRef(entity));
}

void Frame_Tank(int ref)
{
	int tank = EntRefToEntIndex(ref);
	if (tank == INVALID_ENT_REFERENCE) return;
	g_TankRef = ref;
	float team = 0.0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (IsClientInGame(c) && GetClientTeam(c) == 2) team += IsFakeClient(c) ? g_cvTankBot.FloatValue : 1.0;
	}
	float share = team / 6.0;
	if (share >= 1.0) return;
	if (share < g_cvTankMin.FloatValue) share = g_cvTankMin.FloatValue;
	int was = GetEntProp(tank, Prop_Data, "m_iMaxHealth");
	int health = RoundToNearest(float(was) * share);
	SetEntProp(tank, Prop_Data, "m_iMaxHealth", health);
	SetEntProp(tank, Prop_Data, "m_iHealth", health);
	PrintToServer("[mvm] tank health %d -> %d (RED counts as %.2f of 6)", was, health, team);
}

// How far each class shoots the tank from. Medics, engineers and spies have other things to do.
static const float g_TankRange[] = { 0.0, 700.0, 3000.0, 1500.0, 700.0, 0.0, 1200.0, 330.0, 0.0, 0.0 };

// Bots go for players and barely touch the tank, so with no robot close they shoot it here.
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
	int tank = EntRefToEntIndex(g_TankRef);
	if (tank == INVALID_ENT_REFERENCE || !IsPlayerAlive(client) || !IsRedBot(client)) return Plugin_Continue;

	float eye[3], at[3];
	GetClientEyePosition(client, eye);
	GetEntPropVector(tank, Prop_Data, "m_vecAbsOrigin", at);
	at[2] += 80.0;
	if (GetGameTime() >= g_fTankCheck[client])
	{
		g_fTankCheck[client] = GetGameTime() + 0.2;
		g_bShootTank[client] = GetVectorDistance(eye, at) <= g_TankRange[TF2_GetPlayerClass(client)]
			&& Sees(client, eye, at, tank) && !RobotClose(client, eye);
	}
	if (!g_bShootTank[client]) return Plugin_Continue;

	float aim[3];
	MakeVectorFromPoints(eye, at, aim);
	GetVectorAngles(aim, aim);
	if (aim[0] > 180.0) aim[0] -= 360.0;

	// keep walking where the bot wanted to go
	float turn = DegToRad(aim[1] - angles[1]);
	float forwards = vel[0], side = vel[1];
	vel[0] = forwards * Cosine(turn) - side * Sine(turn);
	vel[1] = forwards * Sine(turn) + side * Cosine(turn);
	angles[0] = aim[0];
	angles[1] = aim[1];
	buttons |= IN_ATTACK;
	return Plugin_Changed;
}

bool Sees(int client, const float from[3], const float to[3], int target)
{
	TR_TraceRayFilter(from, to, MASK_SHOT, RayType_EndPoint, Filter_NoPlayers, client);
	return !TR_DidHit() || TR_GetEntityIndex() == target;
}

public bool Filter_NoPlayers(int entity, int mask, any client)
{
	return entity > MaxClients;
}

bool RobotClose(int client, const float eye[3])
{
	float pos[3];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || GetClientTeam(c) != 3) continue;
		GetClientEyePosition(c, pos);
		if (GetVectorDistance(eye, pos) < 600.0 && Sees(client, eye, pos, c)) return true;
	}
	return false;
}

bool IsRedBot(int client)
{
	return IsClientInGame(client) && IsFakeClient(client) && GetClientTeam(client) == 2
		&& GameRules_GetProp("m_bPlayingMannVsMachine") != 0;
}

public void Event_Spawn(Event event, const char[] name, bool dontBroadcast)
{
	RequestFrame(Frame_Spawn, event.GetInt("userid"));   // after the Bot Overhaul plugins
}

void Frame_Spawn(int userid)
{
	int client = GetClientOfUserId(userid);
	if (client != 0 && IsRedBot(client)) CleanBot(client);
}

void CleanBot(int client)
{
	// Bot Overhaul gives them a 75% dodge, which people playing as robots see as "MISS!" all the
	// time. OnTakeDamage makes up for it, against the wave's robots only.
	TF2_RemoveCondition(client, TFCond_ObscuredSmoke);
	char code[200];
	Format(code, sizeof(code), "self.ClearAllWeaponRestrictions();self.ClearAllBotAttributes();self.SetMaxVisionRangeOverride(-1.0);self.SetDifficulty(%d)", g_cvDifficulty.IntValue);
	SetVariantString(code);
	AcceptEntityInput(client, "RunScriptCode");
}

public Action OnTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	if (attacker < 1 || attacker > MaxClients || !IsRedBot(victim)
		|| !IsClientInGame(attacker) || !IsFakeClient(attacker) || GetClientTeam(attacker) != 3)
		return Plugin_Continue;
	damage *= 0.25;
	return Plugin_Changed;
}

// The wave waits for every person on both teams. RED bots ready up as soon as someone on RED does,
// and BLU humans ready up once everyone on RED is ready (or when nobody is on RED and BLU is ready).
public Action Timer_Ready(Handle timer)
{
	if (GameRules_GetRoundState() != RoundState_BetweenRounds) return Plugin_Continue;
	int people[4], ready[4];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || IsFakeClient(c)) continue;
		int t = GetClientTeam(c);
		if (t == 2 || t == 3)
		{
			people[t]++;
			if (IsReady(c)) ready[t]++;
		}
	}
	bool redBotsGo = people[2] > 0 ? ready[2] > 0 : (people[3] > 0 && ready[3] * 2 >= people[3]);
	bool bluHumansGo = people[2] > 0 && ready[2] == people[2];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c)) continue;
		if (IsFakeClient(c) && GetClientTeam(c) == 2 && IsReady(c) != redBotsGo)
			FakeClientCommand(c, "tournament_player_readystate %d", redBotsGo ? 1 : 0);
		else if (!IsFakeClient(c) && GetClientTeam(c) == 3 && bluHumansGo && !IsReady(c))
			FakeClientCommand(c, "tournament_player_readystate 1");
	}
	return Plugin_Continue;
}

bool IsReady(int client)
{
	return GameRules_GetProp("m_bPlayerReady", _, client) != 0;
}

int Flag()
{
	int ent = EntRefToEntIndex(g_Flag);
	if (ent != INVALID_ENT_REFERENCE) return ent;
	ent = CreateEntityByName("item_teamflag");
	if (ent == -1) return -1;
	DispatchKeyValue(ent, "targetname", FLAG_NAME);
	DispatchKeyValue(ent, "trail_effect", "0");
	DispatchKeyValue(ent, "ReturnTime", "1");
	DispatchKeyValue(ent, "flag_model", "models/empty.mdl");
	DispatchSpawn(ent);
	SetEntProp(ent, Prop_Send, "m_iTeamNum", 3);
	SDKHook(ent, SDKHook_StartTouch, Flag_Touch);
	SDKHook(ent, SDKHook_Touch, Flag_Touch);
	g_Flag = EntIndexToEntRef(ent);
	return ent;
}

public Action Flag_Touch(int flag, int other)
{
	return Plugin_Handled;   // nobody carries it
}

bool Hatch(float pos[3])
{
	int z = FindEntityByClassname(-1, "func_capturezone");
	if (z == -1) return false;
	float mins[3], maxs[3];
	GetEntPropVector(z, Prop_Send, "m_vecMins", mins);
	GetEntPropVector(z, Prop_Send, "m_vecMaxs", maxs);
	GetEntPropVector(z, Prop_Data, "m_vecAbsOrigin", pos);
	for (int i = 0; i < 3; i++) pos[i] += (mins[i] + maxs[i]) * 0.5;
	return true;
}

bool Spot(const char[] want, float pos[3])
{
	int m = -1;
	char name[32];
	while ((m = FindEntityByClassname(m, "info_target")) != -1)
	{
		GetEntPropString(m, Prop_Data, "m_iName", name, sizeof(name));
		if (!StrEqual(name, want)) continue;
		GetEntPropVector(m, Prop_Data, "m_vecAbsOrigin", pos);
		return true;
	}
	return false;
}

public Action Timer_Move(Handle timer)
{
	float hatch[3], target[3], pos[3];
	bool haveHatch = Hatch(hatch);
	float best = -1.0;
	bool between = GameRules_GetRoundState() == RoundState_BetweenRounds;

	// the threat closest to the hatch: a tank, or a robot that has left its spawn
	int t = -1;
	while ((t = FindEntityByClassname(t, "tank_boss")) != -1)
	{
		GetEntPropVector(t, Prop_Data, "m_vecAbsOrigin", pos);
		float d = haveHatch ? GetVectorDistance(pos, hatch) : 0.0;
		if (best < 0.0 || d < best) { best = d; target = pos; g_TankRef = EntIndexToEntRef(t); }
	}
	for (int c = 1; c <= MaxClients && !between; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || GetClientTeam(c) != 3) continue;
		GetClientAbsOrigin(c, pos);
		if (TF2Util_IsPointInRespawnRoom(pos, c, true)) continue;
		float d = haveHatch ? GetVectorDistance(pos, hatch) : 0.0;
		if (best < 0.0 || d < best) { best = d; target = pos; }
	}

	if (best < 0.0)
	{
		// nobody out: the spots from atlas_mapintel, or the hatch
		if (!Spot("atlas_rally_red", target) && !Spot("atlas_defend_red", target))
		{
			if (!haveHatch) return Plugin_Continue;
			target = hatch;
		}
	}

	int flag = Flag();
	if (flag == -1) return Plugin_Continue;
	target[2] += 20.0;
	TeleportEntity(flag, target, NULL_VECTOR, NULL_VECTOR);
	return Plugin_Continue;
}

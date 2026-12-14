#include <sourcemod>
#include <sdkhooks>
#include <sdktools>
#include <tf2_stocks>
#include <tf2utils>

#pragma semicolon 1
#pragma newdecls required

// MvM: where RED bots go. A TFBot on RED in MvM runs the robots' FetchFlag behaviour, so it walks to
// a flag nobody can pick up. The flag stays on the defence spot atlas_mapintel picked for RED (the
// gate in play, then the hatch) while the robots are in their spawn, and goes to whichever robot or
// tank is closest to the hatch once they come out. Engineers build and medics heal on their own.

public Plugin myinfo =
{
	name = "Eternal MvM defenders",
	author = "RedeEternalBR",
	description = "Moves RED bots in Mann vs. Machine between the defence spot and the robots",
	version = "1.0"
};

#define FLAG_NAME "eternal_redflag"

int g_Flag = INVALID_ENT_REFERENCE;

public void OnMapStart()
{
	g_Flag = INVALID_ENT_REFERENCE;
	if (GameRules_GetProp("m_bPlayingMannVsMachine"))
		CreateTimer(0.5, Timer_Move, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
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

public Action Timer_Move(Handle timer)
{
	float hatch[3], target[3], pos[3];
	bool haveHatch = Hatch(hatch);
	float best = -1.0;

	// the threat closest to the hatch: a tank, or a robot that has left its spawn
	int t = -1;
	while ((t = FindEntityByClassname(t, "tank_boss")) != -1)
	{
		GetEntPropVector(t, Prop_Data, "m_vecAbsOrigin", pos);
		float d = haveHatch ? GetVectorDistance(pos, hatch) : 0.0;
		if (best < 0.0 || d < best) { best = d; target = pos; }
	}
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || GetClientTeam(c) != 3) continue;
		GetClientAbsOrigin(c, pos);
		if (TF2Util_IsPointInRespawnRoom(pos, c, true)) continue;
		float d = haveHatch ? GetVectorDistance(pos, hatch) : 0.0;
		if (best < 0.0 || d < best) { best = d; target = pos; }
	}

	if (best < 0.0)
	{
		// nobody out: hold the defence spot, or the hatch
		int m = -1;
		char name[32];
		while ((m = FindEntityByClassname(m, "info_target")) != -1)
		{
			GetEntPropString(m, Prop_Data, "m_iName", name, sizeof(name));
			if (StrEqual(name, "atlas_defend_red")) break;
		}
		if (m != -1) GetEntPropVector(m, Prop_Data, "m_vecAbsOrigin", target);
		else if (haveHatch) target = hatch;
		else return Plugin_Continue;
	}

	int flag = Flag();
	if (flag == -1) return Plugin_Continue;
	target[2] += 20.0;
	TeleportEntity(flag, target, NULL_VECTOR, NULL_VECTOR);
	return Plugin_Continue;
}

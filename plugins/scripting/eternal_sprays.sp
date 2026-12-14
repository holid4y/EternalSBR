#include <sourcemod>
#include <sdktools>

#pragma semicolon 1
#pragma newdecls required

public Plugin myinfo = {
	name = "Eternal Sprays",
	author = "RedeEternalBR",
	description = "Sprays stay through round restarts, reach late joiners and show who made them",
	version = "1.0"
};

// TF2 wipes every decal when a round restarts, and whoever joins later never sees the sprays
// already on the walls. Each player's last spray is kept and put back for everyone; aiming at
// one shows whose it is.

#define TRACE_RANGE 1200.0
#define NEAR_SPRAY  48.0

bool g_HasSpray[MAXPLAYERS + 1];
float g_SprayPos[MAXPLAYERS + 1][3];
int g_SprayEntity[MAXPLAYERS + 1];
bool g_Resending;
bool g_Shown[MAXPLAYERS + 1];   // a late joiner gets the sprays once
Handle g_Hud;

public void OnPluginStart()
{
	AddTempEntHook("Player Decal", Hook_PlayerDecal);
	HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("arena_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("player_spawn", Event_PlayerSpawn);
	g_Hud = CreateHudSynchronizer();
	CreateTimer(0.3, Timer_Aim, _, TIMER_REPEAT);
}

public void OnMapStart()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		g_HasSpray[i] = false;
		g_Shown[i] = false;
	}
}

public void OnClientDisconnect(int client)
{
	g_HasSpray[client] = false;
	g_Shown[client] = false;
}

public Action Hook_PlayerDecal(const char[] name, const int[] clients, int count, float delay)
{
	if (g_Resending)
		return Plugin_Continue;
	int client = TE_ReadNum("m_nPlayer");
	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return Plugin_Continue;
	TE_ReadVector("m_vecOrigin", g_SprayPos[client]);
	g_SprayEntity[client] = TE_ReadNum("m_nEntity");
	g_HasSpray[client] = true;
	return Plugin_Continue;
}

void SendSpray(int owner, int target)
{
	g_Resending = true;
	TE_Start("Player Decal");
	TE_WriteVector("m_vecOrigin", g_SprayPos[owner]);
	TE_WriteNum("m_nEntity", g_SprayEntity[owner]);
	TE_WriteNum("m_nPlayer", owner);
	if (target == 0)
		TE_SendToAll();
	else
		TE_SendToClient(target);
	g_Resending = false;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	CreateTimer(1.0, Timer_Restore, 0, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client != 0 && !IsFakeClient(client) && !g_Shown[client])
	{
		g_Shown[client] = true;
		CreateTimer(2.0, Timer_Restore, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
}

// userid 0: everyone (after a round restart); otherwise only that player
public Action Timer_Restore(Handle timer, int userid)
{
	int target = 0;
	if (userid != 0 && (target = GetClientOfUserId(userid)) == 0)
		return Plugin_Stop;
	for (int owner = 1; owner <= MaxClients; owner++)
	{
		if (g_HasSpray[owner] && IsClientInGame(owner))
			SendSpray(owner, target);
	}
	return Plugin_Stop;
}

public bool Trace_World(int entity, int mask)
{
	return entity > MaxClients;
}

public Action Timer_Aim(Handle timer)
{
	bool any = false;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_HasSpray[i])
		{
			any = true;
			break;
		}
	}
	if (!any)
		return Plugin_Continue;

	float eye[3], ang[3], end[3];
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client) || IsFakeClient(client))
			continue;
		GetClientEyePosition(client, eye);
		GetClientEyeAngles(client, ang);
		TR_TraceRayFilter(eye, ang, MASK_SOLID_BRUSHONLY, RayType_Infinite, Trace_World);
		if (!TR_DidHit())
			continue;
		TR_GetEndPosition(end);
		if (GetVectorDistance(eye, end) > TRACE_RANGE)
			continue;
		int best = 0;
		float bestDist = NEAR_SPRAY;
		for (int owner = 1; owner <= MaxClients; owner++)
		{
			if (!g_HasSpray[owner])
				continue;
			float d = GetVectorDistance(end, g_SprayPos[owner]);
			if (d < bestDist)
			{
				best = owner;
				bestDist = d;
			}
		}
		if (best == 0 || !IsClientInGame(best))
			continue;
		SetHudTextParams(-1.0, 0.58, 0.35, 255, 215, 0, 220, 0, 0.0, 0.0, 0.1);
		ShowSyncHudText(client, g_Hud, "Spray de %N", best);
	}
	return Plugin_Continue;
}

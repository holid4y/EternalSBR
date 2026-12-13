#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>

public Plugin myinfo = {
	name = "Eternal Bot Sense",
	author = "RedeEternalBR",
	description = "Tells bots where the enemy is in modes where they would otherwise wait for it",
	version = "1.0"
};

// TFBots only chase what they have seen. In VSH the boss starts in a spawn the bots can't path
// to, so they stand at their own spawn until he shows up; in MvM RED bots wait for robots to walk
// into them. Putting the enemy in the bot's own list of known entities makes the game's AI go
// after it the usual way (attack, chase the last known position).

Handle g_GetVision, g_AddKnown, g_Forget;
ConVar g_Range;

enum SenseMode { Sense_None, Sense_VSH, Sense_MvM };
SenseMode g_Mode = Sense_None;

public void OnPluginStart()
{
	GameData gd = new GameData("eternal_botsense.games");
	if (gd == null) SetFailState("gamedata eternal_botsense.games missing");

	StartPrepSDKCall(SDKCall_Player);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTFBot::GetVisionInterface");
	PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
	g_GetVision = EndPrepSDKCall();

	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "IVision::AddKnownEntity");
	PrepSDKCall_AddParameter(SDKType_CBaseEntity, SDKPass_Pointer);
	g_AddKnown = EndPrepSDKCall();

	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "IVision::ForgetEntity");
	PrepSDKCall_AddParameter(SDKType_CBaseEntity, SDKPass_Pointer);
	g_Forget = EndPrepSDKCall();
	delete gd;

	if (g_GetVision == null || g_AddKnown == null || g_Forget == null)
		SetFailState("could not set up the bot vision calls");

	g_Range = CreateConVar("eternal_botsense_mvm_range", "2500", "MvM: RED bots know about robots closer than this.", _, true, 0.0);
	CreateTimer(2.0, Timer_Sense, _, TIMER_REPEAT);
	OnMapStart();
}

public void OnMapStart()
{
	char map[PLATFORM_MAX_PATH], name[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	GetMapDisplayName(map, name, sizeof(name));
	if (StrContains(name, "vsh_", false) == 0 || StrContains(name, "arena_", false) == 0)
		g_Mode = Sense_VSH;
	else if (StrContains(name, "mvm_", false) == 0)
		g_Mode = Sense_MvM;
	else
		g_Mode = Sense_None;
}

// Forget and add again so the last known position is where the enemy is now.
void Tell(int bot, int target)
{
	Address vision = SDKCall(g_GetVision, bot);
	if (vision == Address_Null) return;
	SDKCall(g_Forget, vision, target);
	SDKCall(g_AddKnown, vision, target);
}

bool IsTarget(int client)
{
	return IsClientInGame(client) && IsPlayerAlive(client) && GetClientTeam(client) == view_as<int>(TFTeam_Blue)
		&& !(GetEntityFlags(client) & FL_NOTARGET);
}

public Action Timer_Sense(Handle timer)
{
	if (g_Mode == Sense_None || GameRules_GetRoundState() != RoundState_RoundRunning)
		return Plugin_Continue;

	float range = g_Range.FloatValue;
	float pos[3], other[3];
	for (int bot = 1; bot <= MaxClients; bot++)
	{
		if (!IsClientInGame(bot) || !IsFakeClient(bot) || !IsPlayerAlive(bot) || GetClientTeam(bot) != view_as<int>(TFTeam_Red))
			continue;
		GetClientAbsOrigin(bot, pos);
		for (int t = 1; t <= MaxClients; t++)
		{
			if (!IsTarget(t))
				continue;
			if (g_Mode == Sense_MvM)
			{
				GetClientAbsOrigin(t, other);
				if (GetVectorDistance(pos, other) > range)
					continue;
			}
			Tell(bot, t);
		}
	}
	return Plugin_Continue;
}

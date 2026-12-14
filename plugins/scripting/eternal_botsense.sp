#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
#include <tf_econ_data>
#include <tf2utils>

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
ConVar g_RangeAll;
ArrayList g_Dropped;   // dropped weapons outside spawn rooms, oldest first

enum SenseMode { Sense_All, Sense_VSH, Sense_MvM };
SenseMode g_Mode = Sense_All;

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

	g_Range = CreateConVar("eternal_botsense_mvm_range", "4000", "MvM: RED bots know about robots out of their spawn closer than this.", _, true, 0.0);
	g_RangeAll = CreateConVar("eternal_botsense_range", "3000", "Other modes: bots know about enemies closer than this (0 = off).", _, true, 0.0);
	CreateTimer(2.0, Timer_Sense, _, TIMER_REPEAT);
	CreateTimer(1.0, Timer_Hands, _, TIMER_REPEAT);
	CreateTimer(1.0, Timer_Metal, _, TIMER_REPEAT);
	HookEvent("post_inventory_application", Event_Inventory);
	OnMapStart();
}

public void OnMapStart()
{
	if (g_Dropped != null) g_Dropped.Clear();
	char map[PLATFORM_MAX_PATH], name[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	GetMapDisplayName(map, name, sizeof(name));
	if (StrContains(name, "vsh_", false) == 0 || StrContains(name, "arena_", false) == 0)
		g_Mode = Sense_VSH;
	else if (StrContains(name, "mvm_", false) == 0)
		g_Mode = Sense_MvM;
	else
		g_Mode = Sense_All;
}

// Forget and add again so the last known position is where the enemy is now.
void Tell(int bot, int target)
{
	Address vision = SDKCall(g_GetVision, bot);
	if (vision == Address_Null) return;
	SDKCall(g_Forget, vision, target);
	SDKCall(g_AddKnown, vision, target);
}

// An enemy the bot could plausibly have noticed: not a disguised or cloaked spy, not hiding in
// its own spawn room (the bot would only get stuck at the door).
bool IsTarget(int client, int team)
{
	if (!IsClientInGame(client) || !IsPlayerAlive(client) || GetClientTeam(client) != team || (GetEntityFlags(client) & FL_NOTARGET))
		return false;
	if (TF2_IsPlayerInCondition(client, TFCond_Disguised) || TF2_IsPlayerInCondition(client, TFCond_Cloaked))
		return false;
	float pos[3];
	GetClientAbsOrigin(client, pos);
	return !TF2Util_IsPointInRespawnRoom(pos, client, true);
}

public Action Timer_Sense(Handle timer)
{
	RoundState state = GameRules_GetRoundState();
	if (state != RoundState_RoundRunning && state != RoundState_Stalemate)
		return Plugin_Continue;

	// VSH: the boss is known everywhere; MvM: robots near RED; elsewhere: enemies near either team
	float range = g_Mode == Sense_MvM ? g_Range.FloatValue : g_Mode == Sense_All ? g_RangeAll.FloatValue : 0.0;
	if (g_Mode == Sense_All && range <= 0.0)
		return Plugin_Continue;
	float pos[3], other[3];
	for (int bot = 1; bot <= MaxClients; bot++)
	{
		if (!IsClientInGame(bot) || !IsFakeClient(bot) || !IsPlayerAlive(bot))
			continue;
		int team = GetClientTeam(bot);
		if (team < 2 || (g_Mode != Sense_All && team != view_as<int>(TFTeam_Red)))
			continue;
		int enemy = team == 2 ? 3 : 2;
		GetClientAbsOrigin(bot, pos);
		for (int t = 1; t <= MaxClients; t++)
		{
			if (!IsTarget(t, enemy))
				continue;
			if (range > 0.0)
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

// Weapons dropped inside a spawn room only pile up there (bots that switch class or die at the
// cabinet), so they go at once; elsewhere no more than 16 lie around, oldest first.

public void OnEntityCreated(int entity, const char[] classname)
{
	if (StrEqual(classname, "tf_dropped_weapon"))
		RequestFrame(Frame_Dropped, EntIndexToEntRef(entity));
}

void Frame_Dropped(int ref)
{
	int ent = EntRefToEntIndex(ref);
	if (ent == INVALID_ENT_REFERENCE)
		return;
	float pos[3];
	GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", pos);
	if (TF2Util_IsPointInRespawnRoom(pos, -1, false))
	{
		RemoveEntity(ent);
		return;
	}
	if (g_Dropped == null)
		g_Dropped = new ArrayList();
	g_Dropped.Push(ref);
	while (g_Dropped.Length > 16)
	{
		int old = EntRefToEntIndex(g_Dropped.Get(0));
		g_Dropped.Erase(0);
		if (old != INVALID_ENT_REFERENCE)
			RemoveEntity(old);
	}
}

// TFBot engineers spend every bit of metal on the sentry and then walk off for ammo, so the AI
// never gets to the dispenser and teleporter it would build next. Near its own sentry a bot
// engineer gets a little metal each second, about what a dispenser hands out.
public Action Timer_Metal(Handle timer)
{
	float pos[3], spos[3];
	int sentry = -1;
	while ((sentry = FindEntityByClassname(sentry, "obj_sentrygun")) != -1)
	{
		int eng = GetEntPropEnt(sentry, Prop_Send, "m_hBuilder");
		if (eng < 1 || eng > MaxClients || !IsClientInGame(eng) || !IsFakeClient(eng) || !IsPlayerAlive(eng)
			|| GetEntProp(sentry, Prop_Send, "m_bBuilding") || GetEntProp(sentry, Prop_Send, "m_bCarried"))
			continue;
		GetClientAbsOrigin(eng, pos);
		GetEntPropVector(sentry, Prop_Send, "m_vecOrigin", spos);
		if (GetVectorDistance(pos, spos) > 500.0)
			continue;
		int metal = GetEntProp(eng, Prop_Send, "m_iAmmo", _, 3);
		if (metal < 200)
			SetEntProp(eng, Prop_Send, "m_iAmmo", metal + 15 > 200 ? 200 : metal + 15, _, 3);
	}
	return Plugin_Continue;
}

// A bot without a weapon in hand T-poses and never fights: it happens when a weapon it held is
// taken away (Medieval, a swapped loadout). It takes out whatever it still has.
public Action Timer_Hands(Handle timer)
{
	for (int bot = 1; bot <= MaxClients; bot++)
	{
		if (!IsClientInGame(bot) || !IsFakeClient(bot) || !IsPlayerAlive(bot))
			continue;
		if (GetEntPropEnt(bot, Prop_Send, "m_hActiveWeapon") != -1)
			continue;
		for (int slot = TFWeaponSlot_Primary; slot <= TFWeaponSlot_Melee; slot++)
		{
			int w = GetPlayerWeaponSlot(bot, slot);
			if (w == -1)
				continue;
			char cls[64];
			GetEntityClassname(w, cls, sizeof(cls));
			FakeClientCommand(bot, "use %s", cls);
			if (GetEntPropEnt(bot, Prop_Send, "m_hActiveWeapon") == -1)
				SetEntPropEnt(bot, Prop_Send, "m_hActiveWeapon", w);
			break;
		}
	}
	return Plugin_Continue;
}

// A weapon made for another class has no animations on this one (T-pose); out it goes.
public void Event_Inventory(Event event, const char[] name, bool dontBroadcast)
{
	int bot = GetClientOfUserId(event.GetInt("userid"));
	if (bot != 0 && IsFakeClient(bot))
		CreateTimer(1.0, Timer_CheckWeapons, event.GetInt("userid"), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_CheckWeapons(Handle timer, int userid)
{
	int bot = GetClientOfUserId(userid);
	if (bot == 0 || !IsPlayerAlive(bot))
		return Plugin_Stop;
	TFClassType cls = TF2_GetPlayerClass(bot);
	for (int slot = TFWeaponSlot_Primary; slot <= TFWeaponSlot_Melee; slot++)
	{
		int w = GetPlayerWeaponSlot(bot, slot);
		if (w == -1)
			continue;
		int def = GetEntProp(w, Prop_Send, "m_iItemDefinitionIndex");
		if (!TF2Econ_IsValidItemDefinition(def))
			continue;
		// the entity class can differ from the item's (a scout pistol skin is tf_weapon_pistol) and
		// still work: only an item the class has no slot for is wrong
		if (TF2Econ_GetItemLoadoutSlot(def, cls) != -1)
			continue;
		char have[64];
		GetEntityClassname(w, have, sizeof(have));
		LogMessage("%N (%d) had weapon %d (%s) that isn't for its class, removed", bot, cls, def, have);
		RemovePlayerItem(bot, w);
		RemoveEntity(w);
	}
	return Plugin_Stop;
}

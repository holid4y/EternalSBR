#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
#include <dhooks>

public Plugin myinfo = {
	name = "Atlas Perception",
	author = "RedeEternalBR",
	description = "Human-like perception for TF2 bots: spies take a moment to be noticed after decloaking, exposed spies are remembered, snipers react like people",
	version = "1.0"
};

// decloaking spies
float g_DecloakAt[MAXPLAYERS + 1];
float g_DecloakDelay[MAXPLAYERS + 1];

// exposed spies
// A disguised spy caught taking damage or attacking is remembered by every enemy bot that saw it, and
// they keep hunting it until it gets far away, instead of forgetting it the moment it walks off.
Handle g_RealizeSpy;
bool g_Witness[MAXPLAYERS + 1][MAXPLAYERS + 1];   // [spy][bot]
float g_SpyHurtAt[MAXPLAYERS + 1];
#define SPY_FORGET_RANGE 1800.0

// sniper reaction
float g_SeenSince[MAXPLAYERS + 1][MAXPLAYERS + 1];   // [sniper][enemy]: when the enemy became continuously visible
float g_Reaction[MAXPLAYERS + 1][MAXPLAYERS + 1];

public void OnPluginStart()
{
	GameData gd = new GameData("atlas_perception.games");
	if (gd == null) SetFailState("gamedata atlas_perception.games missing");
	DynamicDetour dt = DynamicDetour.FromConf(gd, "CTFBotVision::IsIgnored");
	StartPrepSDKCall(SDKCall_Player);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTFBot::RealizeSpy");
	PrepSDKCall_AddParameter(SDKType_CBasePlayer, SDKPass_Pointer);
	g_RealizeSpy = EndPrepSDKCall();
	delete gd;
	if (g_RealizeSpy == null) SetFailState("could not resolve CTFBot::RealizeSpy");
	HookEvent("player_hurt", Event_Hurt);
	CreateTimer(0.25, Timer_SpyMemory, _, TIMER_REPEAT);
	if (dt == null || !dt.Enable(Hook_Post, Detour_IsIgnored)) SetFailState("could not detour CTFBotVision::IsIgnored");
	CreateTimer(0.1, Timer_SniperSight, _, TIMER_REPEAT);
}

public void OnClientPutInServer(int client)
{
	g_DecloakAt[client] = 0.0;
	g_SpyHurtAt[client] = 0.0;
	for (int i = 0; i <= MaxClients; i++) { g_Witness[client][i] = false; g_Witness[i][client] = false; }
	for (int i = 0; i <= MaxClients; i++) { g_SeenSince[client][i] = 0.0; g_SeenSince[i][client] = 0.0; }
}

public void TF2_OnConditionRemoved(int client, TFCond cond)
{
	if (cond != TFCond_Cloaked) return;
	// how long bots take to register a spy that just uncloaked: people need a moment to notice
	g_DecloakAt[client] = GetGameTime();
	g_DecloakDelay[client] = GetRandomFloat(0.7, 1.4);
	CreateTimer(g_DecloakDelay[client], Timer_DecloakNoticed, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

// Seeing (or hearing, up close) someone fade in gives a spy away even under a disguise: once the
// noticing delay is over, bots looking at the spot or right next to it know it is a spy.
public Action Timer_DecloakNoticed(Handle timer, any userid)
{
	int spy = GetClientOfUserId(userid);
	if (!IsSpy(spy) || TF2_IsPlayerInCondition(spy, TFCond_Cloaked)) return Plugin_Stop;
	int team = GetClientTeam(spy);
	float sp[3];
	GetClientEyePosition(spy, sp);
	for (int b = 1; b <= MaxClients; b++)
	{
		if (!IsClientInGame(b) || !IsFakeClient(b) || !IsPlayerAlive(b) || GetClientTeam(b) == team || GetClientTeam(b) < 2) continue;
		float d = Distance(b, spy);
		if (d > 1200.0 || !CanSee(b, spy)) continue;
		if (d > 250.0 && !Facing(b, sp, 0.3)) continue;
		g_Witness[spy][b] = true;
		SDKCall(g_RealizeSpy, b, spy);
	}
	return Plugin_Stop;
}

// is the point within ~70 degrees of where the bot is looking
bool Facing(int b, const float target[3], float minDot)
{
	float eye[3], ang[3], fwd[3], to[3];
	GetClientEyePosition(b, eye);
	GetClientEyeAngles(b, ang);
	GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);
	SubtractVectors(target, eye, to);
	NormalizeVector(to, to);
	return GetVectorDotProduct(fwd, to) >= minDot;
}

public MRESReturn Detour_IsIgnored(Address vision, DHookReturn ret, DHookParam params)
{
	if (ret.Value) return MRES_Ignored;
	if (params.IsNull(1)) return MRES_Ignored;
	int subject = params.Get(1);
	// Frogs (eternal_sentinel) and anything else flagged notarget aren't worth a look.
	if (subject >= 1 && subject <= MaxClients && IsClientInGame(subject) && (GetEntityFlags(subject) & FL_NOTARGET))
	{
		ret.Value = true;
		return MRES_Override;
	}
	if (subject < 1 || subject > MaxClients || !IsClientInGame(subject) || TF2_GetPlayerClass(subject) != TFClass_Spy) return MRES_Ignored;
	if (GetGameTime() - g_DecloakAt[subject] < g_DecloakDelay[subject])
	{
		ret.Value = true;
		return MRES_Override;
	}
	return MRES_Ignored;
}

// snipers: react after the target has been visible for a human reaction time
public bool WorldOnly(int entity, int mask) { return entity > MaxClients && !HasEntProp(entity, Prop_Send, "m_iUpgradeLevel"); }

bool CanSee(int a, int b)
{
	float p[3], q[3];
	GetClientEyePosition(a, p);
	GetClientEyePosition(b, q);
	TR_TraceRayFilter(p, q, MASK_VISIBLE, RayType_EndPoint, WorldOnly);
	return !TR_DidHit();
}

bool IsRifleSniper(int c)
{
	if (!IsClientInGame(c) || !IsFakeClient(c) || !IsPlayerAlive(c) || TF2_GetPlayerClass(c) != TFClass_Sniper) return false;
	int w = GetEntPropEnt(c, Prop_Send, "m_hActiveWeapon");
	if (w <= MaxClients) return false;
	char cls[40];
	GetEntityClassname(w, cls, sizeof(cls));
	return StrContains(cls, "tf_weapon_sniperrifle") == 0;   // not the Huntsman: releasing that fires it
}

public Action Timer_SniperSight(Handle timer)
{
	float now = GetGameTime();
	for (int s = 1; s <= MaxClients; s++)
	{
		if (!IsRifleSniper(s)) continue;
		int team = GetClientTeam(s);
		float sp[3];
		GetClientEyePosition(s, sp);
		for (int e = 1; e <= MaxClients; e++)
		{
			if (!IsClientInGame(e) || !IsPlayerAlive(e) || GetClientTeam(e) < 2 || GetClientTeam(e) == team) { g_SeenSince[s][e] = 0.0; continue; }
			float ep[3];
			GetClientEyePosition(e, ep);
			bool vis = GetVectorDistance(sp, ep) < 5000.0 && !TF2_IsPlayerInCondition(e, TFCond_Cloaked) && CanSee(s, e);
			if (!vis) { g_SeenSince[s][e] = 0.0; continue; }
			if (g_SeenSince[s][e] == 0.0)
			{
				g_SeenSince[s][e] = now;
				// reaction grows a little with distance: a far target takes longer to line up
				g_Reaction[s][e] = GetRandomFloat(0.45, 0.8) + GetVectorDistance(sp, ep) / 8000.0;
			}
		}
	}
	return Plugin_Continue;
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
	if (!(buttons & IN_ATTACK) || !IsRifleSniper(client)) return Plugin_Continue;
	float eye[3], fwd[3], now = GetGameTime();
	GetClientEyePosition(client, eye);
	GetAngleVectors(angles, fwd, NULL_VECTOR, NULL_VECTOR);
	int team = GetClientTeam(client);
	for (int e = 1; e <= MaxClients; e++)
	{
		if (g_SeenSince[client][e] == 0.0 || !IsClientInGame(e) || !IsPlayerAlive(e) || GetClientTeam(e) == team) continue;
		float ep[3], dir[3];
		GetClientEyePosition(e, ep);
		ep[2] -= 20.0;
		SubtractVectors(ep, eye, dir);
		NormalizeVector(dir, dir);
		if (GetVectorDotProduct(fwd, dir) < 0.9945) continue;   // within ~6 degrees of the crosshair
		if (now - g_SeenSince[client][e] >= g_Reaction[client][e]) return Plugin_Continue;   // reacted: may shoot
		break;
	}
	// nobody visible in the crosshair yet, or not reacted yet: no shot (no firing at walls either)
	buttons &= ~IN_ATTACK;
	return Plugin_Changed;
}

bool IsSpy(int c) { return c > 0 && c <= MaxClients && IsClientInGame(c) && IsPlayerAlive(c) && TF2_GetPlayerClass(c) == TFClass_Spy; }

float Distance(int a, int b)
{
	float p[3], q[3];
	GetClientAbsOrigin(a, p);
	GetClientAbsOrigin(b, q);
	return GetVectorDistance(p, q);
}

// every enemy bot that can see the spy right now, within range, remembers it
void Expose(int spy, float range)
{
	int team = GetClientTeam(spy);
	for (int b = 1; b <= MaxClients; b++)
	{
		if (!IsClientInGame(b) || !IsFakeClient(b) || !IsPlayerAlive(b) || GetClientTeam(b) == team || GetClientTeam(b) < 2) continue;
		if (g_Witness[spy][b] || Distance(b, spy) > range || !CanSee(b, spy)) continue;
		g_Witness[spy][b] = true;
		SDKCall(g_RealizeSpy, b, spy);
	}
}

public void Event_Hurt(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));
	// a "teammate" that bleeds, or a spy that just struck someone
	if (IsSpy(victim) && attacker != victim) { g_SpyHurtAt[victim] = GetGameTime(); Expose(victim, SPY_FORGET_RANGE); }
	if (IsSpy(attacker) && attacker != victim) { g_SpyHurtAt[attacker] = GetGameTime(); Expose(attacker, SPY_FORGET_RANGE); }
}

public Action Timer_SpyMemory(Handle timer)
{
	float now = GetGameTime();
	for (int spy = 1; spy <= MaxClients; spy++)
	{
		bool any = false;
		for (int b = 1; b <= MaxClients; b++) if (g_Witness[spy][b]) { any = true; break; }
		if (!any) continue;
		if (!IsSpy(spy))
		{
			for (int b = 1; b <= MaxClients; b++) g_Witness[spy][b] = false;
			continue;
		}
		// bots near a fight with a spy that is still bleeding join in when they see it
		if (now - g_SpyHurtAt[spy] < 2.0) Expose(spy, 700.0);
		bool cloaked = TF2_IsPlayerInCondition(spy, TFCond_Cloaked);
		for (int b = 1; b <= MaxClients; b++)
		{
			if (!g_Witness[spy][b]) continue;
			if (!IsClientInGame(b) || !IsPlayerAlive(b) || Distance(b, spy) > SPY_FORGET_RANGE)
			{
				g_Witness[spy][b] = false;   // too far away now: fair to lose track
				continue;
			}
			// an invisible spy is not tracked through its cloak; the memory waits for it to show again
			if (!cloaked) SDKCall(g_RealizeSpy, b, spy);
		}
	}
	return Plugin_Continue;
}

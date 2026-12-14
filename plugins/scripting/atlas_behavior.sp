#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
#include <actions>
#include <tf2utils>

public Plugin myinfo = {
	name = "Atlas Behavior",
	author = "RedeEternalBR",
	description = "Adjusts TFBot behaviours from inside their own decision tree (Actions extension)",
	version = "1.0"
};

// TFBot decisions live in NextBot actions (MainAction > TacticalMonitor > ScenarioMonitor > ...).
// The Actions extension lets a plugin listen to one action and answer for it, so the changes below
// are made where the bot itself decides, with the game's own actions doing the work.

Handle g_SeekAndDestroy;     // CTFBotSeekAndDestroy::CTFBotSeekAndDestroy(float duration), called on Actions-allocated memory
int g_SeekAndDestroySize;
ArrayList g_OurHunts;        // addresses of SeekAndDestroy actions this plugin built, until they are hooked
ConVar g_Debug;
float g_HuntNext[MAXPLAYERS + 1];
float g_ActionSince[MAXPLAYERS + 1][2];   // [client][0] RetreatToCover start, [1] SpyLurk start
float g_LurkLimit[MAXPLAYERS + 1];
float g_LastPatient[MAXPLAYERS + 1];
float g_InSpawnSince[MAXPLAYERS + 1];  // 0 = not in its spawn room
bool g_LeaveSpawn[MAXPLAYERS + 1];   // when the medic last had someone on the beam
Handle g_ClassAction;        // CTFBotScenarioMonitor::DesiredScenarioAndClassAction
bool g_MvM;
bool g_Arena;                // Versus Saxton Hale: no objective to build for, capture or defend

public void OnPluginStart()
{
	GameData gd = new GameData("atlas_behavior.games");
	if (gd == null) SetFailState("gamedata atlas_behavior.games missing");
	g_SeekAndDestroySize = gd.GetOffset("CTFBotSeekAndDestroy::size");
	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTFBotSeekAndDestroy::CTFBotSeekAndDestroy");
	PrepSDKCall_AddParameter(SDKType_Float, SDKPass_Plain);
	g_SeekAndDestroy = EndPrepSDKCall();
	StartPrepSDKCall(SDKCall_Raw);
	if (PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTFBotScenarioMonitor::DesiredScenarioAndClassAction"))
	{
		PrepSDKCall_AddParameter(SDKType_CBasePlayer, SDKPass_Pointer);
		PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
		g_ClassAction = EndPrepSDKCall();
	}
	delete gd;
	if (g_ClassAction == null) LogError("DesiredScenarioAndClassAction not found: RED engineers in MvM keep the robot behaviour");
	if (g_SeekAndDestroySize <= 0 || g_SeekAndDestroy == null) SetFailState("could not set up CTFBotSeekAndDestroy");
	g_OurHunts = new ArrayList();
	RegServerCmd("atlas_actions", Cmd_Actions, "print every bot's current behaviour stack");
	g_Debug = CreateConVar("atlas_behavior_debug", "0", "log every behaviour change this plugin makes");
	CreateTimer(2.0, Timer_Spawn, _, TIMER_REPEAT);
}

public void OnMapStart()
{
	g_Arena = false;
}

public void OnConfigsExecuted()
{
	// Zombie Infection has no objective either: same hunting as in arena.
	char map[PLATFORM_MAX_PATH], name[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	GetMapDisplayName(map, name, sizeof(name));
	g_Arena = FindEntityByClassname(-1, "tf_logic_arena") != -1 || StrContains(name, "zi_", false) == 0;
	g_MvM = GameRules_GetProp("m_bPlayingMannVsMachine") != 0;
}

public void OnClientPutInServer(int client)
{
	g_HuntNext[client] = 0.0;
	g_ActionSince[client][0] = g_ActionSince[client][1] = 0.0;
	g_LastPatient[client] = 0.0;
	g_InSpawnSince[client] = 0.0;
	g_LeaveSpawn[client] = false;
}

public void OnActionCreated(BehaviorAction action, int actor, const char[] name, ActionId id)
{
	if (StrEqual(name, "ScenarioMonitor"))
	{
		action.OnUpdate = Monitor_OnUpdate;
		return;
	}
	if (StrEqual(name, "SeekAndDestroy"))
	{
		int i = g_OurHunts.FindValue(action);
		if (i != -1)
		{
			g_OurHunts.Erase(i);
			action.OnUpdatePost = Hunt_OnUpdatePost;
		}
		return;
	}
	if (actor < 1 || actor > MaxClients || !IsClientInGame(actor) || !IsFakeClient(actor)) return;
	// MvM: the robots play the mission their own way; only the RED defenders are ours
	if (g_MvM && GetClientTeam(actor) != view_as<int>(TFTeam_Red)) return;
	if (g_MvM && StrEqual(name, "MvMEngineerIdle") && g_ClassAction != null)
	{
		action.OnUpdate = MvMEngineer_OnUpdate;
		return;
	}
	// In VSH the bots would wait at spawn: engineers for a building spot that doesn't exist,
	// everyone else for a point that stays locked. They go after the enemy instead.
	if (g_Arena && (StrEqual(name, "EngineerBuild") || StrEqual(name, "CapturePoint") || StrEqual(name, "DefendPoint")))
	{
		action.OnUpdate = Arena_OnUpdate;
		return;
	}
	if (g_Arena && StrEqual(name, "SniperLurk"))
	{
		g_ActionSince[actor][1] = GetGameTime();
		action.OnUpdate = ArenaLurk_OnUpdate;
		return;
	}
	if (StrEqual(name, "Heal"))
	{
		g_LastPatient[actor] = GetGameTime();
		action.OnUpdate = g_Arena ? ArenaHeal_OnUpdate : Heal_OnUpdate;
		return;
	}
	if (StrEqual(name, "RetreatToCover"))
	{
		g_ActionSince[actor][0] = GetGameTime();
		action.OnUpdate = RetreatToCover_OnUpdate;
	}
	else if (StrEqual(name, "DefendPoint"))
		action.OnUpdate = DefendPoint_OnUpdate;   // the class is checked per update: it may not be set yet here
	else if (StrEqual(name, "SpyLurk"))
	{
		g_ActionSince[actor][1] = GetGameTime();
		g_LurkLimit[actor] = GetRandomFloat(15.0, 25.0);
		action.OnUpdate = SpyLurk_OnUpdate;
	}
}

// Back in cover the bot waits while being healed; with a bot medic on it that never ends. Once it
// is back to full health, the retreat is over.
Action RetreatToCover_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	if (GetGameTime() - g_ActionSince[actor][0] < 2.5) return Plugin_Continue;
	if (GetClientHealth(actor) < GetEntProp(actor, Prop_Data, "m_iMaxHealth")) return Plugin_Continue;
	return action.Done("healed up");
}

Action Arena_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	BehaviorAction hunt = SeekAndDestroy(GetRandomFloat(40.0, 60.0));
	if (hunt == INVALID_ACTION) return Plugin_Continue;
	if (g_Debug.BoolValue) PrintToServer("atlas_behavior: %N hunts (arena)", actor);
	return action.SuspendFor(hunt, "arena: hunting the enemy");
}

// A sniper lurks where it spawned; in the arena the boss is never coming to that spot.
Action ArenaLurk_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	if (GetGameTime() - g_ActionSince[actor][1] < 12.0) return Plugin_Continue;
	g_ActionSince[actor][1] = GetGameTime() + 30.0;   // the next lurk waits for this hunt
	BehaviorAction hunt = SeekAndDestroy(GetRandomFloat(25.0, 40.0));
	if (hunt == INVALID_ACTION) return Plugin_Continue;
	return action.SuspendFor(hunt, "arena: nothing comes to the sniper nest");
}

// Two bot medics end up healing each other at spawn forever. A medic with nobody but medics
// left to heal goes fighting.
Action ArenaHeal_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	if (!HasMedigun(actor)) return Heal_OnUpdate(action, actor, interval, result);
	int team = GetClientTeam(actor);
	for (int c = 1; c <= MaxClients; c++)
	{
		if (c != actor && IsClientInGame(c) && IsPlayerAlive(c) && GetClientTeam(c) == team && TF2_GetPlayerClass(c) != TFClass_Medic)
			return Plugin_Continue;
	}
	BehaviorAction hunt = SeekAndDestroy(GetRandomFloat(20.0, 30.0));
	if (hunt == INVALID_ACTION) return Plugin_Continue;
	return action.SuspendFor(hunt, "arena: only medics left to heal");
}

// The bot medic stays in Heal even without a medigun (Medieval) and waits at spawn when nobody it
// likes to heal is around. Without a beam to use, it fights; with nobody to heal for a while, it
// goes where the fighting is, which is also where the patients turn up.
bool HasMedigun(int actor)
{
	int w = GetPlayerWeaponSlot(actor, TFWeaponSlot_Secondary);
	char cls[32];
	return w != -1 && GetEntityClassname(w, cls, sizeof(cls)) && StrEqual(cls, "tf_weapon_medigun");
}

Action Heal_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	float now = GetGameTime();
	if (HasMedigun(actor))
	{
		int gun = GetPlayerWeaponSlot(actor, TFWeaponSlot_Secondary);
		if (GetEntPropEnt(gun, Prop_Send, "m_hHealingTarget") != -1)
		{
			g_LastPatient[actor] = now;
			return Plugin_Continue;
		}
		if (now - g_LastPatient[actor] < 6.0) return Plugin_Continue;
	}
	g_LastPatient[actor] = now + 15.0;   // after the hunt it looks for patients again
	BehaviorAction hunt = SeekAndDestroy(GetRandomFloat(15.0, 25.0));
	if (hunt == INVALID_ACTION) return Plugin_Continue;
	return action.SuspendFor(hunt, HasMedigun(actor) ? "nobody to heal here" : "no medigun");
}

// A RED engineer in MvM gets the robots' behaviour (walk to a robot nest). Asked with the MvM flag
// off for the length of the call, the game hands back the normal one, EngineerBuild, which builds
// on the spot engineers.nut picked (the gate being held, then the hatch). Same tick: no client sees it.
Action MvMEngineer_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	BehaviorAction monitor = action.Parent;
	if (monitor == INVALID_ACTION) return Plugin_Continue;
	GameRules_SetProp("m_bPlayingMannVsMachine", 0, _, _, false);
	BehaviorAction build = view_as<BehaviorAction>(SDKCall(g_ClassAction, monitor, actor));
	GameRules_SetProp("m_bPlayingMannVsMachine", 1, _, _, false);
	if (build == INVALID_ACTION) return Plugin_Continue;
	return action.ChangeTo(build, "RED engineer builds for the team");
}

// No bot stays in its spawn room once the round is on, whatever kept it there (a spot it can't
// reach, a point it waits for, nobody to heal). ScenarioMonitor holds every class behaviour, so
// suspending it for a hunt takes the bot out whatever it was doing; afterwards it carries on.
public Action Timer_Spawn(Handle timer)
{
	float now = GetGameTime();
	RoundState state = GameRules_GetRoundState();
	bool live = (state == RoundState_RoundRunning || state == RoundState_Stalemate) && !GameRules_GetProp("m_bInSetup");
	float pos[3];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsFakeClient(c) || !IsPlayerAlive(c) || g_MvM || !live)
		{
			g_InSpawnSince[c] = 0.0;
			continue;
		}
		GetClientAbsOrigin(c, pos);
		if (!TF2Util_IsPointInRespawnRoom(pos, c, true))
		{
			g_InSpawnSince[c] = 0.0;
			continue;
		}
		if (g_InSpawnSince[c] == 0.0)
			g_InSpawnSince[c] = now;
		else if (now - g_InSpawnSince[c] > 10.0)
		{
			g_LeaveSpawn[c] = true;
			g_InSpawnSince[c] = now;   // one push, then another 10 s if it comes back
		}
	}
	return Plugin_Continue;
}

Action Monitor_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	if (!g_LeaveSpawn[actor]) return Plugin_Continue;
	g_LeaveSpawn[actor] = false;
	BehaviorAction hunt = SeekAndDestroy(GetRandomFloat(20.0, 30.0));
	if (hunt == INVALID_ACTION) return Plugin_Continue;
	if (g_Debug.BoolValue) PrintToServer("atlas_behavior: %N leaves its spawn room", actor);
	return action.SuspendFor(hunt, "out of the spawn room");
}

// the game's own roaming hunt, built the way CTFBotCapturePoint::Update builds it
BehaviorAction SeekAndDestroy(float duration)
{
	BehaviorAction a = ActionsManager.Allocate(g_SeekAndDestroySize);
	if (a == INVALID_ACTION) return INVALID_ACTION;
	SDKCall(g_SeekAndDestroy, view_as<Address>(a), duration);
	g_OurHunts.Push(a);   // OnActionCreated reports it once the bot starts it
	if (g_OurHunts.Length > 64) g_OurHunts.Erase(0);
	return a;
}

// A scout parked on a point its team already holds is wasted: it roams and picks fights around
// the map now and then, the way scouts play, and falls back when the point is contested.
Action DefendPoint_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	float now = GetGameTime();
	if (now < g_HuntNext[actor] || TF2_GetPlayerClass(actor) != TFClass_Scout) return Plugin_Continue;
	g_HuntNext[actor] = now + GetRandomFloat(30.0, 50.0);    // one hunt, then a stretch on the point
	BehaviorAction hunt = SeekAndDestroy(GetRandomFloat(20.0, 35.0));
	if (g_Debug.BoolValue) PrintToServer("atlas_behavior: %N starts hunting (action %x)", actor, hunt);
	if (hunt == INVALID_ACTION) return Plugin_Continue;
	return action.SuspendFor(hunt, "hunting while the point is held");
}

// SeekAndDestroy gives up once the round clock is under tf_bot_offense_must_push_time, a rule for
// attackers; a defender's hunt keeps going until its own duration or the point being contested.
Action Hunt_OnUpdatePost(BehaviorAction action, int actor, float interval, ActionResult result)
{
	if (result.type != DONE) return Plugin_Continue;
	char reason[64];
	result.GetReason(reason, sizeof(reason));
	if (!StrEqual(reason, "Time to push for the objective")) return Plugin_Continue;
	result.type = CONTINUE;
	return Plugin_Changed;
}

// A spy waiting in one spot with nobody coming moves on instead of lurking forever.
Action SpyLurk_OnUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
	if (GetGameTime() - g_ActionSince[actor][1] < g_LurkLimit[actor]) return Plugin_Continue;
	return action.Done("nobody came, moving on");
}

// diagnostics
char g_Chain[512];

void AppendAction(BehaviorAction action)
{
	char name[64];
	action.GetName(name, sizeof(name));
	if (g_Chain[0]) StrCat(g_Chain, sizeof(g_Chain), " > ");
	StrCat(g_Chain, sizeof(g_Chain), name);
}

Action Cmd_Actions(int args)
{
	char cls[16], name[64];
	float pos[3];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsFakeClient(c) || !IsPlayerAlive(c)) continue;
		g_Chain[0] = '\0';
		ActionsManager.Iterator(c, AppendAction);
		GetClientName(c, name, sizeof(name));
		GetClientAbsOrigin(c, pos);
		TF2_GetClassName(TF2_GetPlayerClass(c), cls, sizeof(cls));
		PrintToServer("atlas_actions %s [%s t%d] (%.0f %.0f %.0f): %s", name, cls, GetClientTeam(c), pos[0], pos[1], pos[2], g_Chain);
	}
	return Plugin_Handled;
}

void TF2_GetClassName(TFClassType cls, char[] out, int len)
{
	static const char names[][] = { "?", "scout", "sniper", "soldier", "demo", "medic", "heavy", "pyro", "spy", "engi" };
	strcopy(out, len, names[view_as<int>(cls) < sizeof(names) ? view_as<int>(cls) : 0]);
}

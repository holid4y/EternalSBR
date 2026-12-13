#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
#include <actions>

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

public void OnPluginStart()
{
	GameData gd = new GameData("atlas_behavior.games");
	if (gd == null) SetFailState("gamedata atlas_behavior.games missing");
	g_SeekAndDestroySize = gd.GetOffset("CTFBotSeekAndDestroy::size");
	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTFBotSeekAndDestroy::CTFBotSeekAndDestroy");
	PrepSDKCall_AddParameter(SDKType_Float, SDKPass_Plain);
	g_SeekAndDestroy = EndPrepSDKCall();
	delete gd;
	if (g_SeekAndDestroySize <= 0 || g_SeekAndDestroy == null) SetFailState("could not set up CTFBotSeekAndDestroy");
	g_OurHunts = new ArrayList();
	RegServerCmd("atlas_actions", Cmd_Actions, "print every bot's current behaviour stack");
	g_Debug = CreateConVar("atlas_behavior_debug", "0", "log every behaviour change this plugin makes");
}

public void OnClientPutInServer(int client)
{
	g_HuntNext[client] = 0.0;
	g_ActionSince[client][0] = g_ActionSince[client][1] = 0.0;
}

public void OnActionCreated(BehaviorAction action, int actor, const char[] name, ActionId id)
{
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

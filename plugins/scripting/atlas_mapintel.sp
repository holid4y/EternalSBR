#include <sourcemod>

public Plugin myinfo = { name = "Atlas Map Intel", author = "RedeEternalBR", description = "Loads the nav-based engineer placement script each round", version = "1.0" };

// scripts/vscripts/atlas/engineers.nut builds its state from the live map and keeps a
// think entity, which the round restart deletes, so it is re-run on every round start.

public void OnPluginStart()
{
	HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	if (IsServerProcessing()) Load(null);
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	// spawn points and objective resource settle a moment after the event
	CreateTimer(1.0, Load, _, TIMER_FLAG_NO_MAPCHANGE);
}

Action Load(Handle timer)
{
	ServerCommand("script_execute atlas/engineers");
	return Plugin_Stop;
}

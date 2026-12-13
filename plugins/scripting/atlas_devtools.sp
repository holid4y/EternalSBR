#include <sourcemod>
#include <sdktools>

public Plugin myinfo = { name = "Atlas Dev Tools", author = "RedeEternalBR", description = "Server-console helpers for bot development", version = "1.0" };

public void OnPluginStart()
{
	RegServerCmd("atlas_hint", Cmd_Hint, "atlas_hint <classname> <team 2|3> <x> <y> <z> [yaw]");
	RegServerCmd("atlas_points", Cmd_Points, "list control points");
	RegServerCmd("atlas_buildings", Cmd_Buildings, "list engineer buildings");
	RegServerCmd("atlas_players", Cmd_Players, "list player positions");
	RegServerCmd("atlas_hints", Cmd_Hints, "list bot hint entities");
	RegServerCmd("atlas_uncheat", Cmd_Uncheat, "atlas_uncheat <command>: drop FCVAR_CHEAT from one command (dev only)");
	RegServerCmd("atlas_recheat", Cmd_Recheat, "atlas_recheat <command>: put FCVAR_CHEAT back on one command");
	RegServerCmd("atlas_time", Cmd_Time, "atlas_time <command>: run a console command now and print how long it took");
	RegServerCmd("atlas_reset_engineers", Cmd_ResetEng, "atlas_reset_engineers <team>: destroy that team's buildings and kill its engineers");
}

Action Cmd_Hint(int args)
{
	if (args < 5) { PrintToServer("usage: atlas_hint <classname> <team> <x> <y> <z> [yaw]"); return Plugin_Handled; }
	char cls[48], a[16];
	GetCmdArg(1, cls, sizeof(cls));
	float pos[3], ang[3];
	for (int i = 0; i < 3; i++) { GetCmdArg(3 + i, a, sizeof(a)); pos[i] = StringToFloat(a); }
	if (args >= 6) { GetCmdArg(6, a, sizeof(a)); ang[1] = StringToFloat(a); }
	GetCmdArg(2, a, sizeof(a));
	int ent = CreateEntityByName(cls);
	if (ent == -1) { PrintToServer("cannot create %s", cls); return Plugin_Handled; }
	DispatchKeyValue(ent, "TeamNum", a);
	DispatchKeyValue(ent, "targetname", "atlas_devhint");
	DispatchSpawn(ent);
	ActivateEntity(ent);
	TeleportEntity(ent, pos, ang, NULL_VECTOR);
	SetEntProp(ent, Prop_Send, "m_iTeamNum", StringToInt(a));
	PrintToServer("created %s #%d team %s at %.0f %.0f %.0f", cls, ent, a, pos[0], pos[1], pos[2]);
	return Plugin_Handled;
}

Action Cmd_Points(int args)
{
	int ent = -1;
	while ((ent = FindEntityByClassname(ent, "team_control_point")) != -1)
	{
		float p[3];
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", p);
		PrintToServer("cp idx=%d team=%d at %.0f %.0f %.0f", GetEntProp(ent, Prop_Data, "m_iPointIndex"), GetEntProp(ent, Prop_Send, "m_iTeamNum"), p[0], p[1], p[2]);
	}
	return Plugin_Handled;
}

Action Cmd_Buildings(int args)
{
	static const char cls[][] = {"obj_sentrygun", "obj_dispenser", "obj_teleporter"};
	for (int k = 0; k < 3; k++)
	{
		int ent = -1;
		while ((ent = FindEntityByClassname(ent, cls[k])) != -1)
		{
			float p[3];
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", p);
			PrintToServer("%s team=%d at %.0f %.0f %.0f", cls[k], GetEntProp(ent, Prop_Send, "m_iTeamNum"), p[0], p[1], p[2]);
		}
	}
	return Plugin_Handled;
}

Action Cmd_Players(int args)
{
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c)) continue;
		float p[3];
		GetClientAbsOrigin(c, p);
		PrintToServer("player %N team=%d class=%d at %.0f %.0f %.0f", c, GetClientTeam(c), GetEntProp(c, Prop_Send, "m_iClass"), p[0], p[1], p[2]);
	}
	return Plugin_Handled;
}

Action Cmd_Hints(int args)
{
	static const char cls[][] = {"bot_hint_sentrygun", "bot_hint_teleporter_exit", "func_tfbot_hint", "bot_hint_engineer_nest"};
	for (int k = 0; k < 4; k++)
	{
		int ent = -1;
		while ((ent = FindEntityByClassname(ent, cls[k])) != -1)
		{
			float p[3];
			GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", p);
			PrintToServer("%s #%d team=%d disabled=%d count=%d owner=%d at %.0f %.0f %.0f", cls[k], ent, GetEntProp(ent, Prop_Send, "m_iTeamNum"),
				GetEntData(ent, 0x3a0, 1), GetEntData(ent, 0x3ac, 4), GetEntData(ent, 0x3c8, 4), p[0], p[1], p[2]);
		}
	}
	return Plugin_Handled;
}

Action Cmd_ResetEng(int args)
{
	char a[8];
	GetCmdArg(1, a, sizeof(a));
	int team = StringToInt(a);
	static const char cls[][] = {"obj_sentrygun", "obj_dispenser", "obj_teleporter"};
	for (int k = 0; k < 3; k++)
	{
		int ent = -1;
		while ((ent = FindEntityByClassname(ent, cls[k])) != -1)
			if (GetEntProp(ent, Prop_Send, "m_iTeamNum") == team) SetVariantInt(9999), AcceptEntityInput(ent, "RemoveHealth");
	}
	for (int c = 1; c <= MaxClients; c++)
		if (args < 2 && IsClientInGame(c) && IsPlayerAlive(c) && GetClientTeam(c) == team && GetEntProp(c, Prop_Send, "m_iClass") == 9) ForcePlayerSuicide(c);
	PrintToServer("reset engineers of team %d", team);
	return Plugin_Handled;
}

Action Cmd_Time(int args)
{
	char cmd[512];
	GetCmdArgString(cmd, sizeof(cmd));
	DataPack dp = new DataPack();
	dp.WriteString(cmd);
	RequestFrame(Frame_Time, dp);
	return Plugin_Handled;
}

void Frame_Time(DataPack dp)
{
	char cmd[512], out[4096];
	dp.Reset();
	dp.ReadString(cmd, sizeof(cmd));
	delete dp;
	float t = GetEngineTime();
	ServerCommandEx(out, sizeof(out), "%s", cmd);
	float ms = (GetEngineTime() - t) * 1000.0;
	PrintToServer("%s", out);
	PrintToServer("atlas_time: %.2f ms", ms);
}

Action Cmd_Uncheat(int args)
{
	char name[64];
	GetCmdArg(1, name, sizeof(name));
	int flags = GetCommandFlags(name);
	if (flags == INVALID_FCVAR_FLAGS) { PrintToServer("no such command %s", name); return Plugin_Handled; }
	SetCommandFlags(name, flags & ~FCVAR_CHEAT);
	PrintToServer("%s: cheat flag removed", name);
	return Plugin_Handled;
}

Action Cmd_Recheat(int args)
{
	char name[64];
	GetCmdArg(1, name, sizeof(name));
	int flags = GetCommandFlags(name);
	if (flags == INVALID_FCVAR_FLAGS) { PrintToServer("no such command %s", name); return Plugin_Handled; }
	SetCommandFlags(name, flags | FCVAR_CHEAT);
	PrintToServer("%s: cheat flag restored", name);
	return Plugin_Handled;
}

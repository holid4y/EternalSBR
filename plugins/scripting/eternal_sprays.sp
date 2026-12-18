#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <clientprefs>
#include <morecolors>

#pragma semicolon 1
#pragma newdecls required

public Plugin myinfo = {
	name = "Eternal Sprays",
	author = "RedeEternalBR",
	description = "Sprays stay through round restarts, reach late joiners and show who made them; adult content only for 18+",
	version = "1.1"
};

// TF2 wipes every decal when a round restarts, and whoever joins later never sees the sprays
// already on the walls. Each player's last spray is saved and replayed for everyone, and aiming at
// one shows whose it is.
//
// Sprays and items with a player's own picture on them (Conscientious Objector, Photo Badge, Clan
// Pride, Flair!) can be adult content, so they only reach players who said they are 18 or older.
// Players are prompted once on first spawn and see no sprays until they opt in.

#define TRACE_RANGE 1200.0
#define NEAR_SPRAY  48.0

bool g_HasSpray[MAXPLAYERS + 1];
float g_SprayPos[MAXPLAYERS + 1][3];
int g_SprayEntity[MAXPLAYERS + 1];
bool g_Resending;
bool g_Shown[MAXPLAYERS + 1];   // a late joiner gets the sprays once
Handle g_Hud;

enum
{
	Age_Unknown = 0,
	Age_Adult,
	Age_Minor
};
Cookie g_AgeCookie;
int g_Age[MAXPLAYERS + 1];
bool g_Asked[MAXPLAYERS + 1];   // asked this connection

static const int g_PictureItems[] = { 474, 619, 623, 625 };

public void OnPluginStart()
{
	AddTempEntHook("Player Decal", Hook_PlayerDecal);
	HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("arena_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("player_spawn", Event_PlayerSpawn);
	g_Hud = CreateHudSynchronizer();
	CreateTimer(0.3, Timer_Aim, _, TIMER_REPEAT);

	g_AgeCookie = new Cookie("eternal_age", "1 = 18 ou mais, 2 = menos de 18", CookieAccess_Protected);
	RegConsoleCmd("sm_idade", Cmd_Age, "Muda a resposta de idade (sprays e placas com conteúdo adulto).");
	RegConsoleCmd("sm_age", Cmd_Age, "Change your age answer (adult sprays and signs).");
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i) && AreClientCookiesCached(i))
			OnClientCookiesCached(i);

	// late load: items already in the world
	int ent = -1;
	while ((ent = FindEntityByClassname(ent, "tf_wearable")) != -1)
		WatchItem(ent);
	ent = -1;
	while ((ent = FindEntityByClassname(ent, "tf_weapon_*")) != -1)
		WatchItem(ent);
}

public void OnClientCookiesCached(int client)
{
	char v[4];
	g_AgeCookie.Get(client, v, sizeof(v));
	g_Age[client] = StringToInt(v);
	if (g_Age[client] != Age_Adult && g_Age[client] != Age_Minor)
		g_Age[client] = Age_Unknown;
}

bool SeesAdult(int client)
{
	return g_Age[client] == Age_Adult;
}

public Action Cmd_Age(int client, int args)
{
	if (client != 0)
		AskAge(client);
	return Plugin_Handled;
}

void AskAge(int client)
{
	Menu menu = new Menu(Menu_Age);
	menu.SetTitle("Este servidor permite sprays e placas\ncom conteúdo adulto.\n \nVocê tem 18 anos ou mais?\n ");
	menu.AddItem("1", "Sim, tenho 18 ou mais (mostrar tudo)");
	menu.AddItem("2", "Não, tenho menos de 18 (esconder)");
	menu.ExitButton = false;
	menu.Display(client, MENU_TIME_FOREVER);
}

public int Menu_Age(Menu menu, MenuAction action, int client, int item)
{
	if (action == MenuAction_End)
		delete menu;
	else if (action == MenuAction_Cancel && client > 0 && client <= MaxClients)
		g_Asked[client] = false;   // another menu took its place: ask again on the next spawn
	else if (action == MenuAction_Select)
	{
		char v[4];
		menu.GetItem(item, v, sizeof(v));
		int before = g_Age[client];
		g_Age[client] = StringToInt(v);
		if (AreClientCookiesCached(client))
			g_AgeCookie.Set(client, v);
		if (g_Age[client] == Age_Adult)
		{
			MC_PrintToChat(client, "{gold}[RedeEternalBR]{default} Sprays e placas liberados. Para mudar, digite {gold}!idade{default}.");
			if (before != Age_Adult)
				CreateTimer(0.1, Timer_Restore, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
		}
		else
			MC_PrintToChat(client, "{gold}[RedeEternalBR]{default} Sprays e placas com imagem de jogador ficam escondidos para você. Para mudar, digite {gold}!idade{default}.");
	}
	return 0;
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (StrEqual(classname, "tf_wearable") || StrContains(classname, "tf_weapon_") == 0)
		SDKHook(entity, SDKHook_SpawnPost, Hook_ItemSpawn);
}

public void Hook_ItemSpawn(int entity)
{
	RequestFrame(Frame_Item, EntIndexToEntRef(entity));
}

void Frame_Item(int ref)
{
	int entity = EntRefToEntIndex(ref);
	if (entity != INVALID_ENT_REFERENCE)
		WatchItem(entity);
}

void WatchItem(int entity)
{
	if (!HasEntProp(entity, Prop_Send, "m_iItemDefinitionIndex"))
		return;
	int def = GetEntProp(entity, Prop_Send, "m_iItemDefinitionIndex");
	for (int i = 0; i < sizeof(g_PictureItems); i++)
		if (def == g_PictureItems[i])
		{
			SDKHook(entity, SDKHook_SetTransmit, Hook_PictureTransmit);
			return;
		}
}

public Action Hook_PictureTransmit(int entity, int client)
{
	if (client < 1 || client > MaxClients || IsFakeClient(client) || SeesAdult(client))
		return Plugin_Continue;
	if (GetEntPropEnt(entity, Prop_Send, "m_hOwnerEntity") == client)
		return Plugin_Continue;
	return Plugin_Handled;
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
	g_Age[client] = Age_Unknown;
	g_Asked[client] = false;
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

	// only the people who said they are 18+ get it (and whoever sprayed it)
	int[] allowed = new int[count];
	int n = 0;
	for (int i = 0; i < count; i++)
	{
		int c = clients[i];
		if (c == client || IsFakeClient(c) || SeesAdult(c))
			allowed[n++] = c;
	}
	if (n == count)
		return Plugin_Continue;
	if (n > 0)
	{
		g_Resending = true;
		TE_Start("Player Decal");
		TE_WriteVector("m_vecOrigin", g_SprayPos[client]);
		TE_WriteNum("m_nEntity", g_SprayEntity[client]);
		TE_WriteNum("m_nPlayer", client);
		TE_Send(allowed, n, delay);
		g_Resending = false;
	}
	return Plugin_Stop;
}

void SendSpray(int owner, int target)
{
	g_Resending = true;
	TE_Start("Player Decal");
	TE_WriteVector("m_vecOrigin", g_SprayPos[owner]);
	TE_WriteNum("m_nEntity", g_SprayEntity[owner]);
	TE_WriteNum("m_nPlayer", owner);
	int[] to = new int[MaxClients];
	int n = 0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || IsFakeClient(c) || (target != 0 && c != target))
			continue;
		if (c == owner || SeesAdult(c))
			to[n++] = c;
	}
	if (n > 0)
		TE_Send(to, n);
	g_Resending = false;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	CreateTimer(1.0, Timer_Restore, 0, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client != 0 && !IsFakeClient(client) && !g_Asked[client] && g_Age[client] == Age_Unknown && AreClientCookiesCached(client))
	{
		g_Asked[client] = true;
		CreateTimer(1.5, Timer_Ask, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
	if (client != 0 && !IsFakeClient(client) && !g_Shown[client])
	{
		g_Shown[client] = true;
		CreateTimer(2.0, Timer_Restore, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
}

public Action Timer_Ask(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client != 0 && IsClientInGame(client) && g_Age[client] == Age_Unknown)
		AskAge(client);
	return Plugin_Stop;
}

// userid 0 replays for everyone (after round restart), otherwise just that player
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
		if (!IsClientInGame(client) || IsFakeClient(client) || !SeesAdult(client))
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

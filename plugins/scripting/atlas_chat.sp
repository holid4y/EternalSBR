#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
#include <SteamWorks>

public Plugin myinfo = {
	name = "Atlas Chat",
	author = "RedeEternalBR",
	description = "Bots answer chat like players, through a chat service running on the same machine (port 8091)",
	version = "1.0"
};

#define BRAIN "http://127.0.0.1:8091"

static const char g_ClassNames[][] = {"unknown", "scout", "sniper", "soldier", "demoman", "medic", "heavy", "pyro", "spy", "engineer"};
int g_Serial;

public void OnPluginStart()
{
	HookEvent("player_death", Event_Death);
}

public void OnMapStart()
{
	g_Serial++;
	char map[64], body[96];
	GetCurrentMap(map, sizeof(map));
	FormatEx(body, sizeof(body), "MAP %s chat\n", map);
	Post("/map", body);
}

bool IsBot(int c)
{
	return c > 0 && c <= MaxClients && IsClientInGame(c) && IsFakeClient(c) && !IsClientSourceTV(c) && !IsClientReplay(c);
}

void TeamName(int team, char[] out, int len)
{
	strcopy(out, len, team == 2 ? "red" : (team == 3 ? "blu" : "none"));
}

void Post(const char[] path, const char[] body)
{
	char url[96];
	FormatEx(url, sizeof(url), "%s%s", BRAIN, path);
	Handle r = SteamWorks_CreateHTTPRequest(k_EHTTPMethodPOST, url);
	if (r == null) return;
	SteamWorks_SetHTTPRequestRawPostBody(r, "text/plain", body, strlen(body));
	SteamWorks_SetHTTPRequestNetworkActivityTimeout(r, 30);
	SteamWorks_SetHTTPRequestContextValue(r, g_Serial);
	SteamWorks_SetHTTPCallbacks(r, OnDone);
	if (!SteamWorks_SendHTTPRequest(r)) delete r;
}

public void OnDone(Handle r, bool failure, bool ok, EHTTPStatusCode code, any serial)
{
	if (!failure && ok && code == k_EHTTPStatusCode200OK && serial == g_Serial)
	{
		int size;
		SteamWorks_GetHTTPResponseBodySize(r, size);
		if (size > 0 && size < 4096)
		{
			char buf[4096];
			SteamWorks_GetHTTPResponseBodyData(r, buf, size);
			buf[size] = '\0';
			char lines[16][192];
			int n = ExplodeString(buf, "\n", lines, sizeof(lines), sizeof(lines[]));
			for (int i = 0; i < n; i++)
				if (StrContains(lines[i], "SAY ") == 0) Say(lines[i]);
		}
	}
	delete r;
}

void Say(const char[] line)
{
	char uid[16];
	int pos = BreakString(line[4], uid, sizeof(uid));
	if (pos == -1) return;
	int bot = GetClientOfUserId(StringToInt(uid));
	if (!IsBot(bot)) return;
	char text[128];
	strcopy(text, sizeof(text), line[4 + pos]);
	TrimString(text);
	ReplaceString(text, sizeof(text), "\"", "'");
	ReplaceString(text, sizeof(text), ";", ",");
	if (text[0]) FakeClientCommand(bot, "say \"%s\"", text);
}

void AppendBots(char[] body, int len)
{
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsBot(c)) continue;
		char name[48], tn[8];
		GetClientName(c, name, sizeof(name));
		TeamName(GetClientTeam(c), tn, sizeof(tn));
		Format(body, len, "%sBOTLIST %d %s %s %d %d %s\n", body, GetClientUserId(c),
			g_ClassNames[view_as<int>(TF2_GetPlayerClass(c))], tn, GetClientFrags(c), GetClientDeaths(c), name);
	}
}

public void OnClientSayCommand_Post(int client, const char[] command, const char[] sArgs)
{
	if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client)) return;
	if (!sArgs[0] || sArgs[0] == '!' || sArgs[0] == '/') return;
	char body[4096], name[48], text[192], tn[8];
	strcopy(text, sizeof(text), sArgs);
	ReplaceString(text, sizeof(text), "\n", " ");
	GetClientName(client, name, sizeof(name));
	AppendBots(body, sizeof(body));
	TeamName(GetClientTeam(client), tn, sizeof(tn));
	int humans = 0;
	for (int c = 1; c <= MaxClients; c++)
		if (IsClientInGame(c) && !IsFakeClient(c) && !IsClientSourceTV(c)) humans++;
	Format(body, sizeof(body), "%sHUMANS %d\n", body, humans);
	Format(body, sizeof(body), "%sCHAT %d %s %s|%s\n", body, GetClientUserId(client), tn, name, text);
	Post("/event", body);
}

public void Event_Death(Event event, const char[] name, bool dontBroadcast)
{
	if (event.GetInt("death_flags") & 32) return;   // dead ringer
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int killer = GetClientOfUserId(event.GetInt("attacker"));
	if (victim <= 0 || !IsClientInGame(victim) || killer <= 0 || killer == victim || !IsClientInGame(killer)) return;
	if (IsFakeClient(victim) == IsFakeClient(killer)) return;   // only bot vs human matters for chat memory
	char body[4096], vn[48], kn[48], weapon[40];
	GetClientName(victim, vn, sizeof(vn));
	GetClientName(killer, kn, sizeof(kn));
	event.GetString("weapon", weapon, sizeof(weapon));
	AppendBots(body, sizeof(body));
	Format(body, sizeof(body), "%sKILL %d %d %s %d %d %s %s %d|%s|%s\n", body,
		GetClientUserId(victim), IsFakeClient(victim) ? 1 : 0, g_ClassNames[view_as<int>(TF2_GetPlayerClass(victim))],
		GetClientUserId(killer), IsFakeClient(killer) ? 1 : 0, g_ClassNames[view_as<int>(TF2_GetPlayerClass(killer))],
		weapon[0] ? weapon : "none", event.GetInt("customkill"), vn, kn);
	Post("/event", body);
}

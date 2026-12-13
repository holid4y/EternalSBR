// Known cheaters on RedeEternalBR.
//
// A known cheater is someone on the TF2 Sentinel list with high confidence, or someone this
// server already caught (a StAC ban, an admin ban for cheating or sm_cheater). They aren't
// banned: they join frozen, can't hurt anyone, and the other players vote to kick them or
// turn them into a frog (BeFrog). A frog has no weapons and keeps hopping around until it
// leaves. Medium confidence entries only get a note in chat.
//
// Lists, in addons/sourcemod/data/eternal/ (server only, not in git):
//   sentinel.txt   "<steamid64> H|M" per line, made by tools/sentinel-export.py
//   cheaters.txt   "<id> <reason>" per line, written by this plugin when it catches someone

#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <tf2>
#include <tf2_stocks>
#undef REQUIRE_PLUGIN
#include <nativevotes>

#pragma newdecls required

#define PLUGIN_VERSION "1.0.0"

enum Status
{
    Status_None = 0,
    Status_Pending,   // frozen, waiting for the vote
    Status_Frog
}

ConVar g_cvVoteTime;
ConVar g_cvNoticeMedium;

StringMap g_Sentinel;     // id -> 'H' or 'M'
StringMap g_Caught;       // id -> reason
char g_sSentinelPath[PLATFORM_MAX_PATH];
char g_sCaughtPath[PLATFORM_MAX_PATH];

Status g_Status[MAXPLAYERS + 1];
int g_VoteTarget = 0;     // userid of the player being voted on
bool g_bNativeVotes = false;

public Plugin myinfo =
{
    name        = "RedeEternalBR known cheaters",
    author      = "holid4y",
    description = "Known cheaters join frozen and the players vote to kick them or turn them into frogs",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/holid4y/EternalSBR"
};

// StAC bans through SourceBans++ when that native exists. Providing it here means a detection
// lands in the vote instead of a ban: BanClient would kick them no matter what OnBanClient says.
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    CreateNative("SBPP_BanPlayer", Native_BanPlayer);
    return APLRes_Success;
}

public any Native_BanPlayer(Handle plugin, int numParams)
{
    int client = GetNativeCell(2);
    char reason[256];
    GetNativeString(4, reason, sizeof(reason));
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
    {
        return 0;
    }

    char id[64];
    if (GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)))
    {
        RememberCheater(id, reason);
    }
    if (g_Status[client] == Status_None)
    {
        StartPunishment(client, "caught by the anti-cheat");
    }
    return 0;
}

public void OnPluginStart()
{
    g_cvVoteTime     = CreateConVar("eternal_cheater_vote_time", "25", "How long the kick/frog vote stays open, in seconds.", _, true, 10.0, true, 60.0);
    g_cvNoticeMedium = CreateConVar("eternal_cheater_notice_medium", "1", "Tell the server when someone with medium confidence on TF2 Sentinel joins.", _, true, 0.0, true, 1.0);
    AutoExecConfig(true, "eternal_sentinel");

    RegAdminCmd("sm_cheater", Cmd_Cheater, ADMFLAG_BAN, "sm_cheater <target>: marks someone as a known cheater and starts the vote.");
    RegAdminCmd("sm_uncheater", Cmd_Uncheater, ADMFLAG_BAN, "sm_uncheater <steamid64>: takes someone off this server's cheater list.");
    RegAdminCmd("sm_cheaters_reload", Cmd_Reload, ADMFLAG_BAN, "Reloads both cheater lists.");

    HookEvent("player_spawn", Event_PlayerSpawn);

    g_Sentinel = new StringMap();
    g_Caught = new StringMap();
    BuildPath(Path_SM, g_sSentinelPath, sizeof(g_sSentinelPath), "data/eternal/sentinel.txt");
    BuildPath(Path_SM, g_sCaughtPath, sizeof(g_sCaughtPath), "data/eternal/cheaters.txt");
    LoadLists();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
        }
    }
}

public void OnAllPluginsLoaded()
{
    g_bNativeVotes = LibraryExists("nativevotes");
}

public void OnLibraryAdded(const char[] name)
{
    if (StrEqual(name, "nativevotes"))
    {
        g_bNativeVotes = true;
    }
}

public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name, "nativevotes"))
    {
        g_bNativeVotes = false;
    }
}

// Lists

void LoadLists()
{
    g_Sentinel.Clear();
    g_Caught.Clear();

    char line[256], id[64], rest[192];
    File file = OpenFile(g_sSentinelPath, "r");
    if (file != null)
    {
        while (file.ReadLine(line, sizeof(line)))
        {
            TrimString(line);
            int pos = BreakString(line, id, sizeof(id));
            if (id[0] == '\0' || pos == -1)
            {
                continue;
            }
            g_Sentinel.SetValue(id, line[pos] == 'H' ? 'H' : 'M');
        }
        delete file;
    }

    file = OpenFile(g_sCaughtPath, "r");
    if (file != null)
    {
        while (file.ReadLine(line, sizeof(line)))
        {
            TrimString(line);
            int pos = BreakString(line, id, sizeof(id));
            if (id[0] == '\0' || id[0] == '/')
            {
                continue;
            }
            NormalizeId(id);
            rest[0] = '\0';
            if (pos != -1)
            {
                strcopy(rest, sizeof(rest), line[pos]);
            }
            g_Caught.SetString(id, rest);
        }
        delete file;
    }

    LogMessage("Loaded %d TF2 Sentinel entries and %d caught here", g_Sentinel.Size, g_Caught.Size);
}

// STEAM_0:x:y and STEAM_1:x:y are the same account.
void NormalizeId(char[] id)
{
    if (StrContains(id, "STEAM_") == 0 && id[6] != '\0')
    {
        id[6] = '0';
    }
}

void RememberCheater(const char[] rawId, const char[] reason)
{
    char id[64];
    strcopy(id, sizeof(id), rawId);
    NormalizeId(id);
    if (g_Caught.ContainsKey(id))
    {
        return;
    }
    g_Caught.SetString(id, reason);

    char dir[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, dir, sizeof(dir), "data/eternal");
    if (!DirExists(dir))
    {
        CreateDirectory(dir, 511);
    }

    File file = OpenFile(g_sCaughtPath, "a");
    if (file == null)
    {
        LogError("Could not write %s", g_sCaughtPath);
        return;
    }
    char date[32];
    FormatTime(date, sizeof(date), "%Y-%m-%d");
    file.WriteLine("%s %s %s", id, date, reason);
    delete file;
}

// Each list may hold any of the three ID formats (bans by SteamID come as STEAM_x:y:z).
bool FindIn(int client, StringMap map, char[] reason, int maxlen, int &tier)
{
    static const AuthIdType kinds[] = { AuthId_SteamID64, AuthId_Steam2, AuthId_Steam3 };
    char id[64];
    for (int i = 0; i < sizeof(kinds); i++)
    {
        if (!GetClientAuthId(client, kinds[i], id, sizeof(id)))
        {
            continue;
        }
        NormalizeId(id);
        if (map == g_Sentinel && g_Sentinel.GetValue(id, tier))
        {
            return true;
        }
        if (map == g_Caught && g_Caught.GetString(id, reason, maxlen))
        {
            return true;
        }
    }
    return false;
}

// Joining

public void OnClientPutInServer(int client)
{
    g_Status[client] = Status_None;
    SDKHook(client, SDKHook_OnTakeDamage, OnTakeDamage);
}

public void OnClientDisconnect(int client)
{
    g_Status[client] = Status_None;
}

public void OnClientPostAdminCheck(int client)
{
    if (IsFakeClient(client))
    {
        return;
    }

    char reason[192];
    int tier = 0;
    if (FindIn(client, g_Caught, reason, sizeof(reason), tier))
    {
        StartPunishment(client, "caught on this server");
        return;
    }

    if (FindIn(client, g_Sentinel, reason, sizeof(reason), tier))
    {
        if (tier == 'H')
        {
            StartPunishment(client, "on the TF2 Sentinel list");
        }
        else if (g_cvNoticeMedium.BoolValue)
        {
            PrintToChatAll("[RedeEternalBR] Heads up: %N is on the TF2 Sentinel list with medium confidence.", client);
        }
    }
}

void StartPunishment(int client, const char[] why)
{
    g_Status[client] = Status_Pending;
    Freeze(client, true);
    PrintToChatAll("[RedeEternalBR] %N is a known cheater (%s). They stay frozen until you vote.", client, why);
    LogAction(-1, client, "\"%L\" is a known cheater (%s)", client, why);
    CreateTimer(3.0, Timer_TryVote, GetClientUserId(client), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

void Freeze(int client, bool freeze)
{
    if (IsClientInGame(client) && IsPlayerAlive(client))
    {
        SetEntityMoveType(client, freeze ? MOVETYPE_NONE : MOVETYPE_WALK);
    }
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0 && g_Status[client] == Status_Pending)
    {
        Freeze(client, true);
    }
}

// Pending cheaters can't move or shoot; frogs have no weapons, but nothing they own
// (an old sentry, a fire still burning) gets to hurt anyone either.
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
    if (g_Status[client] != Status_Pending)
    {
        return Plugin_Continue;
    }
    buttons &= ~(IN_ATTACK | IN_ATTACK2 | IN_ATTACK3 | IN_JUMP | IN_DUCK);
    vel[0] = 0.0;
    vel[1] = 0.0;
    vel[2] = 0.0;
    return Plugin_Changed;
}

public Action OnTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
    if (attacker >= 1 && attacker <= MaxClients && attacker != victim && g_Status[attacker] != Status_None)
    {
        damage = 0.0;
        return Plugin_Changed;
    }
    return Plugin_Continue;
}

// The vote

public Action Timer_TryVote(Handle timer, int userid)
{
    int target = GetClientOfUserId(userid);
    if (target == 0 || g_Status[target] != Status_Pending)
    {
        return Plugin_Stop;
    }

    // Wait for any other vote to finish; the cheater stays frozen meanwhile.
    if (g_VoteTarget != 0 || (g_bNativeVotes && (NativeVotes_IsVoteInProgress() || NativeVotes_CheckVoteDelay() > 0)))
    {
        return Plugin_Continue;
    }

    int[] voters = new int[MaxClients];
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != target && IsClientInGame(i) && !IsFakeClient(i))
        {
            voters[count++] = i;
        }
    }

    // Nobody to ask: a frog it is.
    if (count == 0 || !g_bNativeVotes)
    {
        MakeFrog(target);
        return Plugin_Stop;
    }

    NativeVote vote = new NativeVote(Handler_Vote, NativeVotesType_Custom_Mult);
    vote.SetDetails("Known cheater %N: kick or frog?", target);
    vote.AddItem("kick", "Kick them");
    vote.AddItem("frog", "Turn them into a frog");
    g_VoteTarget = userid;

    if (!vote.DisplayVote(voters, count, g_cvVoteTime.IntValue))
    {
        g_VoteTarget = 0;
        return Plugin_Continue;
    }
    return Plugin_Stop;
}

public int Handler_Vote(NativeVote vote, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            vote.Close();
        }
        case MenuAction_VoteCancel:
        {
            // No votes: frog by default.
            int target = GetClientOfUserId(g_VoteTarget);
            g_VoteTarget = 0;
            vote.DisplayFail(NativeVotesFail_NotEnoughVotes);
            if (target != 0)
            {
                MakeFrog(target);
            }
        }
        case MenuAction_VoteEnd:
        {
            int target = GetClientOfUserId(g_VoteTarget);
            g_VoteTarget = 0;
            if (target == 0)
            {
                vote.DisplayFail(NativeVotesFail_Generic);
                return 0;
            }

            char choice[16];
            vote.GetItem(param1, choice, sizeof(choice));
            if (StrEqual(choice, "kick"))
            {
                vote.DisplayPass("Kicking %N", target);
                LogAction(-1, target, "\"%L\" was voted out as a known cheater", target);
                KickClient(target, "Known cheater. The players of RedeEternalBR voted you out");
            }
            else
            {
                vote.DisplayPass("%N is a frog now", target);
                MakeFrog(target);
            }
        }
    }
    return 0;
}

void MakeFrog(int client)
{
    g_Status[client] = Status_Frog;
    Freeze(client, false);
    LogAction(-1, client, "\"%L\" was turned into a frog", client);

    if (CommandExists("sm_befrog"))
    {
        ServerCommand("sm_befrog #%d 1", GetClientUserId(client));
    }
    else if (IsPlayerAlive(client))
    {
        TF2_RemoveAllWeapons(client);
    }
    PrintToChatAll("[RedeEternalBR] %N is a frog now. Ribbit.", client);
}

// Bans for cheating don't happen here: the player is kicked, remembered, and goes
// through the vote every time they come back.

bool IsCheatBan(const char[] reason, const char[] command)
{
    static const char words[][] = { "stac", "lilac", "cheat", "aimbot", "hack", "triggerbot", "spinbot" };
    if (StrEqual(command, "stac", false))
    {
        return true;
    }
    for (int i = 0; i < sizeof(words); i++)
    {
        if (StrContains(reason, words[i], false) != -1)
        {
            return true;
        }
    }
    return false;
}

public Action OnBanClient(int client, int time, int flags, const char[] reason, const char[] kick_message, const char[] command, any source)
{
    if (!IsCheatBan(reason, command))
    {
        return Plugin_Continue;
    }

    char id[64];
    if (GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)))
    {
        RememberCheater(id, reason);
    }
    LogAction(-1, client, "Ban of \"%L\" turned into a known-cheater entry (%s)", client, reason);
    return Plugin_Handled;   // no ban; SourceMod still kicks them
}

public Action OnBanIdentity(const char[] identity, int time, int flags, const char[] reason, const char[] command, any source)
{
    if (!IsCheatBan(reason, command))
    {
        return Plugin_Continue;
    }
    if (!(flags & BANFLAG_IP))
    {
        RememberCheater(identity, reason);
    }
    LogMessage("Ban of %s turned into a known-cheater entry (%s)", identity, reason);
    return Plugin_Handled;
}

// Admin commands

public Action Cmd_Cheater(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "Usage: sm_cheater <target>");
        return Plugin_Handled;
    }
    char arg[64];
    GetCmdArg(1, arg, sizeof(arg));
    int target = FindTarget(client, arg, true, false);
    if (target == -1)
    {
        return Plugin_Handled;
    }

    char id[64];
    if (GetClientAuthId(target, AuthId_SteamID64, id, sizeof(id)))
    {
        char reason[96];
        FormatEx(reason, sizeof(reason), "marked by %N", client);
        RememberCheater(id, reason);
    }
    if (g_Status[target] == Status_None)
    {
        StartPunishment(target, "marked by an admin");
    }
    return Plugin_Handled;
}

public Action Cmd_Uncheater(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "Usage: sm_uncheater <steamid64 or STEAM_0:x:y>");
        return Plugin_Handled;
    }
    // The console splits on ':', so take the whole line.
    char id[64];
    GetCmdArgString(id, sizeof(id));
    StripQuotes(id);
    TrimString(id);
    NormalizeId(id);
    if (!g_Caught.Remove(id))
    {
        ReplyToCommand(client, "%s isn't on this server's list.", id);
        return Plugin_Handled;
    }

    // Rewrite the file without that line.
    File file = OpenFile(g_sCaughtPath, "w");
    if (file != null)
    {
        StringMapSnapshot snap = g_Caught.Snapshot();
        char key[64], reason[192];
        for (int i = 0; i < snap.Length; i++)
        {
            snap.GetKey(i, key, sizeof(key));
            g_Caught.GetString(key, reason, sizeof(reason));
            file.WriteLine("%s %s", key, reason);
        }
        delete snap;
        delete file;
    }
    ReplyToCommand(client, "Removed %s. (TF2 Sentinel entries can only change in the Sentinel itself.)", id);
    return Plugin_Handled;
}

public Action Cmd_Reload(int client, int args)
{
    LoadLists();
    ReplyToCommand(client, "TF2 Sentinel: %d, caught here: %d", g_Sentinel.Size, g_Caught.Size);
    return Plugin_Handled;
}

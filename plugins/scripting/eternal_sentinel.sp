// Known cheaters on RedeEternalBR.
//
// A known cheater is someone on the TF2 Sentinel list with high confidence, or someone this
// server already caught (a StAC ban, an admin ban for cheating or sm_cheater). They aren't
// banned: they join frozen, can't hurt anyone, and the other players vote to kick them or
// turn them into a frog (BeFrog). A frog has no weapons, can't die, can't block anyone (players
// walk through it), sees itself in third person, and bots, sentries and Medics ignore it.
// Medium confidence entries only get a note in chat.
//
// Lists, in addons/sourcemod/data/eternal/ (server only, not in git):
//   sentinel.txt   "<steamid64> H|M" per line, made by tools/sentinel-export.py
//   cheaters.txt   "<id> <reason>" per line, written by this plugin when it catches someone
//   frogs.txt      "<steamid64> <until>" per line: whoever the vote turned into a frog stays one
//                  until then (eternal_frog_hold), without a new vote, even across maps
//
// When that time runs out with the frog still in the game, it goes back to spawn and stays
// there, frozen, until it leaves. Coming back opens the kick/frog vote again.

#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <tf2>
#include <tf2_stocks>
#undef REQUIRE_PLUGIN
#include <nativevotes>
#define REQUIRE_PLUGIN
#include <morecolors>
#include <dhooks>

#pragma newdecls required

#define PLUGIN_VERSION "1.2.0"
#define TAG "{gold}[RedeEternalBR]{default} "
#define COLLISION_GROUP_DEBRIS_TRIGGER 2

enum Status
{
    Status_None = 0,
    Status_Pending,   // frozen, waiting for the vote
    Status_Frog,
    Status_Jailed     // frog time ran out in the game: frozen in spawn until they leave
}

ConVar g_cvVoteTime;
ConVar g_cvNoticeMedium;

StringMap g_Sentinel;     // id -> 'H' or 'M'
StringMap g_Caught;       // id -> reason
StringMap g_Frogs;        // steamid64 -> unix time the frog decision lasts until
StringMap g_Jailed;       // steamid64 of whoever is stuck in spawn; survives map changes
StringMap g_Revote;       // steamid64 of whoever left while stuck: the vote comes back on return
char g_sFrogsPath[PLATFORM_MAX_PATH];
ConVar g_cvFrogHold;
char g_sSentinelPath[PLATFORM_MAX_PATH];
char g_sCaughtPath[PLATFORM_MAX_PATH];

Status g_Status[MAXPLAYERS + 1];
bool g_bBefrogOnSpawn[MAXPLAYERS + 1];
bool g_bHeld[MAXPLAYERS + 1];   // frog by a vote, with a clock (eternal_frog_hold)
int g_VoteTarget = 0;     // userid of the player being voted on
bool g_bNativeVotes = false;
Handle g_hHud = null;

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
    CreateNative("Eternal_IsPunished", Native_IsPunished);
    RegPluginLibrary("eternal_sentinel");
    return APLRes_Success;
}

// Frogs and frozen cheaters: other plugins leave them out of votes, counts and loadouts.
public any Native_IsPunished(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    return client >= 1 && client <= MaxClients && g_Status[client] != Status_None;
}

// No votes, map changes or items for them. Plain chat still works.
static const char g_sBlocked[][] = {
    "sm_start", "sm_iniciar", "sm_scramble", "sm_embaralhar", "sm_misturar", "sm_comecar", "sm_mudarmapa", "sm_trocarmapa", "sm_indicar", "sm_nomear", "sm_equipamento", "sm_equipados", "sm_modelo", "sm_mode", "sm_modo", "sm_rtv", "sm_nominate", "callvote",
    "sm_items", "sm_itens", "sm_loadout", "sm_mm", "sm_votemap", "sm_votekick", "sm_voteban"
};

public Action Listener_Blocked(int client, const char[] command, int argc)
{
    if (client >= 1 && client <= MaxClients && g_Status[client] != Status_None)
    {
        MC_PrintToChat(client, TAG ... "Sapos e cheaters não podem usar isso.");
        return Plugin_Stop;
    }
    return Plugin_Continue;
}

public Action OnClientSayCommand(int client, const char[] command, const char[] text)
{
    if (client < 1 || client > MaxClients || g_Status[client] == Status_None)
    {
        return Plugin_Continue;
    }
    // !rtv and friends also answer to the bare word.
    if (text[0] == '!' || text[0] == '/' || StrEqual(text, "rtv", false) || StrEqual(text, "rockthevote", false) || StrEqual(text, "nominate", false))
    {
        MC_PrintToChat(client, TAG ... "Sapos e cheaters não podem usar comandos.");
        return Plugin_Stop;
    }
    return Plugin_Continue;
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
        StartPunishment(client, true);
    }
    return 0;
}

public void OnPluginStart()
{
    g_cvVoteTime     = CreateConVar("eternal_cheater_vote_time", "25", "Quanto tempo a votação kick/sapo fica aberta, em segundos.", _, true, 10.0, true, 60.0);
    g_cvNoticeMedium = CreateConVar("eternal_cheater_notice_medium", "1", "Avisar quando entrar alguém com confiança média no TF2 Sentinel.", _, true, 0.0, true, 1.0);
    g_cvFrogHold     = CreateConVar("eternal_frog_hold", "43200", "Por quantos segundos a decisão de virar sapo vale, mesmo trocando de mapa ou reconectando (0 = só até sair).", _, true, 0.0);
    AutoExecConfig(true, "eternal_sentinel");

    RegAdminCmd("sm_cheater", Cmd_Cheater, ADMFLAG_BAN, "sm_cheater <alvo>: marca alguém como cheater conhecido e abre a votação.");
    RegAdminCmd("sm_xiter", Cmd_Cheater, ADMFLAG_BAN, "sm_xiter <alvo>: marca alguém como cheater conhecido e abre a votação.");
    RegAdminCmd("sm_uncheater", Cmd_Uncheater, ADMFLAG_BAN, "sm_uncheater <steamid64 ou STEAM_0:x:y>: tira alguém da lista de cheaters do servidor.");
    RegAdminCmd("sm_desxiter", Cmd_Uncheater, ADMFLAG_BAN, "sm_desxiter <steamid64 ou STEAM_0:x:y>: tira alguém da lista de cheaters do servidor.");
    RegAdminCmd("sm_cheaters_reload", Cmd_Reload, ADMFLAG_BAN, "Recarrega as duas listas de cheaters.");

    g_hHud = CreateHudSynchronizer();
    for (int i = 0; i < sizeof(g_sBlocked); i++)
    {
        AddCommandListener(Listener_Blocked, g_sBlocked[i]);
    }
    HookMedigun();

    HookEvent("player_spawn", Event_PlayerSpawn);
    // Only a real disconnect: map changes also run OnClientDisconnect.
    HookEvent("player_disconnect", Event_PlayerDisconnect);
    CreateTimer(15.0, Timer_FrogClock, _, TIMER_REPEAT);

    g_Sentinel = new StringMap();
    g_Caught = new StringMap();
    g_Frogs = new StringMap();
    g_Jailed = new StringMap();
    g_Revote = new StringMap();
    BuildPath(Path_SM, g_sFrogsPath, sizeof(g_sFrogsPath), "data/eternal/frogs.txt");
    LoadFrogs();
    BuildPath(Path_SM, g_sSentinelPath, sizeof(g_sSentinelPath), "data/eternal/sentinel.txt");
    BuildPath(Path_SM, g_sCaughtPath, sizeof(g_sCaughtPath), "data/eternal/cheaters.txt");
    LoadLists();

    // Reloaded mid-game: whoever is on a list goes straight back to being a frog, no new vote.
    char reason[192];
    int tier;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
            if (!IsFakeClient(i) && IsClientAuthorized(i)
                && (FrogHoldLeft(i) > 0 || FindIn(i, g_Caught, reason, sizeof(reason), tier) || (FindIn(i, g_Sentinel, reason, sizeof(reason), tier) && tier == 'H')))
            {
                g_Status[i] = Status_Frog;
                FrogBody(i, true);
            }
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
    g_bBefrogOnSpawn[client] = false;
    g_bHeld[client] = false;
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

    char id[32];
    bool hasId = GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id));
    int dummy;

    // Stuck in spawn and the map changed: still stuck.
    if (hasId && g_Jailed.GetValue(id, dummy))
    {
        Jail(client, false);
        return;
    }

    // Left while stuck: the players decide again, even if no list knows them.
    if (hasId && g_Revote.GetValue(id, dummy))
    {
        g_Revote.Remove(id);
        StartPunishment(client, true);
        return;
    }

    // Already voted into a frog recently: straight back to being one.
    int left = FrogHoldLeft(client);
    if (left > 0)
    {
        MakeFrog(client, false);
        g_bHeld[client] = true;
        MC_PrintToChatAll(TAG ... "{lightgreen}%N{default} voltou e continua {limegreen}sapo{default} (decisão da votação, mais {gold}%dh%02d{default}).", client, left / 3600, (left / 60) % 60);
        return;
    }

    char reason[192];
    int tier = 0;
    if (FindIn(client, g_Caught, reason, sizeof(reason), tier))
    {
        StartPunishment(client, true);
        return;
    }

    if (FindIn(client, g_Sentinel, reason, sizeof(reason), tier))
    {
        if (tier == 'H')
        {
            StartPunishment(client, false);
        }
        else if (g_cvNoticeMedium.BoolValue)
        {
            MC_PrintToChatAll(TAG ... "{orange}Atenção:{default} {lightgreen}%N{default} está na lista do TF2 Sentinel com confiança média.", client);
        }
    }
}

// detected: caught cheating locally (StAC, admin, or prior match), otherwise listed on TF2 Sentinel.
void StartPunishment(int client, bool detected)
{
    g_Status[client] = Status_Pending;
    Freeze(client, true);
    if (detected)
    {
        MC_PrintToChatAll(TAG ... "{crimson}%N{default} foi pego pelo anticheat e está congelado. Votem: {orange}kick{default} ou {limegreen}sapo{default}.", client);
        Announce(255, 64, 64, "%N FOI PEGO XITANDO!\nVotação: kick ou sapo", client);
    }
    else
    {
        MC_PrintToChatAll(TAG ... "{crimson}%N{default} está na lista de cheaters do TF2 Sentinel e está congelado. Votem: {orange}kick{default} ou {limegreen}sapo{default}.", client);
        Announce(255, 64, 64, "%N É CHEATER CONHECIDO!\nVotação: kick ou sapo", client);
    }
    LogAction(-1, client, "\"%L\" is a known cheater (%s)", client, detected ? "caught" : "TF2 Sentinel");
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
    else if (client > 0 && g_Status[client] == Status_Jailed)
    {
        Freeze(client, true);
        CreateTimer(0.2, Timer_Refrog, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
    else if (client > 0 && g_Status[client] == Status_Frog)
    {
        CreateTimer(0.2, Timer_Refrog, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
}

public Action Timer_Refrog(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client != 0 && (g_Status[client] == Status_Frog || g_Status[client] == Status_Jailed) && IsPlayerAlive(client))
    {
        FrogBody(client, true);
        if (g_bBefrogOnSpawn[client])
        {
            g_bBefrogOnSpawn[client] = false;
            Befrog(client);
        }
    }
    return Plugin_Stop;
}

// Third person, can't die, players walk through it, and bots/sentries don't look at it
// (FL_NOTARGET, and atlas_perception also ignores it for TFBots).
void FrogBody(int client, bool on)
{
    if (!IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return;
    }
    SetVariantInt(on ? 1 : 0);
    AcceptEntityInput(client, "SetForcedTauntCam");
    SetEntProp(client, Prop_Data, "m_takedamage", on ? 0 : 2);
    SetEntProp(client, Prop_Send, "m_CollisionGroup", on ? COLLISION_GROUP_DEBRIS_TRIGGER : 5);
    int flags = GetEntityFlags(client);
    SetEntityFlags(client, on ? (flags | FL_NOTARGET) : (flags & ~FL_NOTARGET));
}

// Medics (people and bots) can't heal a frog.
void HookMedigun()
{
    GameData conf = new GameData("eternal_sentinel.games");
    if (conf == null)
    {
        LogError("Missing gamedata eternal_sentinel.games.txt: Medics will still heal frogs");
        return;
    }
    DynamicDetour detour = DynamicDetour.FromConf(conf, "CWeaponMedigun::AllowedToHealTarget");
    if (detour == null || !detour.Enable(Hook_Post, Detour_AllowedToHeal))
    {
        LogError("Could not hook CWeaponMedigun::AllowedToHealTarget: Medics will still heal frogs");
    }
    // TFBots (MvM robots included) don't care about FL_NOTARGET: tell their eyes to skip frogs.
    detour = DynamicDetour.FromConf(conf, "CTFBotVision::IsIgnored");
    if (detour == null || !detour.Enable(Hook_Post, Detour_IsIgnored))
    {
        LogError("Could not hook CTFBotVision::IsIgnored: bots will still attack frogs");
    }
    delete conf;
}

public MRESReturn Detour_IsIgnored(Address vision, DHookReturn ret, DHookParam params)
{
    if (ret.Value || params.IsNull(1))
    {
        return MRES_Ignored;
    }
    int subject = params.Get(1);
    if (subject >= 1 && subject <= MaxClients && g_Status[subject] == Status_Frog)
    {
        ret.Value = true;
        return MRES_Override;
    }
    return MRES_Ignored;
}

public MRESReturn Detour_AllowedToHeal(int medigun, DHookReturn ret, DHookParam params)
{
    if (!ret.Value || params.IsNull(1))
    {
        return MRES_Ignored;
    }
    int target = params.Get(1);
    if (target >= 1 && target <= MaxClients && g_Status[target] == Status_Frog)
    {
        ret.Value = false;
        return MRES_Override;
    }
    return MRES_Ignored;
}

// Big text in the middle of everyone's screen.
void Announce(int r, int g, int b, const char[] fmt, any ...)
{
    char text[192];
    VFormat(text, sizeof(text), fmt, 5);
    SetHudTextParams(-1.0, 0.38, 7.0, r, g, b, 255, 1, 0.5, 0.15, 0.6);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            ShowSyncHudText(i, g_hHud, "%s", text);
        }
    }
}

// Pending cheaters cannot move or shoot, and frogs have no weapons, though nothing they own
// (an old sentry, a fire still burning) gets to hurt anyone either.
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
    if (g_Status[client] != Status_Pending && g_Status[client] != Status_Jailed)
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
    if (g_Status[victim] == Status_Frog || g_Status[victim] == Status_Jailed)
    {
        damage = 0.0;
        return Plugin_Handled;
    }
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

    // Wait for any active vote to finish while keeping the cheater frozen.
    if (g_VoteTarget != 0 || (g_bNativeVotes && (NativeVotes_IsVoteInProgress() || NativeVotes_CheckVoteDelay() > 0)))
    {
        return Plugin_Continue;
    }

    int[] voters = new int[MaxClients];
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != target && IsClientInGame(i) && !IsFakeClient(i) && g_Status[i] == Status_None)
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
    vote.SetDetails("Cheater %N: kickar ou virar sapo?", target);
    vote.AddItem("kick", "Kickar");
    vote.AddItem("frog", "Virar sapo");
    g_VoteTarget = userid;

    if (!vote.DisplayVote(voters, count, g_cvVoteTime.IntValue))
    {
        vote.Close();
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
                MakeFrog(target, true, true);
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
                vote.DisplayPass("Kickando %N", target);
                LogAction(-1, target, "\"%L\" was voted out as a known cheater", target);
                MC_PrintToChatAll(TAG ... "{crimson}%N{default} foi {orange}kickado{default} pelos jogadores.", target);
                Announce(255, 165, 0, "%N foi kickado!", target);
                KickClient(target, "Cheater. Os jogadores da RedeEternalBR votaram para te tirar");
            }
            else
            {
                vote.DisplayPass("%N virou sapo", target);
                MakeFrog(target, true, true);
            }
        }
    }
    return 0;
}

// hold: decided by a vote, so it sticks for eternal_frog_hold. announce: false when someone
// comes back while still held (they aren't in the game yet: BeFrog waits for the spawn).
void MakeFrog(int client, bool announce = true, bool hold = false)
{
    g_Status[client] = Status_Frog;
    if (hold)
    {
        HoldFrog(client);
        g_bHeld[client] = g_cvFrogHold.IntValue > 0;
    }
    if (!announce)
    {
        g_bBefrogOnSpawn[client] = true;
        return;
    }
    Freeze(client, false);
    FrogBody(client, true);
    LogAction(-1, client, "\"%L\" was turned into a frog", client);

    Befrog(client);
    if (announce)
    {
        MC_PrintToChatAll(TAG ... "{lightgreen}%N{default} virou sapo: não morre e não causa dano.", client);
        Announce(50, 205, 50, "%N virou sapo", client);
    }
}

void Befrog(int client)
{
    if (CommandExists("sm_befrog"))
    {
        // BeFrog broadcasts in English, so also print our Portuguese message.
        int activity = FindConVar("sm_show_activity").IntValue;
        ServerCommand("sm_show_activity 0; sm_befrog #%d 1; sm_show_activity %d", GetClientUserId(client), activity);
    }
    else if (IsPlayerAlive(client))
    {
        TF2_RemoveAllWeapons(client);
    }
}

// Frog time over while still in the game: back to spawn, frozen, until they leave.

public Action Timer_FrogClock(Handle timer)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && g_Status[i] == Status_Frog && g_bHeld[i] && FrogHoldLeft(i) == 0)
        {
            Jail(i, true);
        }
    }
    return Plugin_Continue;
}

// announce: false when the map changed and they are just being put back.
void Jail(int client, bool announce)
{
    char id[32];
    if (GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)))
    {
        g_Jailed.SetValue(id, 1);
    }
    g_Status[client] = Status_Jailed;
    g_bHeld[client] = false;
    if (!announce)
    {
        // Not spawned yet: the spawn hook freezes them and BeFrog comes back with them.
        g_bBefrogOnSpawn[client] = true;
        return;
    }
    LogAction(-1, client, "\"%L\" ran out of frog time and is stuck in spawn", client);
    MC_PrintToChatAll(TAG ... "Acabou o tempo de sapo de {lightgreen}%N{default}. Agora ele fica parado no spawn.", client);
    MC_PrintToChat(client, TAG ... "Seu tempo de sapo acabou. Você fica parado no spawn até sair; quando voltar, o pessoal vota de novo.");
    if (IsPlayerAlive(client))
    {
        TF2_RespawnPlayer(client);
    }
}

public void Event_PlayerDisconnect(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    char id[32];
    if (client == 0 || IsFakeClient(client) || !GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)))
    {
        return;
    }
    if (g_Jailed.Remove(id))
    {
        g_Revote.SetValue(id, 1);
    }
}

// Frog hold: the vote's decision sticks for eternal_frog_hold seconds.

void LoadFrogs()
{
    g_Frogs.Clear();
    File file = OpenFile(g_sFrogsPath, "r");
    if (file == null)
    {
        return;
    }
    char line[96], parts[2][32];
    int now = GetTime();
    while (file.ReadLine(line, sizeof(line)))
    {
        TrimString(line);
        if (ExplodeString(line, " ", parts, sizeof(parts), sizeof(parts[])) == 2)
        {
            int until = StringToInt(parts[1]);
            if (until > now)
            {
                g_Frogs.SetValue(parts[0], until);
            }
        }
    }
    delete file;
}

void SaveFrogs()
{
    char dir[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, dir, sizeof(dir), "data/eternal");
    if (!DirExists(dir))
    {
        CreateDirectory(dir, 511);
    }
    File file = OpenFile(g_sFrogsPath, "w");
    if (file == null)
    {
        LogError("Could not write %s", g_sFrogsPath);
        return;
    }
    StringMapSnapshot snap = g_Frogs.Snapshot();
    char id[32];
    int until, now = GetTime();
    for (int i = 0; i < snap.Length; i++)
    {
        snap.GetKey(i, id, sizeof(id));
        if (g_Frogs.GetValue(id, until) && until > now)
        {
            file.WriteLine("%s %d", id, until);
        }
    }
    delete snap;
    delete file;
}

void HoldFrog(int client)
{
    char id[32];
    if (g_cvFrogHold.IntValue <= 0 || !GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)))
    {
        return;
    }
    g_Frogs.SetValue(id, GetTime() + g_cvFrogHold.IntValue);
    SaveFrogs();
}

// Seconds left of a frog decision, 0 if none.
int FrogHoldLeft(int client)
{
    char id[32];
    int until;
    if (!GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)) || !g_Frogs.GetValue(id, until))
    {
        return 0;
    }
    int left = until - GetTime();
    if (left <= 0)
    {
        g_Frogs.Remove(id);
        SaveFrogs();
        return 0;
    }
    return left;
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
    if (BansEveryone(client, flags))
    {
        // Ban by account ID instead (SourceMod still kicks the client afterward).
        char id[64];
        if (GetClientAuthId(client, AuthId_Steam2, id, sizeof(id)))
        {
            BanIdentity(id, time, BANFLAG_AUTHID, reason, command, source);
        }
        LogAction(-1, client, "IP ban of \"%L\" turned into a SteamID ban (players share the tunnel address)", client);
        return Plugin_Handled;
    }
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
    if ((flags & BANFLAG_IP) && StrContains(identity, "127.") == 0)
    {
        LogMessage("Refused IP ban of %s: everyone who joins through the tunnel has that address", identity);
        return Plugin_Handled;
    }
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
        ReplyToCommand(client, "Uso: sm_cheater <alvo>");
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
        if (client == 0)
        {
            strcopy(reason, sizeof(reason), "marcado pelo console");
        }
        else
        {
            FormatEx(reason, sizeof(reason), "marcado por %N", client);
        }
        RememberCheater(id, reason);
    }
    if (g_Status[target] == Status_None)
    {
        StartPunishment(target, true);
    }
    return Plugin_Handled;
}

public Action Cmd_Uncheater(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "Uso: sm_uncheater <steamid64 ou STEAM_0:x:y>");
        return Plugin_Handled;
    }
    // The console splits on ':', so take the whole line.
    char id[64];
    GetCmdArgString(id, sizeof(id));
    StripQuotes(id);
    TrimString(id);
    NormalizeId(id);
    // Also lets go of a frog decision still running (that list is by steamid64).
    bool wasFrog = g_Frogs.Remove(id);
    if (wasFrog)
    {
        SaveFrogs();
    }
    bool wasJailed = g_Jailed.Remove(id);
    bool hadRevote = g_Revote.Remove(id);
    if (wasJailed || hadRevote)
    {
        wasFrog = true;
    }
    // Someone stuck in spawn right now walks again, still a frog until they leave
    // (same as any frog: this command only changes the lists).
    char other[32];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && g_Status[i] == Status_Jailed && GetClientAuthId(i, AuthId_SteamID64, other, sizeof(other)) && StrEqual(other, id))
        {
            g_Status[i] = Status_Frog;
            Freeze(i, false);
        }
    }
    if (!g_Caught.Remove(id))
    {
        ReplyToCommand(client, wasFrog ? "%s não é mais sapo da votação." : "%s não está na lista do servidor.", id);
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
    ReplyToCommand(client, "%s saiu da lista. (Entradas do TF2 Sentinel só mudam no próprio Sentinel.)", id);
    return Plugin_Handled;
}

public Action Cmd_Reload(int client, int args)
{
    LoadLists();
    ReplyToCommand(client, "TF2 Sentinel: %d, pegos aqui: %d", g_Sentinel.Size, g_Caught.Size);
    return Plugin_Handled;
}

// Everyone who joins through the playit tunnel arrives from 127.0.0.1, so an IP ban there
// would lock the whole server out.
bool BansEveryone(int client, int flags)
{
    if (!(flags & BANFLAG_IP) || (flags & BANFLAG_AUTHID))
    {
        return false;
    }
    char ip[32];
    return GetClientIP(client, ip, sizeof(ip)) && StrContains(ip, "127.") == 0;
}

// RedeEternalBR server glue.
//
// The server runs one srcds that switches between two modes:
//   vanilla  normal maps, bots fill empty slots
//   mvm      Mann vs. Machine (any map starting with mvm_)
// The mode follows the map, so it can change by map vote, by !mode or by an admin.
// Each mode has its own cfg in cfg/eternal/ that runs after server.cfg on every map.
//
// It also replaces three older plugins: !commands, the Call Vote map vote and the
// first bot on an empty server.

#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#undef REQUIRE_PLUGIN
#include <nativevotes>

#pragma newdecls required

#define PLUGIN_VERSION "1.0.0"

enum Mode
{
    Mode_Vanilla = 0,
    Mode_MvM
}

static const char g_sModeNames[][] = { "vanilla", "mvm" };
static const char g_sModeTitles[][] = { "Vanilla", "Mann vs. Machine" };

ConVar g_cvCycle[2];
ConVar g_cvVoteTime;
ConVar g_cvVoteCooldown;
ConVar g_cvBotQuota;
ConVar g_cvMvMBots;
ConVar g_cvLauncherUrl;

Mode g_CurrentMode = Mode_Vanilla;
bool g_bNativeVotes = false;
bool g_bCallVoteHooked = false;
float g_fLastModeVote = -9999.0;
char g_sPendingMap[PLATFORM_MAX_PATH];
float g_fBotsSettleUntil = 0.0;   // after a bot is added or kicked, wait before counting again
bool g_bStarting = false;          // !start is readying everyone, let those through

public Plugin myinfo =
{
    name        = "RedeEternalBR",
    author      = "holid4y",
    description = "Vanilla/MvM modes, mode vote, map vote and the !commands menu",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/holid4y/EternalSBR"
};

public void OnPluginStart()
{
    g_cvCycle[Mode_Vanilla] = CreateConVar("eternal_cycle_vanilla", "cfg/mapcycle.txt", "Map list used when switching to vanilla.");
    g_cvCycle[Mode_MvM]     = CreateConVar("eternal_cycle_mvm", "cfg/mapcycle_mvm.txt", "Map list used when switching to MvM.");
    g_cvVoteTime            = CreateConVar("eternal_mode_vote_time", "20", "How long the mode vote stays open, in seconds.", _, true, 10.0, true, 60.0);
    g_cvVoteCooldown        = CreateConVar("eternal_mode_vote_cooldown", "300", "Seconds between two mode votes.", _, true, 0.0);
    g_cvLauncherUrl         = CreateConVar("eternal_launcher_url", "https://holid4y.github.io/EternalTF2Launcher/", "Page !launcher opens.");
    g_cvMvMBots             = CreateConVar("eternal_mvm_bots", "0", "In MvM, bots join RED until the team has this many players (0 = no bots). Only while a person is on the server.", _, true, 0.0, true, 6.0);
    AutoExecConfig(true, "eternal");

    g_cvBotQuota = FindConVar("tf_bot_quota");

    RegConsoleCmd("sm_mode", Cmd_Mode, "Starts a vote to switch between vanilla and MvM.");
    RegAdminCmd("sm_setmode", Cmd_SetMode, ADMFLAG_CHANGEMAP, "sm_setmode <vanilla|mvm> [map]: switches mode right away.");
    RegConsoleCmd("sm_commands", Cmd_Commands, "Shows what players can do on the server.");
    RegConsoleCmd("sm_eternal_mode", Cmd_PrintMode, "Prints the current mode.");
    RegConsoleCmd("sm_launcher", Cmd_Launcher, "Opens the Eternal launcher page.");
    RegConsoleCmd("sm_motd", Cmd_Motd, "Shows the welcome page again.");
    RegConsoleCmd("sm_start", Cmd_Start, "MvM: starts the wave once everyone is in.");
    AddCommandListener(Listener_Ready, "tournament_player_readystate");

    // Loaded in the middle of a map: pick up the mode now.
    char map[PLATFORM_MAX_PATH];
    if (GetCurrentMap(map, sizeof(map)) > 0)
    {
        g_CurrentMode = ModeOfMap(map);
        if (g_CurrentMode == Mode_MvM)
        {
            CreateTimer(3.0, Timer_MvMBots, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
        }
    }
}

public void OnAllPluginsLoaded()
{
    g_bNativeVotes = LibraryExists("nativevotes");
    HookCallVote();
}

public void OnLibraryAdded(const char[] name)
{
    if (StrEqual(name, "nativevotes"))
    {
        g_bNativeVotes = true;
        HookCallVote();
    }
}

public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name, "nativevotes"))
    {
        g_bNativeVotes = false;
        g_bCallVoteHooked = false;
    }
}

public void OnPluginEnd()
{
    if (g_bNativeVotes && g_bCallVoteHooked)
    {
        NativeVotes_UnregisterVoteCommand(NativeVotesOverride_ChgLevel, CallVote_Map);
        NativeVotes_UnregisterVoteCommand(NativeVotesOverride_NextLevel, CallVote_Map);
    }
}

void HookCallVote()
{
    if (!g_bNativeVotes || g_bCallVoteHooked)
    {
        return;
    }

    NativeVotes_RegisterVoteCommand(NativeVotesOverride_ChgLevel, CallVote_Map);
    NativeVotes_RegisterVoteCommand(NativeVotesOverride_NextLevel, CallVote_Map);
    g_bCallVoteHooked = true;
}

// Modes

Mode ModeOfMap(const char[] map)
{
    // Workshop maps come as workshop/name.ugc123, so look at the part after the slash.
    char display[PLATFORM_MAX_PATH];
    GetMapDisplayName(map, display, sizeof(display));
    return StrContains(display, "mvm_", false) == 0 ? Mode_MvM : Mode_Vanilla;
}

// Community missions use icons, models and sounds the players don't have. The server only
// sends files in the download table, so add the ones this map's missions need.
void AddMissionDownloads()
{
    char map[PLATFORM_MAX_PATH], path[PLATFORM_MAX_PATH], line[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    GetMapDisplayName(map, map, sizeof(map));
    FormatEx(path, sizeof(path), "scripts/eternal_downloads/%s.txt", map);
    File f = OpenFile(path, "r", true);
    if (f == null)
    {
        return;
    }
    int n = 0;
    while (f.ReadLine(line, sizeof(line)))
    {
        TrimString(line);
        if (line[0] != '\0')
        {
            AddFileToDownloadsTable(line);
            n++;
        }
    }
    delete f;
    LogMessage("Added %d mission files to the download table for %s.", n, map);
}

public void OnMapStart()
{
    AddMissionDownloads();
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    g_CurrentMode = ModeOfMap(map);
    g_sPendingMap[0] = '\0';
}

public void OnConfigsExecuted()
{
    // server.cfg already ran; the mode cfg goes on top of it.
    ServerCommand("exec eternal/mode_%s.cfg", g_sModeNames[g_CurrentMode]);
    LogMessage("Mode: %s", g_sModeNames[g_CurrentMode]);

    if (g_CurrentMode == Mode_Vanilla)
    {
        CreateTimer(5.0, Timer_FirstBot, _, TIMER_FLAG_NO_MAPCHANGE);
    }
    else
    {
        CreateTimer(3.0, Timer_MvMBots, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }
}

// MvM defenders: RED gets bots (the Bot Overhaul MvM plugins teach them to play) until
// it has eternal_mvm_bots players, and they leave as people join. Robots are on BLU and
// spectator, so they never count. One bot in or out per tick keeps it calm.
public Action Timer_MvMBots(Handle timer)
{
    if (g_CurrentMode != Mode_MvM)
    {
        return Plugin_Stop;
    }
    if (GetGameTime() < g_fBotsSettleUntil)
    {
        return Plugin_Continue;
    }

    int people = 0, redPeople = 0, redBots = 0, kickable = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsClientSourceTV(i) || IsClientReplay(i))
        {
            continue;
        }

        bool red = GetClientTeam(i) == 2;
        if (IsFakeClient(i))
        {
            if (red)
            {
                redBots++;
                // Prefer kicking a dead bot so nobody vanishes mid-fight.
                if (kickable == 0 || !IsPlayerAlive(i))
                {
                    kickable = i;
                }
            }
        }
        else
        {
            people++;
            if (red)
            {
                redPeople++;
            }
        }
    }

    int want = 0;
    if (people > 0)
    {
        want = g_cvMvMBots.IntValue - redPeople;
        if (want < 0)
        {
            want = 0;
        }
        if (redPeople + want > 6)
        {
            want = 6 - redPeople;
        }
    }

    if (redBots < want)
    {
        ServerCommand("tf_bot_add 1 red");
        g_fBotsSettleUntil = GetGameTime() + 6.0;
    }
    else if (redBots > want && kickable != 0)
    {
        KickClient(kickable, "Making room");
        g_fBotsSettleUntil = GetGameTime() + 6.0;
    }
    return Plugin_Continue;
}

// TF2 only starts filling the bot quota after someone joins. One bot gets it going,
// so the server never shows up empty in the browser.
public Action Timer_FirstBot(Handle timer)
{
    if (g_CurrentMode != Mode_Vanilla || g_cvBotQuota == null || g_cvBotQuota.IntValue <= 0)
    {
        return Plugin_Stop;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && !IsClientSourceTV(i) && !IsClientReplay(i))
        {
            return Plugin_Stop;
        }
    }

    ServerCommand("tf_bot_add 1");
    return Plugin_Stop;
}

bool PickMapForMode(Mode mode, char[] map, int maxlen)
{
    char path[PLATFORM_MAX_PATH];
    g_cvCycle[mode].GetString(path, sizeof(path));

    File file = OpenFile(path, "r", true);
    if (file == null)
    {
        LogError("Could not open map list %s", path);
        return false;
    }

    ArrayList maps = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
    char line[PLATFORM_MAX_PATH];
    while (file.ReadLine(line, sizeof(line)))
    {
        int comment = StrContains(line, "//");
        if (comment != -1)
        {
            line[comment] = '\0';
        }
        TrimString(line);

        if (line[0] != '\0' && ModeOfMap(line) == mode && IsMapValid(line))
        {
            maps.PushString(line);
        }
    }
    delete file;

    bool found = maps.Length > 0;
    if (found)
    {
        maps.GetString(GetRandomInt(0, maps.Length - 1), map, maxlen);
    }
    delete maps;
    return found;
}

void SwitchToMap(const char[] map, float delay)
{
    strcopy(g_sPendingMap, sizeof(g_sPendingMap), map);
    CreateTimer(delay, Timer_ChangeMap, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_ChangeMap(Handle timer)
{
    if (g_sPendingMap[0] != '\0')
    {
        ForceChangeLevel(g_sPendingMap, "RedeEternalBR mode/map vote");
    }
    return Plugin_Stop;
}

Mode OtherMode()
{
    return g_CurrentMode == Mode_MvM ? Mode_Vanilla : Mode_MvM;
}

// !mode

public Action Cmd_Mode(int client, int args)
{
    if (client == 0)
    {
        ReplyToCommand(client, "Use sm_setmode from the console.");
        return Plugin_Handled;
    }

    if (!g_bNativeVotes)
    {
        ReplyToCommand(client, "[RedeEternalBR] Votes are not available right now.");
        return Plugin_Handled;
    }

    if (NativeVotes_IsVoteInProgress())
    {
        ReplyToCommand(client, "[RedeEternalBR] There's already a vote going on.");
        return Plugin_Handled;
    }

    float wait = g_fLastModeVote + g_cvVoteCooldown.FloatValue - GetGameTime();
    if (wait > 0.0)
    {
        ReplyToCommand(client, "[RedeEternalBR] Wait %d seconds before calling another mode vote.", RoundToCeil(wait));
        return Plugin_Handled;
    }

    Mode target = OtherMode();
    char map[PLATFORM_MAX_PATH];
    if (!PickMapForMode(target, map, sizeof(map)))
    {
        ReplyToCommand(client, "[RedeEternalBR] No %s maps are installed.", g_sModeTitles[target]);
        return Plugin_Handled;
    }

    NativeVote vote = new NativeVote(Handler_ModeVote, NativeVotesType_Custom_YesNo);
    vote.Initiator = client;
    vote.SetDetails("Switch to %s? (%s)", g_sModeTitles[target], map);
    strcopy(g_sPendingMap, sizeof(g_sPendingMap), map);
    g_fLastModeVote = GetGameTime();

    if (!vote.DisplayVoteToAll(g_cvVoteTime.IntValue))
    {
        g_sPendingMap[0] = '\0';
        ReplyToCommand(client, "[RedeEternalBR] Could not start the vote.");
        return Plugin_Handled;
    }

    LogAction(client, -1, "\"%L\" called a mode vote for %s (%s)", client, g_sModeNames[target], map);
    return Plugin_Handled;
}

public int Handler_ModeVote(NativeVote vote, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            vote.Close();
        }
        case MenuAction_VoteCancel:
        {
            g_sPendingMap[0] = '\0';
            vote.DisplayFail(param1 == VoteCancel_NoVotes ? NativeVotesFail_NotEnoughVotes : NativeVotesFail_Generic);
        }
        case MenuAction_VoteEnd:
        {
            int yes, no;
            CountVotes(param1, param2, yes, no);

            if (param1 == NATIVEVOTES_VOTE_YES && yes > no)
            {
                vote.DisplayPass("Switching mode: %s", g_sPendingMap);
                PrintToChatAll("[RedeEternalBR] Mode vote passed (%d yes, %d no). Changing to %s.", yes, no, g_sPendingMap);
                SwitchToMap(g_sPendingMap, 5.0);
            }
            else
            {
                vote.DisplayFail(NativeVotesFail_Loses);
                PrintToChatAll("[RedeEternalBR] Mode vote failed (%d yes, %d no).", yes, no);
                g_sPendingMap[0] = '\0';
            }
        }
    }
    return 0;
}

// param1 is the winning item, param2 packs total votes in the low 16 bits.
void CountVotes(int winner, int packed, int &yes, int &no)
{
    int winnerVotes, totalVotes;
    NativeVotes_GetInfo(packed, winnerVotes, totalVotes);
    if (winner == NATIVEVOTES_VOTE_YES)
    {
        yes = winnerVotes;
        no = totalVotes - winnerVotes;
    }
    else
    {
        no = winnerVotes;
        yes = totalVotes - winnerVotes;
    }
}

// sm_setmode

public Action Cmd_SetMode(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "Usage: sm_setmode <vanilla|mvm> [map]   (now: %s)", g_sModeNames[g_CurrentMode]);
        return Plugin_Handled;
    }

    char arg[16];
    GetCmdArg(1, arg, sizeof(arg));

    Mode target;
    if (StrEqual(arg, "mvm", false))
    {
        target = Mode_MvM;
    }
    else if (StrEqual(arg, "vanilla", false))
    {
        target = Mode_Vanilla;
    }
    else
    {
        ReplyToCommand(client, "Unknown mode \"%s\". Use vanilla or mvm.", arg);
        return Plugin_Handled;
    }

    char map[PLATFORM_MAX_PATH];
    if (args >= 2)
    {
        GetCmdArg(2, map, sizeof(map));
        if (!IsMapValid(map) || ModeOfMap(map) != target)
        {
            ReplyToCommand(client, "\"%s\" is not a valid %s map.", map, g_sModeNames[target]);
            return Plugin_Handled;
        }
    }
    else if (!PickMapForMode(target, map, sizeof(map)))
    {
        ReplyToCommand(client, "No %s maps are installed.", g_sModeNames[target]);
        return Plugin_Handled;
    }

    ShowActivity2(client, "[RedeEternalBR] ", "Switching to %s on %s.", g_sModeTitles[target], map);
    LogAction(client, -1, "\"%L\" switched mode to %s (%s)", client, g_sModeNames[target], map);
    SwitchToMap(map, 3.0);
    return Plugin_Handled;
}

// MvM waves start with !start instead of the ready button, so nobody gets left behind
// on the loading screen. !start readies the whole RED team through the game's own command.
public Action Listener_Ready(int client, const char[] command, int argc)
{
    if (g_CurrentMode != Mode_MvM || g_bStarting || client == 0 || IsFakeClient(client))
    {
        return Plugin_Continue;
    }
    char arg[8];
    GetCmdArg(1, arg, sizeof(arg));
    if (StringToInt(arg) == 0)
    {
        return Plugin_Continue;   // un-readying is always fine
    }
    PrintToChat(client, "[RedeEternalBR] Type !start when everyone is in to start the wave.");
    return Plugin_Handled;
}

public Action Cmd_Start(int client, int args)
{
    if (g_CurrentMode != Mode_MvM)
    {
        ReplyToCommand(client, "[RedeEternalBR] !start is for Mann vs. Machine.");
        return Plugin_Handled;
    }
    if (client != 0 && GetClientTeam(client) != 2)
    {
        ReplyToCommand(client, "[RedeEternalBR] Join RED first.");
        return Plugin_Handled;
    }
    // Before the first wave MvM sits in pregame, not between rounds: only a running wave rules it out.
    if (GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        ReplyToCommand(client, "[RedeEternalBR] The wave is already running.");
        return Plugin_Handled;
    }

    int loading = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && !IsFakeClient(i) && (!IsClientInGame(i) || GetClientTeam(i) < 2))
        {
            loading++;
        }
    }
    if (loading > 0 && args == 0)
    {
        ReplyToCommand(client, "[RedeEternalBR] %d player(s) still loading or picking a team. Type !start again to go anyway, or wait.", loading);
        // A second !start within 15 seconds goes ahead.
        static float lastAsk = -100.0;
        if (GetGameTime() - lastAsk > 15.0)
        {
            lastAsk = GetGameTime();
            return Plugin_Handled;
        }
    }

    // Alone on RED, or no votes available: start right away. Otherwise RED votes on it.
    int red[MAXPLAYERS];
    int numRed = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2)
        {
            red[numRed++] = i;
        }
    }
    if (numRed <= 1 || !g_bNativeVotes || client == 0)
    {
        StartWave(client);
        return Plugin_Handled;
    }
    if (NativeVotes_IsVoteInProgress())
    {
        ReplyToCommand(client, "[RedeEternalBR] There's already a vote going on.");
        return Plugin_Handled;
    }

    NativeVote vote = new NativeVote(Handler_StartVote, NativeVotesType_Custom_YesNo);
    vote.Initiator = client;
    vote.SetDetails("Start the wave?");
    if (!vote.DisplayVote(red, numRed, 15))
    {
        ReplyToCommand(client, "[RedeEternalBR] Could not start the vote.");
        return Plugin_Handled;
    }
    PrintToChatAll("[RedeEternalBR] %N wants to start the wave: vote on it (F1 yes, F2 no).", client);
    return Plugin_Handled;
}

public int Handler_StartVote(NativeVote vote, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            vote.Close();
        }
        case MenuAction_VoteCancel:
        {
            vote.DisplayFail(param1 == VoteCancel_NoVotes ? NativeVotesFail_NotEnoughVotes : NativeVotesFail_Generic);
        }
        case MenuAction_VoteEnd:
        {
            int yes, no;
            CountVotes(param1, param2, yes, no);
            if (param1 == NATIVEVOTES_VOTE_YES && yes > no && GameRules_GetRoundState() != RoundState_RoundRunning)
            {
                vote.DisplayPass("Starting the wave");
                StartWave(0);
            }
            else
            {
                vote.DisplayFail(NativeVotesFail_Loses);
                PrintToChatAll("[RedeEternalBR] Not starting yet (%d yes, %d no).", yes, no);
            }
        }
    }
    return 0;
}

// Readies every human on RED, which is what starts an MvM wave.
void StartWave(int client)
{
    g_bStarting = true;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2)
        {
            FakeClientCommand(i, "tournament_player_readystate 1");
        }
    }
    g_bStarting = false;
    if (client > 0)
    {
        PrintToChatAll("[RedeEternalBR] %N started the wave.", client);
    }
    else
    {
        PrintToChatAll("[RedeEternalBR] Starting the wave.");
    }
}

public Action Cmd_Launcher(int client, int args)
{
    if (client == 0)
    {
        return Plugin_Handled;
    }
    char url[256];
    g_cvLauncherUrl.GetString(url, sizeof(url));
    ShowMOTDPanel(client, "Eternal", url, MOTDPANEL_TYPE_URL);
    return Plugin_Handled;
}

public Action Cmd_Motd(int client, int args)
{
    if (client != 0)
    {
        ShowMOTDPanel(client, "RedeEternalBR", "motd", MOTDPANEL_TYPE_INDEX);
    }
    return Plugin_Handled;
}

public Action Cmd_PrintMode(int client, int args)
{
    ReplyToCommand(client, "%s", g_sModeNames[g_CurrentMode]);
    return Plugin_Handled;
}

// Call Vote > Change Level / Next Level becomes a plain yes/no vote.
// A "no" keeps the current map.

public Action CallVote_Map(int client, NativeVotesOverride overrideType, const char[] voteArgument, NativeVotesKickType kickType, int target)
{
    if (NativeVotes_IsVoteInProgress())
    {
        NativeVotes_DisplayCallVoteFail(client, NativeVotesCallFail_AlreadyActive);
        return Plugin_Handled;
    }

    int delay = NativeVotes_CheckVoteDelay();
    if (delay > 0)
    {
        NativeVotes_DisplayCallVoteFail(client, NativeVotesCallFail_Recent, delay);
        return Plugin_Handled;
    }

    if (voteArgument[0] == '\0' || !IsMapValid(voteArgument))
    {
        NativeVotes_DisplayCallVoteFail(client, NativeVotesCallFail_MapNotValid);
        return Plugin_Handled;
    }

    NativeVotesType type = overrideType == NativeVotesOverride_ChgLevel ? NativeVotesType_ChgLevel : NativeVotesType_NextLevel;
    NativeVote vote = new NativeVote(Handler_MapVote, type);
    vote.Initiator = client;
    vote.SetDetails(voteArgument);

    if (!vote.DisplayVoteToAll(g_cvVoteTime.IntValue))
    {
        return Plugin_Handled;
    }

    LogAction(client, -1, "\"%L\" called a %s vote for %s", client, type == NativeVotesType_ChgLevel ? "change level" : "next level", voteArgument);
    return Plugin_Handled;
}

public int Handler_MapVote(NativeVote vote, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            vote.Close();
        }
        case MenuAction_VoteCancel:
        {
            vote.DisplayFail(param1 == VoteCancel_NoVotes ? NativeVotesFail_NotEnoughVotes : NativeVotesFail_Generic);
        }
        case MenuAction_VoteEnd:
        {
            char map[PLATFORM_MAX_PATH];
            vote.GetDetails(map, sizeof(map));

            int yes, no;
            CountVotes(param1, param2, yes, no);

            if (param1 != NATIVEVOTES_VOTE_YES || yes <= no)
            {
                vote.DisplayFail(NativeVotesFail_Loses);
                LogMessage("Map vote for %s failed (%d yes, %d no)", map, yes, no);
                return 0;
            }

            LogMessage("Map vote for %s passed (%d yes, %d no)", map, yes, no);
            if (vote.VoteType == NativeVotesType_ChgLevel)
            {
                vote.DisplayPassEx(NativeVotesPass_ChgLevel, map);
                SwitchToMap(map, 5.0);
            }
            else
            {
                vote.DisplayPassEx(NativeVotesPass_NextLevel, map);
                SetNextMap(map);
            }
        }
    }
    return 0;
}

// !commands

public Action Cmd_Commands(int client, int args)
{
    if (client == 0)
    {
        ReplyToCommand(client, "In-game only.");
        return Plugin_Handled;
    }

    Menu menu = new Menu(Handler_Commands);
    menu.SetTitle("RedeEternalBR (%s)", g_sModeTitles[g_CurrentMode]);
    menu.AddItem("sm_mm", "Pick a custom player model (!mm)");
    if (g_CurrentMode == Mode_MvM)
    {
        menu.AddItem("sm_start", "Start the wave (!start)");
    }
    menu.AddItem("sm_mode", g_CurrentMode == Mode_MvM ? "Vote to go back to vanilla (!mode)" : "Vote to play MvM (!mode)");
    menu.AddItem("sm_rtv", "Vote to change the map (!rtv)");
    menu.AddItem("sm_nominate", "Nominate a map for the next vote (!nominate)");
    menu.AddItem("info", "Show the next map and time left");
    menu.AddItem("sm_motd", "Welcome page and rules (!motd)");
    menu.AddItem("sm_launcher", "Get the Eternal launcher (!launcher)");
    menu.Display(client, 30);
    return Plugin_Handled;
}

public int Handler_Commands(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        char cmd[32];
        menu.GetItem(item, cmd, sizeof(cmd));
        if (StrEqual(cmd, "info"))
        {
            PrintMapInfo(client);
        }
        else
        {
            FakeClientCommand(client, cmd);
        }
    }
    return 0;
}

void PrintMapInfo(int client)
{
    char map[PLATFORM_MAX_PATH], next[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    if (!GetNextMap(next, sizeof(next)))
    {
        strcopy(next, sizeof(next), "decided by vote");
    }

    int left;
    if (GetMapTimeLeft(left) && left > 0)
    {
        PrintToChat(client, "[RedeEternalBR] Map: %s, %d:%02d left. Next: %s", map, left / 60, left % 60, next);
    }
    else
    {
        PrintToChat(client, "[RedeEternalBR] Map: %s. Next: %s", map, next);
    }
}

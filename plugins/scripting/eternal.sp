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
#include <morecolors>
#include <tf2_stocks>
#include <tf2utils>

native bool Eternal_IsPunished(int client);   // eternal_sentinel: frogs and frozen cheaters

#pragma newdecls required

#define PLUGIN_VERSION "1.0.0"

enum Mode
{
    Mode_Vanilla = 0,
    Mode_MvM,
    Mode_VSH
}
#define MODES 3

static const char g_sModeNames[][] = { "vanilla", "mvm", "vsh" };
static const char g_sModeTitles[][] = { "Vanilla", "Mann vs. Machine", "Versus Saxton Hale" };

#define TAG "{gold}[RedeEternalBR]{default} "

ConVar g_cvCycle[MODES];
ConVar g_cvVoteTime;
ConVar g_cvVoteCooldown;
ConVar g_cvBotQuota;
ConVar g_cvMvMBots;
ConVar g_cvLauncherUrl;

Mode g_CurrentMode = Mode_Vanilla;
bool g_bNativeVotes = false;
bool g_bCallVoteHooked = false;
float g_fLastModeVote = -9999.0;
ConVar g_cvAutoVote;
int g_iNextAutoVote = 0;      // GetTime() of the next "switch or stay?" vote
char g_sPendingMap[PLATFORM_MAX_PATH];
Mode g_PendingMode;
ConVar g_cvScrambleCooldown;
StringMap g_Aliases;
float g_fLastVshRestart = -9999.0;
float g_vBotPos[MAXPLAYERS + 1][3];       // VSH: where each RED player was at the last check
float g_fBotStillSince[MAXPLAYERS + 1];
static const char g_sAliases[][][] = {
    { "sm_mudarmapa",   "sm_rtv" },
    { "sm_trocarmapa",  "sm_rtv" },
    { "sm_indicar",     "sm_nominate" },
    { "sm_nomear",      "sm_nominate" },
    { "sm_equipamento", "sm_loadout" },
    { "sm_equipados",   "sm_loadout" },
    { "sm_modelo",      "sm_mm" },
    { "sm_chefe",       "hale" },
    { "sm_saxton",      "hale" },
    { "sm_fila",        "hale_queue" }
};
float g_fLastScramble = -9999.0;
int g_iMapVoteTries = 0;
float g_fBotsSettleUntil = 0.0;   // after a bot is added or kicked, wait before counting again
int g_iHeadsBefore[MAXPLAYERS + 1] = { -1, ... };   // Eyelander heads before a killing swing on a robot
int g_iCountdown = 0;             // seconds left before !start readies RED
Handle g_hHud = null;
ConVar g_cvStartCountdown;
bool g_bStarting = false;          // !start is readying everyone, let those through

public Plugin myinfo =
{
    name        = "RedeEternalBR",
    author      = "holid4y",
    description = "Vanilla/MvM modes, mode vote, map vote and the !commands menu",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/holid4y/EternalSBR"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    MarkNativeAsOptional("Eternal_IsPunished");
    return APLRes_Success;
}

bool IsPunished(int client)
{
    return GetFeatureStatus(FeatureType_Native, "Eternal_IsPunished") == FeatureStatus_Available && Eternal_IsPunished(client);
}

// People who get a say: humans that aren't frogs or frozen cheaters. team 0 = any team.
int GetVoters(int[] voters, int team = 0)
{
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && !IsPunished(i) && (team == 0 || GetClientTeam(i) == team))
        {
            voters[count++] = i;
        }
    }
    return count;
}

// Shows a vote to everyone who gets a say. False if there's nobody or it couldn't open.
bool ShowVote(NativeVote vote, int time)
{
    int[] voters = new int[MaxClients];
    int count = GetVoters(voters);
    return count > 0 && vote.DisplayVote(voters, count, time);
}

public void OnPluginStart()
{
    g_cvCycle[Mode_Vanilla] = CreateConVar("eternal_cycle_vanilla", "cfg/mapcycle.txt", "Map list used when switching to vanilla.");
    g_cvCycle[Mode_MvM]     = CreateConVar("eternal_cycle_mvm", "cfg/mapcycle_mvm.txt", "Map list used when switching to MvM.");
    g_cvCycle[Mode_VSH]     = CreateConVar("eternal_cycle_vsh", "cfg/mapcycle_vsh.txt", "Map list used when switching to Versus Saxton Hale.");
    g_cvVoteTime            = CreateConVar("eternal_mode_vote_time", "20", "How long the mode vote stays open, in seconds.", _, true, 10.0, true, 60.0);
    g_cvVoteCooldown        = CreateConVar("eternal_mode_vote_cooldown", "300", "Seconds between two mode votes.", _, true, 0.0);
    g_cvLauncherUrl         = CreateConVar("eternal_launcher_url", "https://holid4y.github.io/EternalTF2Launcher/", "Page !launcher opens.");
    g_cvStartCountdown      = CreateConVar("eternal_start_countdown", "15", "Segundos de contagem na tela depois do !iniciar, antes da contagem do próprio jogo.", _, true, 0.0, true, 60.0);
    g_hHud = CreateHudSynchronizer();
    HookEvent("player_hurt", Event_PlayerHurt);
    HookEvent("player_death", Event_PlayerDeath);
    HookEvent("player_team", Event_PlayerTeam);
    HookEvent("player_spawn", Event_PlayerSpawn);
    CreateTimer(2.0, Timer_VshStuckBots, _, TIMER_REPEAT);
    g_cvScrambleCooldown    = CreateConVar("eternal_scramble_cooldown", "300", "Segundos entre duas votações de !scramble.", _, true, 0.0);
    g_cvAutoVote            = CreateConVar("eternal_mode_autovote", "1800", "A cada quantos segundos perguntar se trocam de modo ou continuam (0 = nunca).", _, true, 0.0);
    g_cvMvMBots             = CreateConVar("eternal_mvm_bots", "0", "In MvM, bots join RED until the team has this many players (0 = no bots). Only while a person is on the server.", _, true, 0.0, true, 6.0);
    AutoExecConfig(true, "eternal");

    g_cvBotQuota = FindConVar("tf_bot_quota");

    RegConsoleCmd("sm_mode", Cmd_Mode, "Abre uma votação para trocar entre vanilla e MvM.");
    RegConsoleCmd("sm_modo", Cmd_Mode, "Abre uma votação para trocar entre vanilla e MvM.");
    RegAdminCmd("sm_setmode", Cmd_SetMode, ADMFLAG_CHANGEMAP, "sm_setmode <vanilla|mvm|vsh> [mapa]: troca de modo na hora.");
    RegConsoleCmd("sm_commands", Cmd_Commands, "Mostra o que dá para fazer no servidor.");
    RegConsoleCmd("sm_comandos", Cmd_Commands, "Mostra o que dá para fazer no servidor.");
    RegConsoleCmd("sm_eternal_mode", Cmd_PrintMode, "Mostra o modo atual.");
    RegConsoleCmd("sm_launcher", Cmd_Launcher, "Abre a página do launcher Eternal.");
    RegConsoleCmd("sm_motd", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_regras", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_start", Cmd_Start, "MvM: começa a wave quando todo mundo entrou.");
    RegConsoleCmd("sm_iniciar", Cmd_Start, "MvM: começa a wave quando todo mundo entrou.");
    RegConsoleCmd("sm_scramble", Cmd_Scramble, "Vanilla: vota para embaralhar os times.");
    RegConsoleCmd("sm_embaralhar", Cmd_Scramble, "Vanilla: vota para embaralhar os times.");
    RegConsoleCmd("sm_misturar", Cmd_Scramble, "Vanilla: vota para embaralhar os times.");
    RegConsoleCmd("sm_comecar", Cmd_Start, "MvM: começa a wave quando todo mundo entrou.");
    RegConsoleCmd("sm_ajuda", Cmd_Commands, "Mostra o que dá para fazer no servidor.");
    RegConsoleCmd("sm_boasvindas", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_eternal", Cmd_Launcher, "Abre a página do launcher Eternal.");
    RegConsoleCmd("sm_proximomapa", Cmd_NextMap, "Mostra o próximo mapa.");
    RegConsoleCmd("sm_tempo", Cmd_TimeLeft, "Mostra quanto falta para trocar de mapa.");
    RegAdminCmd("sm_definirmodo", Cmd_SetMode, ADMFLAG_CHANGEMAP, "sm_definirmodo <vanilla|mvm|vsh> [mapa]");
    // Portuguese names for commands that live in other plugins: they just run the original.
    g_Aliases = new StringMap();
    for (int i = 0; i < sizeof(g_sAliases); i++)
    {
        g_Aliases.SetString(g_sAliases[i][0], g_sAliases[i][1]);
        RegConsoleCmd(g_sAliases[i][0], Cmd_Alias, "Atalho em português.");
    }
    AddCommandListener(Listener_Ready, "tournament_player_readystate");
    AddCommandListener(Listener_CallVote, "callvote");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPostAdminCheck(i);
        }
    }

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
    if (StrContains(display, "mvm_", false) == 0)
    {
        return Mode_MvM;
    }
    // VSH-Rewrite takes over vsh_ and arena_ maps on its own.
    if (StrContains(display, "vsh_", false) == 0 || StrContains(display, "arena_", false) == 0)
    {
        return Mode_VSH;
    }
    return Mode_Vanilla;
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

// The server is Brazilian: SourceMod's own messages (votes, StAC, !rtv...) go out in Portuguese
// whatever language each player's game is in.
public void OnClientPostAdminCheck(int client)
{
    int lang = GetLanguageByCode("pt");
    if (lang != -1 && !IsFakeClient(client))
    {
        SetClientLanguage(client, lang);
    }
}

public void OnMapStart()
{
    AddMissionDownloads();
    CreateTimer(30.0, Timer_AutoVote, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    CreateTimer(12.0, Timer_StartHint, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    g_iCountdown = 0;
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    g_CurrentMode = ModeOfMap(map);
    g_sPendingMap[0] = '\0';
    SetMapcycle();
}

// Before anyone's OnConfigsExecuted: the map vote, nominations and !map read this list then.
void SetMapcycle()
{
    char path[PLATFORM_MAX_PATH];
    g_cvCycle[g_CurrentMode].GetString(path, sizeof(path));
    ConVar cycle = FindConVar("mapcyclefile");
    if (cycle != null)
    {
        // mapcyclefile is relative to cfg/, our cvars include it.
        if (StrContains(path, "cfg/") == 0)
        {
            cycle.SetString(path[4]);
        }
        else
        {
            cycle.SetString(path);
        }
    }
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
    else if (g_CurrentMode == Mode_MvM)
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
        KickClient(kickable, "Abrindo vaga");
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

// Maps of that mode from its rotation, shuffled. Caller deletes it; null if the list can't be read.
ArrayList MapsForMode(Mode mode)
{
    char path[PLATFORM_MAX_PATH];
    g_cvCycle[mode].GetString(path, sizeof(path));

    File file = OpenFile(path, "r", true);
    if (file == null)
    {
        LogError("Could not open map list %s", path);
        return null;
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

    for (int i = maps.Length - 1; i > 0; i--)
    {
        maps.SwapAt(i, GetRandomInt(0, i));
    }
    return maps;
}

bool PickMapForMode(Mode mode, char[] map, int maxlen)
{
    ArrayList maps = MapsForMode(mode);
    if (maps == null)
    {
        return false;
    }
    bool found = maps.Length > 0;
    if (found)
    {
        maps.GetString(0, map, maxlen);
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

bool ModeHasMaps(Mode mode)
{
    char map[PLATFORM_MAX_PATH];
    return PickMapForMode(mode, map, sizeof(map));
}

// !mode

public Action Cmd_Mode(int client, int args)
{
    if (client == 0)
    {
        ReplyToCommand(client, "Use sm_setmode pelo console.");
        return Plugin_Handled;
    }

    if (!g_bNativeVotes)
    {
        MC_ReplyToCommand(client, TAG ... "{red}Votações indisponíveis agora.");
        return Plugin_Handled;
    }

    if (NativeVotes_IsVoteInProgress())
    {
        MC_ReplyToCommand(client, TAG ... "Já tem uma votação rolando.");
        return Plugin_Handled;
    }

    float wait = g_fLastModeVote + g_cvVoteCooldown.FloatValue - GetEngineTime();
    if (wait > 0.0)
    {
        MC_ReplyToCommand(client, TAG ... "Espere {orange}%d s{default} para pedir outra votação de modo.", RoundToCeil(wait));
        return Plugin_Handled;
    }

    if (!StartModeVote(client))
    {
        MC_ReplyToCommand(client, TAG ... "{red}Não deu para abrir a votação.");
        return Plugin_Handled;
    }
    LogAction(client, -1, "\"%L\" called a mode vote", client);
    return Plugin_Handled;
}

// Every other mode that has maps, plus staying put. Nobody voting means staying.
bool StartModeVote(int initiator)
{
    NativeVote vote = new NativeVote(Handler_ModeVote, NativeVotesType_Custom_Mult);
    vote.SetDetails("Qual modo jogar agora?");
    if (initiator > 0)
    {
        vote.Initiator = initiator;
    }

    char info[8], label[64];
    FormatEx(label, sizeof(label), "Continuar no %s", g_sModeTitles[g_CurrentMode]);
    vote.AddItem("stay", label);
    int options = 0;
    for (int m = 0; m < MODES; m++)
    {
        if (view_as<Mode>(m) != g_CurrentMode && ModeHasMaps(view_as<Mode>(m)))
        {
            IntToString(m, info, sizeof(info));
            vote.AddItem(info, g_sModeTitles[m]);
            options++;
        }
    }
    if (options == 0)
    {
        vote.Close();
        return false;
    }

    g_fLastModeVote = GetEngineTime();
    g_iNextAutoVote = GetTime() + g_cvAutoVote.IntValue;
    if (!ShowVote(vote, g_cvVoteTime.IntValue))
    {
        vote.Close();
        return false;
    }
    return true;
}

// Every 30 minutes of play: switch mode or stay? Never in the middle of an MvM wave.
public Action Timer_AutoVote(Handle timer)
{
    int every = g_cvAutoVote.IntValue;
    if (every <= 0 || !g_bNativeVotes)
    {
        return Plugin_Continue;
    }
    if (g_iNextAutoVote == 0)
    {
        g_iNextAutoVote = GetTime() + every;
    }

    int[] voters = new int[MaxClients];
    if (GetVoters(voters) == 0)
    {
        g_iNextAutoVote = GetTime() + every;
        return Plugin_Continue;
    }
    if (GetTime() < g_iNextAutoVote || NativeVotes_IsVoteInProgress() || NativeVotes_CheckVoteDelay() > 0)
    {
        return Plugin_Continue;
    }
    if (g_CurrentMode == Mode_MvM && GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        return Plugin_Continue;
    }

    if (StartModeVote(0))
    {
        MC_PrintToChatAll(TAG ... "Já faz um tempo: {skyblue}trocar de modo{default} ou {limegreen}continuar{default}? Votem com as teclas {limegreen}F1{default} a {limegreen}F3{default}.");
    }
    return Plugin_Continue;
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
            MC_PrintToChatAll(TAG ... "Ninguém votou: continuamos no {skyblue}%s{default}.", g_sModeTitles[g_CurrentMode]);
        }
        case MenuAction_VoteEnd:
        {
            char choice[8];
            vote.GetItem(param1, choice, sizeof(choice));
            if (StrEqual(choice, "stay"))
            {
                vote.DisplayPass("Continuando no %s", g_sModeTitles[g_CurrentMode]);
                MC_PrintToChatAll(TAG ... "Continuamos no {skyblue}%s{default}.", g_sModeTitles[g_CurrentMode]);
                g_sPendingMap[0] = '\0';
                return 0;
            }
            g_PendingMode = view_as<Mode>(StringToInt(choice));
            vote.DisplayPass("Indo para %s", g_sModeTitles[g_PendingMode]);
            MC_PrintToChatAll(TAG ... "Próximo modo: {limegreen}%s{default}! Agora votem no mapa.", g_sModeTitles[g_PendingMode]);
            g_iMapVoteTries = 0;
            CreateTimer(1.0, Timer_MapVote, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
        }
    }
    return 0;
}

// After the mode vote: up to 5 maps of the new mode (the most a TF2 vote shows).
public Action Timer_MapVote(Handle timer)
{
    ArrayList maps = MapsForMode(g_PendingMode);
    if (maps == null || maps.Length == 0)
    {
        delete maps;
        MC_PrintToChatAll(TAG ... "{red}Nenhum mapa de %s instalado.", g_sModeTitles[g_PendingMode]);
        return Plugin_Stop;
    }

    // The game needs a moment between two votes; after ~15 s just pick one.
    if (NativeVotes_IsVoteInProgress() || NativeVotes_CheckVoteDelay() > 0)
    {
        if (++g_iMapVoteTries < 15)
        {
            delete maps;
            return Plugin_Continue;
        }
    }
    else
    {
        NativeVote vote = new NativeVote(Handler_ModeMapVote, NativeVotesType_Custom_Mult);
        vote.SetDetails("Qual mapa de %s?", g_sModeTitles[g_PendingMode]);
        char map[PLATFORM_MAX_PATH];
        for (int i = 0; i < maps.Length && i < 5; i++)
        {
            maps.GetString(i, map, sizeof(map));
            vote.AddItem(map, map);
        }
        maps.GetString(0, g_sPendingMap, sizeof(g_sPendingMap));   // if nobody votes
        delete maps;
        if (ShowVote(vote, g_cvVoteTime.IntValue))
        {
            return Plugin_Stop;
        }
        vote.Close();
        SwitchToMap(g_sPendingMap, 3.0);
        return Plugin_Stop;
    }

    maps.GetString(0, g_sPendingMap, sizeof(g_sPendingMap));
    delete maps;
    MC_PrintToChatAll(TAG ... "Indo para {skyblue}%s{default}.", g_sPendingMap);
    SwitchToMap(g_sPendingMap, 3.0);
    return Plugin_Stop;
}

public int Handler_ModeMapVote(NativeVote vote, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            vote.Close();
        }
        case MenuAction_VoteCancel:
        {
            vote.DisplayFail(NativeVotesFail_NotEnoughVotes);
            MC_PrintToChatAll(TAG ... "Ninguém votou: indo para {skyblue}%s{default}.", g_sPendingMap);
            SwitchToMap(g_sPendingMap, 3.0);
        }
        case MenuAction_VoteEnd:
        {
            char map[PLATFORM_MAX_PATH];
            vote.GetItem(param1, map, sizeof(map));
            vote.DisplayPass("Indo para %s", map);
            MC_PrintToChatAll(TAG ... "Mapa escolhido: {skyblue}%s{default}.", map);
            SwitchToMap(map, 5.0);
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
        ReplyToCommand(client, "Uso: sm_setmode <vanilla|mvm|vsh> [mapa]   (agora: %s)", g_sModeNames[g_CurrentMode]);
        return Plugin_Handled;
    }

    char arg[16];
    GetCmdArg(1, arg, sizeof(arg));

    Mode target = view_as<Mode>(-1);
    for (int m = 0; m < MODES; m++)
    {
        if (StrEqual(arg, g_sModeNames[m], false))
        {
            target = view_as<Mode>(m);
        }
    }
    if (view_as<int>(target) == -1)
    {
        ReplyToCommand(client, "Modo \"%s\" não existe. Use vanilla, mvm ou vsh.", arg);
        return Plugin_Handled;
    }

    char map[PLATFORM_MAX_PATH];
    if (args >= 2)
    {
        GetCmdArg(2, map, sizeof(map));
        if (!IsMapValid(map) || ModeOfMap(map) != target)
        {
            ReplyToCommand(client, "\"%s\" não é um mapa de %s.", map, g_sModeNames[target]);
            return Plugin_Handled;
        }
    }
    else if (!PickMapForMode(target, map, sizeof(map)))
    {
        ReplyToCommand(client, "Nenhum mapa de %s instalado.", g_sModeNames[target]);
        return Plugin_Handled;
    }

    ShowActivity2(client, "[RedeEternalBR] ", "Trocando para %s em %s.", g_sModeTitles[target], map);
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
    MC_PrintToChat(client, TAG ... "Quando todo mundo tiver entrado, digite {lightgreen}!iniciar{default} para começar a wave.");
    return Plugin_Handled;
}

public Action Cmd_Start(int client, int args)
{
    if (g_CurrentMode != Mode_MvM)
    {
        MC_ReplyToCommand(client, TAG ... "O {lightgreen}!iniciar{default} é só para o Mann vs. Machine.");
        return Plugin_Handled;
    }
    if (client != 0 && GetClientTeam(client) != 2)
    {
        MC_ReplyToCommand(client, TAG ... "Entre no time {red}RED{default} primeiro.");
        return Plugin_Handled;
    }
    // Before the first wave MvM sits in pregame, not between rounds: only a running wave rules it out.
    if (GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        MC_ReplyToCommand(client, TAG ... "A wave já começou.");
        return Plugin_Handled;
    }
    if (g_iCountdown > 0)
    {
        MC_ReplyToCommand(client, TAG ... "A wave já vai começar.");
        return Plugin_Handled;
    }

    int loading = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        // Someone sitting in the welcome page or team menu for over a minute doesn't hold anyone up.
        if (IsClientConnected(i) && !IsFakeClient(i) && (!IsClientInGame(i) || (GetClientTeam(i) < 2 && GetClientTime(i) < 60.0 && !IsPunished(i))))
        {
            loading++;
        }
    }
    if (loading > 0 && args == 0)
    {
        MC_ReplyToCommand(client, TAG ... "{orange}%d{default} jogador(es) ainda carregando ou escolhendo time. Digite {lightgreen}!iniciar{default} de novo para ir mesmo assim, ou espere.", loading);
        // A second !start within 15 seconds goes ahead.
        static float lastAsk = -100.0;
        if (GetEngineTime() - lastAsk > 15.0)
        {
            lastAsk = GetEngineTime();
            return Plugin_Handled;
        }
    }

    // Alone on RED, or no votes available: start right away. Otherwise RED votes on it.
    int[] red = new int[MaxClients];
    int numRed = GetVoters(red, 2);
    if (numRed <= 1 || !g_bNativeVotes || client == 0)
    {
        StartWave(client);
        return Plugin_Handled;
    }
    // Another vote on screen or the game's cooldown between votes: don't make them wait, just go.
    if (NativeVotes_IsVoteInProgress() || NativeVotes_CheckVoteDelay() > 0)
    {
        StartWave(client);
        return Plugin_Handled;
    }

    NativeVote vote = new NativeVote(Handler_StartVote, NativeVotesType_Custom_YesNo);
    vote.Initiator = client;
    vote.SetDetails("Começar a wave?");
    if (!vote.DisplayVote(red, numRed, 15))
    {
        vote.Close();
        StartWave(client);
        return Plugin_Handled;
    }
    MC_PrintToChatAll(TAG ... "{lightgreen}%N{default} quer começar a wave: votem ({limegreen}F1 sim{default}, {red}F2 não{default}).", client);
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
            // Someone asked and nobody said no: go.
            if (param1 == VoteCancel_NoVotes && GameRules_GetRoundState() != RoundState_RoundRunning)
            {
                vote.DisplayPass("Começando a wave");
                StartWave(0);
            }
            else
            {
                vote.DisplayFail(NativeVotesFail_Generic);
            }
        }
        case MenuAction_VoteEnd:
        {
            int yes, no;
            CountVotes(param1, param2, yes, no);
            if (param1 == NATIVEVOTES_VOTE_YES && yes >= no && GameRules_GetRoundState() != RoundState_RoundRunning)
            {
                vote.DisplayPass("Começando a wave");
                StartWave(0);
            }
            else
            {
                vote.DisplayFail(NativeVotesFail_Loses);
                MC_PrintToChatAll(TAG ... "Ainda não vai começar (%d sim, %d não).", yes, no);
            }
        }
    }
    return 0;
}

// A countdown on everyone's screen, then RED is readied (and the game counts down too).
void StartWave(int client)
{
    if (g_iCountdown > 0)
    {
        return;
    }
    if (client > 0)
    {
        MC_PrintToChatAll(TAG ... "{lightgreen}%N{default} começou a wave! Preparem-se.", client);
    }
    else
    {
        MC_PrintToChatAll(TAG ... "{limegreen}A wave vai começar!{default} Preparem-se.");
    }
    g_iCountdown = g_cvStartCountdown.IntValue;
    if (g_iCountdown <= 0)
    {
        ReadyRed();
        return;
    }
    ShowCountdown();
    CreateTimer(1.0, Timer_Countdown, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_Countdown(Handle timer)
{
    if (g_iCountdown <= 0 || GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        g_iCountdown = 0;
        return Plugin_Stop;
    }
    if (--g_iCountdown == 0)
    {
        ReadyRed();
        return Plugin_Stop;
    }
    ShowCountdown();
    return Plugin_Continue;
}

void ShowCountdown()
{
    SetHudTextParams(-1.0, 0.30, 1.1, 255, 215, 0, 255, 0, 0.0, 0.0, 0.0);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            ShowSyncHudText(i, g_hHud, "A wave começa em %d s\nCompre seus upgrades!", g_iCountdown);
        }
    }
}

// Between waves, RED is reminded that the wave starts with !iniciar (the ready button is off).
public Action Timer_StartHint(Handle timer)
{
    if (g_CurrentMode != Mode_MvM || g_iCountdown > 0 || GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        return Plugin_Continue;
    }
    SetHudTextParams(-1.0, 0.30, 11.5, 120, 255, 120, 255, 0, 0.0, 0.3, 0.3);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2)
        {
            ShowSyncHudText(i, g_hHud, "Quando todos estiverem prontos,\ndigite !iniciar no chat para começar a wave");
        }
    }
    return Plugin_Continue;
}

// Readies every human on RED, which is what starts an MvM wave.
void ReadyRed()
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

    if (!ShowVote(vote, g_cvVoteTime.IntValue))
    {
        vote.Close();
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
        ReplyToCommand(client, "Só dentro do jogo.");
        return Plugin_Handled;
    }

    Menu menu = new Menu(Handler_Commands);
    menu.SetTitle("RedeEternalBR (%s)", g_sModeTitles[g_CurrentMode]);
    menu.AddItem("sm_items", "Montar seu loadout de armas e cosméticos (!itens)");
    menu.AddItem("sm_mm", "Escolher um modelo de personagem (!modelos)");
    if (g_CurrentMode == Mode_MvM)
    {
        menu.AddItem("sm_start", "Começar a wave (!iniciar)");
    }
    if (g_CurrentMode == Mode_Vanilla)
    {
        menu.AddItem("sm_scramble", "Votar para embaralhar os times (!embaralhar)");
    }
    menu.AddItem("sm_mode", "Votar para trocar de modo: Vanilla, MvM ou VSH (!modo)");
    menu.AddItem("sm_rtv", "Votar para trocar de mapa (!rtv ou !mudarmapa)");
    menu.AddItem("sm_nominate", "Indicar um mapa para a próxima votação (!indicar)");
    menu.AddItem("info", "Próximo mapa e tempo restante (!proximomapa, !tempo)");
    menu.AddItem("sm_motd", "Boas-vindas e regras (!regras)");
    menu.AddItem("sm_launcher", "Baixar o launcher Eternal (!eternal)");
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
        MC_PrintToChat(client, TAG ... "Mapa: {skyblue}%s{default}, faltam {orange}%d:%02d{default}. Próximo: {skyblue}%s", map, left / 60, left % 60, next);
    }
    else
    {
        MC_PrintToChat(client, TAG ... "Mapa: {skyblue}%s{default}. Próximo: {skyblue}%s", map, next);
    }
}

// Eyelander and friends: a robot taken by the head in MvM always gives a head. If the game
// already counted it, nothing changes; if it didn't, the head, the glow, the speed and the
// 15 HP that come with it are added here.
#define CUSTOM_DECAPITATION 20

public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
    if (g_CurrentMode != Mode_MvM || event.GetInt("custom") != CUSTOM_DECAPITATION || event.GetInt("health") > 0)
    {
        return;
    }
    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    int victim = GetClientOfUserId(event.GetInt("userid"));
    if (attacker > 0 && victim > 0 && attacker != victim && IsFakeClient(victim) && !IsFakeClient(attacker))
    {
        g_iHeadsBefore[attacker] = GetEntProp(attacker, Prop_Send, "m_iDecapitations");
    }
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    if (g_CurrentMode == Mode_VSH)
    {
        CreateTimer(1.0, Timer_VshCheckHumans, _, TIMER_FLAG_NO_MAPCHANGE);
    }
    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    if (attacker > 0 && g_iHeadsBefore[attacker] != -1)
    {
        RequestFrame(Frame_CheckHead, GetClientUserId(attacker));
    }
}

public void Frame_CheckHead(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0)
    {
        return;
    }
    int before = g_iHeadsBefore[client];
    g_iHeadsBefore[client] = -1;
    if (before == -1 || !IsPlayerAlive(client) || GetEntProp(client, Prop_Send, "m_iDecapitations") != before)
    {
        return;
    }
    SetEntProp(client, Prop_Send, "m_iDecapitations", before + 1);
    TF2_AddCondition(client, TFCond_DemoBuff, TFCondDuration_Infinite);
    int health = GetClientHealth(client) + 15;
    int max = TF2Util_GetEntityMaxHealth(client);
    SetEntityHealth(client, health > max ? max : health);
    TF2Util_UpdatePlayerSpeed(client);
}

public void OnClientDisconnect(int client)
{
    g_iHeadsBefore[client] = -1;
}

// !scramble: vanilla only. MvM has one human team and VSH picks the boss itself.
public Action Cmd_Scramble(int client, int args)
{
    if (g_CurrentMode != Mode_Vanilla)
    {
        MC_ReplyToCommand(client, TAG ... "O {gold}!scramble{default} só funciona no modo Vanilla.");
        return Plugin_Handled;
    }
    if (!g_bNativeVotes || client == 0)
    {
        MC_ReplyToCommand(client, TAG ... "Votação indisponível agora.");
        return Plugin_Handled;
    }
    float wait = g_fLastScramble + g_cvScrambleCooldown.FloatValue - GetEngineTime();
    if (wait > 0.0)
    {
        MC_ReplyToCommand(client, TAG ... "Os times já foram votados há pouco. Tente de novo em {gold}%d s{default}.", RoundToCeil(wait));
        return Plugin_Handled;
    }
    if (NativeVotes_IsVoteInProgress() || NativeVotes_CheckVoteDelay() > 0)
    {
        MC_ReplyToCommand(client, TAG ... "Já tem uma votação rolando. Espere ela acabar.");
        return Plugin_Handled;
    }

    NativeVote vote = new NativeVote(Handler_ScrambleVote, NativeVotesType_ScrambleNow);
    vote.Initiator = client;
    if (!ShowVote(vote, 20))
    {
        vote.Close();
        MC_ReplyToCommand(client, TAG ... "Não deu para abrir a votação agora.");
        return Plugin_Handled;
    }
    g_fLastScramble = GetEngineTime();
    MC_PrintToChatAll(TAG ... "{lightgreen}%N{default} quer embaralhar os times: votem ({limegreen}F1 sim{default}, {red}F2 não{default}).", client);
    return Plugin_Handled;
}

public int Handler_ScrambleVote(NativeVote vote, MenuAction action, int param1, int param2)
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
            if (param1 == NATIVEVOTES_VOTE_YES && yes > no && g_CurrentMode == Mode_Vanilla)
            {
                vote.DisplayPass();
                MC_PrintToChatAll(TAG ... "Times embaralhados! A rodada recomeça.");
                ServerCommand("mp_scrambleteams");
            }
            else
            {
                vote.DisplayFail(NativeVotesFail_Loses);
                MC_PrintToChatAll(TAG ... "Os times continuam como estão.");
            }
        }
    }
    return 0;
}

// Call Vote kick: nobody gets to vote an admin out.
public Action Listener_CallVote(int client, const char[] command, int args)
{
    if (client == 0 || args < 2)
    {
        return Plugin_Continue;
    }
    char issue[16], arg[64];
    GetCmdArg(1, issue, sizeof(issue));
    if (!StrEqual(issue, "kick", false))
    {
        return Plugin_Continue;
    }
    GetCmdArg(2, arg, sizeof(arg));
    // "<userid> <reason>"
    int space = FindCharInString(arg, ' ');
    if (space != -1)
    {
        arg[space] = '\0';
    }
    int target = GetClientOfUserId(StringToInt(arg));
    if (target > 0 && !IsFakeClient(target) && (GetUserFlagBits(target) & (ADMFLAG_ROOT | ADMFLAG_GENERIC | ADMFLAG_KICK)))
    {
        MC_PrintToChat(client, TAG ... "Não dá para votar o kick de um {gold}admin{default}.");
        return Plugin_Handled;
    }
    return Plugin_Continue;
}

public Action Cmd_Alias(int client, int args)
{
    if (client == 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }
    char name[32], target[32], rest[128];
    GetCmdArg(0, name, sizeof(name));
    if (!g_Aliases.GetString(name, target, sizeof(target)))
    {
        return Plugin_Handled;
    }
    if (!CommandExists(target))
    {
        // The VSH commands only exist while VSH is running.
        MC_ReplyToCommand(client, TAG ... "Esse comando não está disponível no modo {gold}%s{default}.", g_sModeTitles[g_CurrentMode]);
        return Plugin_Handled;
    }
    GetCmdArgString(rest, sizeof(rest));
    FakeClientCommandEx(client, "%s %s", target, rest);
    return Plugin_Handled;
}

public Action Cmd_NextMap(int client, int args)
{
    char map[PLATFORM_MAX_PATH];
    if (GetNextMap(map, sizeof(map)))
    {
        GetMapDisplayName(map, map, sizeof(map));
        MC_ReplyToCommand(client, TAG ... "Próximo mapa: {lightgreen}%s{default}.", map);
    }
    else
    {
        MC_ReplyToCommand(client, TAG ... "O próximo mapa ainda vai ser votado.");
    }
    return Plugin_Handled;
}

public Action Cmd_TimeLeft(int client, int args)
{
    int left;
    if (!GetMapTimeLeft(left) || left < 0)
    {
        MC_ReplyToCommand(client, TAG ... "Este mapa não tem limite de tempo.");
    }
    else
    {
        MC_ReplyToCommand(client, TAG ... "Faltam {lightgreen}%d:%02d{default} para trocar de mapa.", left / 60, left % 60);
    }
    return Plugin_Handled;
}

// VSH is arena: whoever joins mid-round waits dead for the next one. When people finish
// downloading and the round running is bots only, start it over so they get to play.
public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (g_CurrentMode != Mode_VSH || client == 0 || IsFakeClient(client) || event.GetBool("disconnect") || event.GetInt("team") < 2)
    {
        return;
    }
    CreateTimer(2.0, Timer_VshCheckRestart, _, TIMER_FLAG_NO_MAPCHANGE);
}

// In VSH a bot engineer waits for a spot to build that the arena doesn't have, and bot snipers
// and spies hide at spawn. RED bots that spawn as one of those fight as another class.
public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (g_CurrentMode != Mode_VSH || client == 0 || !IsFakeClient(client) || GetClientTeam(client) != view_as<int>(TFTeam_Red))
    {
        return;
    }
    TFClassType cls = TF2_GetPlayerClass(client);
    if (cls == TFClass_Engineer || cls == TFClass_Sniper || cls == TFClass_Spy)
    {
        RequestFrame(Frame_VshBotClass, GetClientUserId(client));
    }
}

public void Frame_VshBotClass(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsPlayerAlive(client) || GetClientTeam(client) != view_as<int>(TFTeam_Red))
    {
        return;
    }
    static const TFClassType fighters[] = { TFClass_Scout, TFClass_Soldier, TFClass_Pyro, TFClass_DemoMan, TFClass_Heavy };
    TF2_SetPlayerClass(client, fighters[GetRandomInt(0, sizeof(fighters) - 1)], _, true);
    TF2_RegeneratePlayer(client);
}

// Some VSH maps had their nav built with the spawn doors shut, so bots can't path out of spawn.
// A RED bot that hasn't moved for a while, away from everyone, goes to where a teammate stood
// two seconds ago (a real player if there is one). Works the same on every map.
public Action Timer_VshStuckBots(Handle timer)
{
    if (g_CurrentMode != Mode_VSH)
    {
        return Plugin_Continue;
    }
    bool running = GameRules_GetRoundState() == RoundState_RoundRunning;
    float now = GetEngineTime();
    float prev[MAXPLAYERS + 1][3];
    float pos[3];
    for (int i = 1; i <= MaxClients; i++)
    {
        prev[i] = g_vBotPos[i];
        if (!IsClientInGame(i) || !IsPlayerAlive(i) || GetClientTeam(i) != view_as<int>(TFTeam_Red))
        {
            g_fBotStillSince[i] = now;
            continue;
        }
        GetClientAbsOrigin(i, pos);
        if (!running || GetVectorDistance(pos, g_vBotPos[i]) > 64.0)
        {
            g_fBotStillSince[i] = now;
        }
        g_vBotPos[i] = pos;
    }
    if (!running)
    {
        return Plugin_Continue;
    }

    for (int bot = 1; bot <= MaxClients; bot++)
    {
        if (!IsClientInGame(bot) || !IsFakeClient(bot) || !IsPlayerAlive(bot) || GetClientTeam(bot) != view_as<int>(TFTeam_Red)
            || now - g_fBotStillSince[bot] < 12.0)
        {
            continue;
        }
        int best = 0;
        bool bestHuman = false;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (i == bot || !IsClientInGame(i) || !IsPlayerAlive(i) || GetClientTeam(i) != view_as<int>(TFTeam_Red)
                || now - g_fBotStillSince[i] < 0.5 || GetVectorDistance(g_vBotPos[bot], prev[i]) < 400.0)
            {
                continue;   // only teammates that are moving and away from the stuck bot
            }
            if (now - g_fBotStillSince[i] >= 12.0)
            {
                continue;
            }
            bool human = !IsFakeClient(i);
            if (best == 0 || (human && !bestHuman))
            {
                best = i;
                bestHuman = human;
            }
        }
        if (best == 0)
        {
            continue;
        }
        float dest[3];
        dest = prev[best];
        dest[2] += 8.0;
        float zero[3];
        TeleportEntity(bot, dest, NULL_VECTOR, zero);
        g_vBotPos[bot] = dest;
        g_fBotStillSince[bot] = now;
    }
    return Plugin_Continue;
}

// Bots only fill the round: once every real player is dead, the bots left in RED go too and
// the boss takes the round instead of a bots-only match nobody is watching.
public Action Timer_VshCheckHumans(Handle timer)
{
    RoundState state = GameRules_GetRoundState();
    if (g_CurrentMode != Mode_VSH || (state != RoundState_RoundRunning && state != RoundState_Stalemate))
    {
        return Plugin_Stop;
    }
    int humans = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || GetClientTeam(i) < 2 || IsPunished(i))
        {
            continue;
        }
        if (IsPlayerAlive(i))
        {
            return Plugin_Stop;
        }
        humans++;
    }
    if (humans == 0)
    {
        return Plugin_Stop;   // nobody real on a team: let the bots play it out
    }
    int slain = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        // frogs are immortal and would hold the round forever
        if (IsClientInGame(i) && IsPlayerAlive(i) && GetClientTeam(i) == view_as<int>(TFTeam_Red) && (IsFakeClient(i) || IsPunished(i)))
        {
            ForcePlayerSuicide(i);
            slain++;
        }
    }
    if (slain > 0)
    {
        MC_PrintToChatAll(TAG ... "Todos os jogadores de verdade caíram, a rodada acabou.");
    }
    return Plugin_Stop;
}

public Action Timer_VshCheckRestart(Handle timer)
{
    if (g_CurrentMode != Mode_VSH || GetEngineTime() - g_fLastVshRestart < 30.0)
    {
        return Plugin_Stop;
    }
    RoundState state = GameRules_GetRoundState();
    if (state != RoundState_RoundRunning && state != RoundState_Stalemate)
    {
        return Plugin_Stop;
    }

    int waiting = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || GetClientTeam(i) < 2 || IsPunished(i))
        {
            continue;
        }
        if (IsPlayerAlive(i))
        {
            return Plugin_Stop;   // someone real is already playing this round
        }
        waiting++;
    }
    if (waiting == 0)
    {
        return Plugin_Stop;
    }

    g_fLastVshRestart = GetEngineTime();
    MC_PrintToChatAll(TAG ... "Chegou gente de verdade! A rodada só tinha bots e vai {gold}recomeçar{default} em 3 s.");
    ServerCommand("mp_restartgame 3");
    return Plugin_Stop;
}

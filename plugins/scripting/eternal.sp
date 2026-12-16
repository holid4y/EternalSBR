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
    Mode_VSH,
    Mode_Medieval,
    Mode_ZI
}
#define MODES 5

static const char g_sModeNames[][] = { "vanilla", "mvm", "vsh", "medieval", "zi" };
static const char g_sModeTitles[][] = { "Vanilla", "Mann vs. Machine", "Versus Saxton Hale", "Medieval", "Zombie Infection" };
StringMap g_MedievalMaps;   // medieval maps have no prefix of their own: they're whatever its list says

#define TAG "{gold}[RedeEternalBR]{default} "

ConVar g_cvCycle[MODES];
ConVar g_cvVoteTime;
ConVar g_cvVoteCooldown;
ConVar g_cvBotQuota;
ConVar g_cvMvMBots;
ConVar g_cvBotsOff;
int g_iVshQuota = -1;   // mode_vsh.cfg's tf_bot_quota, put back when people leave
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
bool g_bBotPosValid[MAXPLAYERS + 1];
bool g_bGod[MAXPLAYERS + 1];   // !imortal (no damage, endless ammo), kept across deaths until turned off
static const char g_sAliases[][][] = {
    { "sm_mudarmapa",   "sm_rtv" },
    { "sm_trocarmapa",  "sm_rtv" },
    { "sm_indicar",     "sm_nominate" },
    { "sm_nomear",      "sm_nominate" },
    { "sm_equipamento", "sm_loadout" },
    { "sm_equipados",   "sm_loadout" },
    { "sm_modelo",      "sm_mm" },
    { "sm_chefe",       "hale" },
    { "sm_boss",        "hale" },
    { "sm_saxton",      "hale" },
    { "sm_fila",        "hale_next" },
    { "sm_next",        "hale_next" }
};
float g_fLastScramble = -9999.0;
int g_iMapVoteTries = 0;
float g_fBotsSettleUntil = 0.0;   // after a bot is added or kicked, wait before counting again
bool g_bDefender[MAXPLAYERS + 1];   // a bot we put on RED in MvM
TFClassType g_ZiClass[MAXPLAYERS + 1];     // Zombie Infection: what each bot plays in this life
ConVar g_cvInvaders;                // tf_mvm_max_invaders: robots the game keeps ready for the wave
int g_iInvaders = -1;               // what we last set it to
int g_iInvadersBase = 22;           // what the mission wants
float g_fNextRefill = 0.0;
int g_iHeadsBefore[MAXPLAYERS + 1] = { -1, ... };   // Eyelander heads before a killing swing on a robot
int g_iCountdown = 0;             // seconds left before !start readies RED
Handle g_hHud = null;
ConVar g_cvStartCountdown;
bool g_bStarting = false;          // !start is readying everyone, let those through

public Plugin myinfo =
{
    name        = "RedeEternalBR",
    author      = "holid4y",
    description = "Vanilla/MvM/VSH/Medieval/ZI modes, mode and map votes, MvM start and the !commands menu",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/holid4y/EternalSBR"
};

bool g_bLateLoad;   // reloaded in the middle of a map

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;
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
    g_cvCycle[Mode_Medieval] = CreateConVar("eternal_cycle_medieval", "cfg/mapcycle_medieval.txt", "Map list of the medieval mode (these maps are always medieval).");
    g_cvCycle[Mode_ZI]      = CreateConVar("eternal_cycle_zi", "cfg/mapcycle_zi.txt", "Map list used when switching to Zombie Infection.");
    LoadMedievalMaps();
    g_cvVoteTime            = CreateConVar("eternal_mode_vote_time", "20", "How long the mode vote stays open, in seconds.", _, true, 10.0, true, 60.0);
    g_cvVoteCooldown        = CreateConVar("eternal_mode_vote_cooldown", "300", "Seconds between two mode votes.", _, true, 0.0);
    g_cvLauncherUrl         = CreateConVar("eternal_launcher_url", "https://www.redeeternal.com.br/launcher/", "Page !launcher opens.");
    g_cvStartCountdown      = CreateConVar("eternal_start_countdown", "15", "Segundos de contagem na tela quando metade do RED está pronta, antes da contagem do próprio jogo.", _, true, 0.0, true, 60.0);
    g_hHud = CreateHudSynchronizer();
    HookEvent("player_hurt", Event_PlayerHurt);
    HookEvent("player_death", Event_PlayerDeath);
    HookEvent("player_team", Event_PlayerTeam);
    HookEvent("player_spawn", Event_PlayerSpawn);
    HookEvent("player_spawn", Event_ZiSpawn, EventHookMode_Pre);
    HookEvent("teamplay_round_start", Event_ZiRoundStart);
    CreateTimer(2.0, Timer_VshStuckBots, _, TIMER_REPEAT);
    CreateTimer(30.0, Timer_AutoVote, _, TIMER_REPEAT);
    CreateTimer(12.0, Timer_StartHint, _, TIMER_REPEAT);
    g_cvScrambleCooldown    = CreateConVar("eternal_scramble_cooldown", "300", "Segundos entre duas votações de !scramble.", _, true, 0.0);
    g_cvAutoVote            = CreateConVar("eternal_mode_autovote", "1800", "A cada quantos segundos perguntar se trocam de modo ou continuam (0 = nunca).", _, true, 0.0);
    g_cvMvMBots             = CreateConVar("eternal_mvm_bots", "6", "In MvM, bots join RED until the team has this many players (0 = no bots). Only while a person is on the server.", _, true, 0.0, true, 6.0);
    g_cvBotsOff             = CreateConVar("eternal_bots_off_at", "4", "MvM and VSH: with this many people playing (on RED in MvM), the helper bots leave (0 = never).", _, true, 0.0, true, 32.0);
    AutoExecConfig(true, "eternal");

    g_cvBotQuota = FindConVar("tf_bot_quota");
    g_cvInvaders = FindConVar("tf_mvm_max_invaders");

    RegConsoleCmd("sm_mode", Cmd_Mode, "Abre uma votação para trocar de modo.");
    RegConsoleCmd("sm_modo", Cmd_Mode, "Abre uma votação para trocar de modo.");
    RegAdminCmd("sm_imortal", Cmd_God, ADMFLAG_CHEATS, "sm_imortal [alvo]: imortal, munição infinita, crit e dinheiro infinito no MvM, liga ou desliga.");
    RegAdminCmd("sm_god", Cmd_God, ADMFLAG_CHEATS, "sm_god [alvo]: imortal, munição infinita, crit e dinheiro infinito no MvM, liga ou desliga.");
    RegAdminCmd("sm_setmode", Cmd_SetMode, ADMFLAG_CHANGEMAP, "sm_setmode <vanilla|mvm|vsh|medieval|zi> [mapa]: troca de modo na hora.");
    RegConsoleCmd("sm_commands", Cmd_Commands, "Mostra o que dá para fazer no servidor.");
    RegConsoleCmd("sm_comandos", Cmd_Commands, "Mostra o que dá para fazer no servidor.");
    RegConsoleCmd("sm_eternal_mode", Cmd_PrintMode, "Mostra o modo atual.");
    RegConsoleCmd("sm_launcher", Cmd_Launcher, "Abre a página do launcher Eternal.");
    RegConsoleCmd("sm_motd", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_regras", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_rules", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_start", Cmd_Start, "MvM: fica pronto (igual ao F4).");
    RegConsoleCmd("sm_iniciar", Cmd_Start, "MvM: fica pronto (igual ao F4).");
    RegConsoleCmd("sm_scramble", Cmd_Scramble, "Vanilla: vota para embaralhar os times.");
    RegConsoleCmd("sm_embaralhar", Cmd_Scramble, "Vanilla: vota para embaralhar os times.");
    RegConsoleCmd("sm_misturar", Cmd_Scramble, "Vanilla: vota para embaralhar os times.");
    RegConsoleCmd("sm_comecar", Cmd_Start, "MvM: fica pronto (igual ao F4).");
    RegConsoleCmd("sm_ajuda", Cmd_Commands, "Mostra o que dá para fazer no servidor.");
    RegConsoleCmd("sm_boasvindas", Cmd_Motd, "Mostra a página de boas-vindas de novo.");
    RegConsoleCmd("sm_eternal", Cmd_Launcher, "Abre a página do launcher Eternal.");
    RegConsoleCmd("sm_proximomapa", Cmd_NextMap, "Mostra o próximo mapa.");
    RegConsoleCmd("sm_tempo", Cmd_TimeLeft, "Mostra quanto falta para trocar de mapa.");
    RegAdminCmd("sm_definirmodo", Cmd_SetMode, ADMFLAG_CHANGEMAP, "sm_definirmodo <vanilla|mvm|vsh|medieval|zi> [mapa]");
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
            for (int i = 1; i <= MaxClients; i++)
            {
                g_bDefender[i] = IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2;
            }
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
    // Zombie Infection runs from the maps' own VScript.
    if (StrContains(display, "zi_", false) == 0)
    {
        return Mode_ZI;
    }
    int dummy;
    if (g_MedievalMaps != null && g_MedievalMaps.GetValue(display, dummy))
    {
        return Mode_Medieval;
    }
    return Mode_Vanilla;
}

void LoadMedievalMaps()
{
    delete g_MedievalMaps;
    g_MedievalMaps = new StringMap();
    char path[PLATFORM_MAX_PATH], line[PLATFORM_MAX_PATH];
    g_cvCycle[Mode_Medieval].GetString(path, sizeof(path));
    File file = OpenFile(path, "r", true);
    if (file == null)
    {
        return;
    }
    while (file.ReadLine(line, sizeof(line)))
    {
        int comment = StrContains(line, "//");
        if (comment != -1)
        {
            line[comment] = '\0';
        }
        TrimString(line);
        if (line[0] != '\0')
        {
            g_MedievalMaps.SetValue(line, 1);
        }
    }
    delete file;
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
    LoadMedievalMaps();
    AddMissionDownloads();
    g_iCountdown = 0;
    g_fBotsSettleUntil = 0.0;
    g_fNextRefill = 0.0;
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    g_CurrentMode = ModeOfMap(map);
    g_sPendingMap[0] = '\0';
    SetMapcycle();
}

// tf_medieval is only read when a map loads: it has to be right before the change, or a zombie
// map after a medieval one plays with melee and bows (and the bots stand there unarmed).
void PrepareMedieval(const char[] map)
{
    FindConVar("tf_medieval").SetBool(ModeOfMap(map) == Mode_Medieval);
}

public void OnMapEnd()
{
    char next[PLATFORM_MAX_PATH];
    if (GetNextMap(next, sizeof(next)))
        PrepareMedieval(next);
}

// changelevel from the console skips all of the above: the map is loaded again, this time right
public Action Timer_FixMedieval(Handle timer)
{
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    PrepareMedieval(map);
    ForceChangeLevel(map, "tf_medieval did not match the mode");
    return Plugin_Stop;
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
    // server.cfg already ran; the mode cfg goes on top of it, except on a mid-map reload.
    if (g_bLateLoad)
    {
        g_bLateLoad = false;
        LogMessage("Mode: %s (reloaded mid-map, mode cfg left as it was)", g_sModeNames[g_CurrentMode]);
    }
    else
    {
        ServerCommand("exec eternal/mode_%s.cfg", g_sModeNames[g_CurrentMode]);
        LogMessage("Mode: %s", g_sModeNames[g_CurrentMode]);
    }
    static char s_sFixedMap[PLATFORM_MAX_PATH];   // once per map, never a reload loop
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    if (view_as<bool>(GameRules_GetProp("m_bPlayingMedieval")) == (g_CurrentMode == Mode_Medieval))
    {
        s_sFixedMap[0] = '\0';
    }
    else if (!StrEqual(map, s_sFixedMap))
    {
        strcopy(s_sFixedMap, sizeof(s_sFixedMap), map);
        LogMessage("Medieval rules don't match the mode, reloading the map");
        CreateTimer(1.0, Timer_FixMedieval, _, TIMER_FLAG_NO_MAPCHANGE);
    }

    if (g_CurrentMode == Mode_Vanilla)
    {
        CreateTimer(5.0, Timer_FirstBot, _, TIMER_FLAG_NO_MAPCHANGE);
    }
    else if (g_CurrentMode == Mode_MvM)
    {
        CreateTimer(3.0, Timer_MvMBots, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }
    else if (g_CurrentMode == Mode_VSH)
    {
        g_iVshQuota = -1;
        CreateTimer(5.0, Timer_VshBots, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }
}

// VSH: bots fill the teams only while few people play. The quota changes between rounds only,
// so the boss's health is worked out from the players that are really in the round.
public Action Timer_VshBots(Handle timer)
{
    if (g_CurrentMode != Mode_VSH || g_cvBotQuota == null)
    {
        return Plugin_Stop;
    }
    if (g_iVshQuota < 0)
    {
        g_iVshQuota = g_cvBotQuota.IntValue;   // the mode cfg has run by now
    }
    RoundState state = GameRules_GetRoundState();
    if (state == RoundState_RoundRunning || state == RoundState_Stalemate)
    {
        return Plugin_Continue;
    }
    int people = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) > 1)
        {
            people++;
        }
    }
    int want = (g_cvBotsOff.IntValue > 0 && people >= g_cvBotsOff.IntValue) ? 0 : g_iVshQuota;
    if (g_cvBotQuota.IntValue != want)
    {
        g_cvBotQuota.IntValue = want;
    }
    return Plugin_Continue;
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
    bool between = GameRules_GetRoundState() == RoundState_BetweenRounds;
    KeepRobotsReady(between);
    if (GetGameTime() < g_fBotsSettleUntil)
    {
        return Plugin_Continue;
    }

    int people = 0, redPeople = 0, redBots = 0, kickable = 0, spare = 0;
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
                // A dead bot whose class the team already has enough of makes room for one it needs.
                if (spare == 0 && !IsPlayerAlive(i) && RedClassCount(TF2_GetPlayerClass(i)) > MvMClassCap(TF2_GetPlayerClass(i)))
                {
                    spare = i;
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
        if (g_cvBotsOff.IntValue > 0 && redPeople >= g_cvBotsOff.IntValue)
        {
            want = 0;
        }
    }

    if (redBots < want)
    {
        char cls[16];
        MvMNeededClass(cls, sizeof(cls));
        // without noquota the game raises tf_bot_quota for each bot and starts filling the teams itself
        ServerCommand("tf_bot_add 1 %s red noquota", cls);
        g_fBotsSettleUntil = GetGameTime() + (between ? 2.5 : 6.0);
    }
    else if (between && redBots == want && SwapRepeatedClass())
    {
        g_fBotsSettleUntil = GetGameTime() + 2.5;
    }
    else if (spare != 0 && redBots <= want)
    {
        KickClient(spare, "Trocando de classe");
        g_fBotsSettleUntil = GetGameTime() + 6.0;
    }
    else if (redBots > want && kickable != 0)
    {
        KickClient(kickable, "Abrindo vaga");
        g_fBotsSettleUntil = GetGameTime() + 6.0;
    }
    return Plugin_Continue;
}

// Robots for the wave come from bots waiting as spectators, and they share the 32 slots with everyone.
void KeepRobotsReady(bool between)
{
    int others = 0, robots = 0, used = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i))
        {
            continue;
        }
        used++;
        if (!IsFakeClient(i))
        {
            if (!IsClientInGame(i) || GetClientTeam(i) != 2)
            {
                others++;
            }
        }
        else if (IsClientInGame(i) && !IsClientSourceTV(i) && GetClientTeam(i) != 2)
        {
            if (g_bDefender[i])
            {
                // The game takes RED's bots out when a wave is lost, and they'd sit on a slot for good.
                KickClient(i, "Fim da wave");
                used--;
            }
            else
            {
                robots++;
            }
        }
    }
    if (g_cvInvaders == null || used == robots)
    {
        return;
    }
    if (g_cvInvaders.IntValue != g_iInvaders)
    {
        g_iInvadersBase = g_cvInvaders.IntValue;
    }

    // RED's 6, the people on BLU and one slot for whoever joins next come first.
    int maxRoom = MaxClients - 6 - others - 1;
    if (maxRoom < 1)
    {
        maxRoom = 1;
    }
    int want = maxRoom < g_iInvadersBase ? maxRoom : g_iInvadersBase;
    if (want < 8 && 8 <= maxRoom)
    {
        want = 8;
    }
    bool missing = robots < (between ? want : want / 2) && used + want - robots <= MaxClients;
    bool full = used >= MaxClients && want < g_cvInvaders.IntValue;
    if ((missing || full || (between && want != g_cvInvaders.IntValue)) && GetGameTime() >= g_fNextRefill)
    {
        // sigsegv fills the pool up, or trims it, whenever this changes
        g_fNextRefill = GetGameTime() + 10.0;
        if (g_cvInvaders.IntValue == want)
        {
            g_cvInvaders.IntValue = want - 1;
        }
        g_cvInvaders.IntValue = want;
    }
    g_iInvaders = g_cvInvaders.IntValue;
}

// RED in MvM: one of each role first, at most one medic, engineer and sniper, no spy.
static const char g_sMvMClassName[][] = { "", "scout", "sniper", "soldier", "demoman", "medic", "heavyweapons", "pyro", "spy", "engineer" };
static const TFClassType g_MvMOrder[] = { TFClass_Heavy, TFClass_Medic, TFClass_Soldier, TFClass_Engineer, TFClass_DemoMan, TFClass_Pyro, TFClass_Scout, TFClass_Sniper };

int MvMClassCap(TFClassType cls)
{
    switch (cls)
    {
        case TFClass_Medic, TFClass_Engineer, TFClass_Sniper, TFClass_Scout: return 1;
        case TFClass_Spy: return 0;
    }
    return 2;
}

int RedClassCount(TFClassType cls)
{
    int n = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 2 && TF2_GetPlayerClass(i) == cls)
        {
            n++;
        }
    }
    return n;
}

// Between waves, a bot that repeats a class becomes one the team doesn't have.
bool SwapRepeatedClass()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != 2 || RedClassCount(TF2_GetPlayerClass(i)) < 2)
        {
            continue;
        }
        for (int k = 0; k < sizeof(g_MvMOrder); k++)
        {
            if (RedClassCount(g_MvMOrder[k]) == 0)
            {
                TF2_SetPlayerClass(i, g_MvMOrder[k]);
                TF2_RespawnPlayer(i);
                return true;
            }
        }
    }
    return false;
}

void MvMNeededClass(char[] name, int len)
{
    for (int pass = 1; pass <= 2; pass++)
    {
        for (int k = 0; k < sizeof(g_MvMOrder); k++)
        {
            TFClassType cls = g_MvMOrder[k];
            int n = RedClassCount(cls);
            if (pass == 1 ? n == 0 : n < MvMClassCap(cls))
            {
                strcopy(name, len, g_sMvMClassName[cls]);
                return;
            }
        }
    }
    strcopy(name, len, "soldier");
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
        PrepareMedieval(g_sPendingMap);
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

    if (!ShowVote(vote, g_cvVoteTime.IntValue))
    {
        vote.Close();
        return false;
    }
    if (initiator > 0)
    {
        g_fLastModeVote = GetEngineTime();
    }
    g_iNextAutoVote = GetTime() + g_cvAutoVote.IntValue;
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
        MC_PrintToChatAll(TAG ... "Votação de modo: {limegreen}F1{default} continua, as outras teclas trocam.");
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
            MC_PrintToChatAll(TAG ... "Próximo modo: {limegreen}%s{default}. Agora o mapa.", g_sModeTitles[g_PendingMode]);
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

    // Give the mode vote's result a few seconds on screen, then show the maps. Only another
    // vote still open holds it back (the vote delay is for players calling votes, not this).
    if (++g_iMapVoteTries < 4 || NativeVotes_IsVoteInProgress())
    {
        if (g_iMapVoteTries < 90)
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
        if (g_iMapVoteTries < 30)
        {
            return Plugin_Continue;   // try again next second
        }
        LogError("Map vote for %s would not open, picking %s", g_sModeTitles[g_PendingMode], g_sPendingMap);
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
        ReplyToCommand(client, "Uso: sm_setmode <vanilla|mvm|vsh|medieval|zi> [mapa]   (agora: %s)", g_sModeNames[g_CurrentMode]);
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
        ReplyToCommand(client, "Modo \"%s\" não existe. Use vanilla, mvm, vsh, medieval ou zi.", arg);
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

// MvM starts on F4 like the game does, but more than half of RED ready is enough: someone still
// downloading or away doesn't hold everyone up. With everyone ready the game starts on its own.
public Action Listener_Ready(int client, const char[] command, int argc)
{
    if (g_CurrentMode != Mode_MvM || g_bStarting || client == 0 || IsFakeClient(client))
    {
        return Plugin_Continue;
    }
    RequestFrame(Frame_CheckReady);
    return Plugin_Continue;
}

bool IsReady(int client)
{
    static int known = 0;   // 1 = the netprop exists, -1 = it doesn't
    if (known == 0)
    {
        known = FindSendPropInfo("CTFGameRulesProxy", "m_bPlayerReady") > 0 ? 1 : -1;
    }
    return known == 1 && GameRules_GetProp("m_bPlayerReady", _, client) != 0;
}

void CountReady(int &ready, int &total)
{
    ready = 0;
    total = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2 && !IsPunished(i))
        {
            total++;
            if (IsReady(i))
            {
                ready++;
            }
        }
    }
}

public void Frame_CheckReady()
{
    if (g_CurrentMode != Mode_MvM || g_iCountdown > 0 || GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        return;
    }
    int ready, total;
    CountReady(ready, total);
    if (total > 1 && ready < total && ready * 2 > total)
    {
        MC_PrintToChatAll(TAG ... "{limegreen}%d de %d{default} prontos, a wave vai começar.", ready, total);
        StartWave();
    }
}

// !iniciar does what F4 does.
public Action Cmd_Start(int client, int args)
{
    if (g_CurrentMode != Mode_MvM)
    {
        MC_ReplyToCommand(client, TAG ... "Isso é só para o Mann vs. Machine.");
        return Plugin_Handled;
    }
    if (client == 0)
    {
        StartWave();
        return Plugin_Handled;
    }
    if (GetClientTeam(client) != 2)
    {
        MC_ReplyToCommand(client, TAG ... "Entre no {red}RED{default} primeiro.");
        return Plugin_Handled;
    }
    if (GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        MC_ReplyToCommand(client, TAG ... "A wave já começou.");
        return Plugin_Handled;
    }
    FakeClientCommand(client, "tournament_player_readystate %d", IsReady(client) ? 0 : 1);
    return Plugin_Handled;
}

// A countdown on everyone's screen, then RED is readied (and the game counts down too).
void StartWave()
{
    if (g_iCountdown > 0)
    {
        return;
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
            ShowSyncHudText(i, g_hHud, "Wave em %d s", g_iCountdown);
        }
    }
}

// Between waves, whoever on RED isn't ready yet gets a reminder.
public Action Timer_StartHint(Handle timer)
{
    if (g_CurrentMode != Mode_MvM || g_iCountdown > 0 || GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        return Plugin_Continue;
    }
    SetHudTextParams(-1.0, 0.30, 11.5, 120, 255, 120, 255, 0, 0.0, 0.3, 0.3);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2 && !IsReady(i))
        {
            ShowSyncHudText(i, g_hHud, "F4 quando estiver pronto");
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

    if (ModeOfMap(voteArgument) != g_CurrentMode)
    {
        MC_PrintToChat(client, TAG ... "Esse mapa é de outro modo; use {lightgreen}!modo{default} para trocar.");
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
    menu.AddItem("sm_mm", "Escolher um modelo de personagem (!modelo)");
    if (g_CurrentMode == Mode_MvM)
    {
        menu.AddItem("sm_start", "Ficar pronto (F4 ou !iniciar)");
        menu.AddItem("sm_robo", "Jogar como robô no BLU (!robo)");
    }
    if (g_CurrentMode == Mode_VSH)
    {
        menu.AddItem("hale", "Menu do Saxton Hale: chefes, classes e fila (!chefe)");
    }
    if (g_CurrentMode == Mode_Vanilla)
    {
        menu.AddItem("sm_scramble", "Votar para embaralhar os times (!embaralhar)");
    }
    menu.AddItem("sm_mode", "Votar para trocar de modo (!modo)");
    menu.AddItem("sm_rtv", "Votar para trocar de mapa (!rtv ou !mudarmapa)");
    menu.AddItem("sm_nominate", "Indicar um mapa para a próxima votação (!indicar)");
    menu.AddItem("info", "Próximo mapa e tempo restante (!proximomapa, !tempo)");
    menu.AddItem("sm_motd", "Boas-vindas e regras (!regras)");
    menu.AddItem("sm_idade", "Sprays e placas +18: mudar sua resposta (!idade)");
    menu.AddItem("sm_launcher", "Baixar o launcher Eternal (!eternal)");
    if (CommandExists("sm_sync"))
        menu.AddItem("sm_sync", "Instalar tudo antes de entrar: Eternal Sync (!sync)");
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
        strcopy(next, sizeof(next), "sai na votação");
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
    int victim = GetClientOfUserId(event.GetInt("userid"));
    if (g_CurrentMode == Mode_ZI && victim != 0 && IsFakeClient(victim))
    {
        PickZiClass(victim, view_as<int>(TFTeam_Blue));   // whoever dies comes back as a zombie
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
    g_bGod[client] = false;
    g_bDefender[client] = false;
    g_ZiClass[client] = TFClass_Unknown;
}

// !imortal: takes hits (knockback, effects) but no damage, never runs out of ammo and always crits. Spawning resets m_takedamage,
// so Event_PlayerSpawn puts it back while it's on.
public Action Cmd_God(int client, int args)
{
    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool tnIsMl;
    int count;
    if (args > 0)
    {
        char pattern[64];
        GetCmdArg(1, pattern, sizeof(pattern));
        count = ProcessTargetString(pattern, client, targets, sizeof(targets), COMMAND_FILTER_CONNECTED, targetName, sizeof(targetName), tnIsMl);
        if (count <= 0)
        {
            ReplyToTargetError(client, count);
            return Plugin_Handled;
        }
    }
    else if (client == 0)
    {
        ReplyToCommand(client, "sm_imortal <alvo>");
        return Plugin_Handled;
    }
    else
    {
        targets[0] = client;
        count = 1;
    }
    for (int i = 0; i < count; i++)
    {
        int target = targets[i];
        g_bGod[target] = !g_bGod[target];
        ApplyGod(target);
        MC_ReplyToCommand(client, TAG ... "%N: imortal, munição infinita, crit e (no MvM) dinheiro infinito %s.", target, g_bGod[target] ? "{green}ligado" : "{red}desligado");
    }
    return Plugin_Handled;
}

void ApplyGod(int client)
{
    if (IsClientInGame(client) && IsPlayerAlive(client))
    {
        SetEntProp(client, Prop_Data, "m_takedamage", g_bGod[client] ? 1 : 2);   // 1 = events only, 2 = normal
        if (!g_bGod[client])
        {
            TF2_RemoveCondition(client, TFCond_CritCanteen);
        }
    }
}

// Topped up every tick: a full clip never starts a reload.
public void OnPlayerRunCmdPost(int client, int buttons)
{
    if (!g_bGod[client] || !IsPlayerAlive(client))
    {
        return;
    }
    if (!TF2_IsPlayerInCondition(client, TFCond_CritCanteen))
    {
        TF2_AddCondition(client, TFCond_CritCanteen, TFCondDuration_Infinite);
    }
    for (int slot = 0; slot < 3; slot++)
    {
        int weapon = GetPlayerWeaponSlot(client, slot);
        if (weapon == -1)
        {
            continue;
        }
        int clip = TF2Util_GetWeaponMaxClip(weapon);
        if (clip > 0 && GetEntProp(weapon, Prop_Send, "m_iClip1") < clip)
        {
            SetEntProp(weapon, Prop_Send, "m_iClip1", clip);
        }
        int type = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
        if (type > 0)
        {
            SetEntProp(client, Prop_Send, "m_iAmmo", TF2Util_GetPlayerMaxAmmo(client, type), _, type);
        }
        if (HasEntProp(weapon, Prop_Send, "m_flEnergy"))
        {
            SetEntPropFloat(weapon, Prop_Send, "m_flEnergy", 20.0);   // Cow Mangler, Righteous Bison, Pomson
        }
    }
    SetEntProp(client, Prop_Send, "m_iAmmo", 200, _, 3);   // engineer metal
    if (g_CurrentMode == Mode_MvM && GetEntProp(client, Prop_Send, "m_nCurrency") < 30000)
    {
        SetEntProp(client, Prop_Send, "m_nCurrency", 30000);   // endless money for upgrades
    }
    if (TF2_GetPlayerClass(client) == TFClass_Spy)
    {
        SetEntPropFloat(client, Prop_Send, "m_flCloakMeter", 100.0);
    }
}

void Frame_ApplyGod(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client && g_bGod[client])
    {
        ApplyGod(client);
    }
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
                MC_PrintToChatAll(TAG ... "Times embaralhados, a rodada recomeça.");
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
    // VSH stays loaded in every mode (it just turns itself off), so check the mode, not the command.
    if (!CommandExists(target) || (StrContains(target, "hale") == 0 && g_CurrentMode != Mode_VSH))
    {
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
    if (g_CurrentMode == Mode_MvM && client != 0 && IsFakeClient(client) && event.GetInt("team") == 2)
    {
        g_bDefender[client] = true;
    }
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
    if (client && g_bGod[client])
    {
        RequestFrame(Frame_ApplyGod, GetClientUserId(client));
    }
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

// Zombie Infection: left alone, every bot joins as a Scout. The map's script gives a zombie its
// weapons and abilities from the class it spawns with, so the class is set before the spawn. No
// Engineer, Sniper or Spy: without an objective those bots wait around.
void PickZiClass(int client, int team)
{
    static const TFClassType classes[] = { TFClass_Scout, TFClass_Soldier, TFClass_Pyro, TFClass_DemoMan, TFClass_Heavy, TFClass_Medic };
    int count[sizeof(classes)], mates;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || !IsClientInGame(i) || GetClientTeam(i) != team)
        {
            continue;
        }
        mates++;
        TFClassType cls = IsFakeClient(i) ? g_ZiClass[i] : TF2_GetPlayerClass(i);
        for (int k = 0; k < sizeof(classes); k++)
        {
            if (classes[k] == cls)
            {
                count[k]++;
            }
        }
    }
    int best = -1, ties;
    for (int k = 0; k < sizeof(classes); k++)
    {
        if (classes[k] == TFClass_Medic && (mates < 3 || count[k] > 0))
        {
            continue;
        }
        if (best == -1 || count[k] < count[best])
        {
            best = k;
            ties = 1;
        }
        else if (count[k] == count[best] && GetRandomInt(1, ++ties) == 1)
        {
            best = k;
        }
    }
    g_ZiClass[client] = classes[best];
    SetEntProp(client, Prop_Send, "m_iDesiredPlayerClass", classes[best]);
}

public Action Event_ZiSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (g_CurrentMode != Mode_ZI || client == 0 || !IsFakeClient(client) || GetClientTeam(client) < 2 || g_ZiClass[client] != TFClass_Unknown)
    {
        return Plugin_Continue;
    }
    PickZiClass(client, GetClientTeam(client));
    if (GetClientTeam(client) == view_as<int>(TFTeam_Blue) && TF2_GetPlayerClass(client) != g_ZiClass[client])
    {
        TF2_SetPlayerClass(client, g_ZiClass[client], false, true);
    }
    else
    {
        RequestFrame(Frame_ZiClass, GetClientUserId(client));
    }
    return Plugin_Continue;
}

// Only survivors are spawned again: they are still getting ready.
public void Frame_ZiClass(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client != 0 && IsPlayerAlive(client) && GetClientTeam(client) == view_as<int>(TFTeam_Red) && TF2_GetPlayerClass(client) != g_ZiClass[client])
    {
        TF2_RespawnPlayer(client);
    }
}

public void Event_ZiRoundStart(Event event, const char[] name, bool dontBroadcast)
{
    if (g_CurrentMode == Mode_ZI)
    {
        CreateTimer(1.0, Timer_ZiRoundStart, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

// The bots come out of the last round with zombie picks: a new team of survivors.
public Action Timer_ZiRoundStart(Handle timer)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i))
        {
            g_ZiClass[i] = TFClass_Unknown;
        }
    }
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && IsPlayerAlive(i) && GetClientTeam(i) == view_as<int>(TFTeam_Red))
        {
            PickZiClass(i, view_as<int>(TFTeam_Red));
            Frame_ZiClass(GetClientUserId(i));
        }
    }
    return Plugin_Stop;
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
    bool prevValid[MAXPLAYERS + 1];
    float pos[3];
    for (int i = 1; i <= MaxClients; i++)
    {
        prev[i] = g_vBotPos[i];
        prevValid[i] = g_bBotPosValid[i];
        if (!IsClientInGame(i) || !IsPlayerAlive(i) || GetClientTeam(i) != view_as<int>(TFTeam_Red))
        {
            g_fBotStillSince[i] = now;
            g_bBotPosValid[i] = false;
            continue;
        }
        g_bBotPosValid[i] = true;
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
                || !prevValid[i] || now - g_fBotStillSince[i] > 2.5 || GetVectorDistance(g_vBotPos[bot], prev[i]) < 400.0)
            {
                continue;   // only teammates that are moving and away from the stuck bot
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
        MC_PrintToChatAll(TAG ... "Não sobrou ninguém vivo no RED além dos bots. Rodada encerrada.");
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
    MC_PrintToChatAll(TAG ... "A rodada era só de bots. Recomeçando em 3 s para quem entrou.");
    ServerCommand("mp_restartgame 3");
    return Plugin_Stop;
}

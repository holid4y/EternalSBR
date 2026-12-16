// MvM: people can play on BLU as robots. RED takes 6 players; anyone else (or anyone who wants
// to) joins BLU through sigsegv-mvm (sig_mvm_jointeam_blue_allow) instead of being kicked, and
// !robo picks the robot: one of the 9 classes, or a giant (one human giant at a time).
//
// The robot look is the game's own: robot model with class animations, robot voice lines, and
// for giants the boss model, 1.75 scale and giant health/speed. sigsegv-mvm does the rest
// (spawn protection, infinite ammo, carrying the bomb).
//
// Between waves they wait in the robot spawn, frozen, and can change class as much as they like.
// Giants are only there in waves that have giants or a tank, with a cooldown after one dies. Whoever
// wants to can pick it, and with nobody picking it one of the players is drawn. How hard a
// robot hits and how much it takes follows what the people on RED have spent on upgrades.

#pragma semicolon 1
#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <morecolors>
#include <tf2>
#include <tf2_stocks>
#include <tf2attributes>
#include <tf2utils>
#include <tf_econ_data>
#pragma newdecls required

#define TAG "{gold}[RedeEternalBR]{default} "
#define TEAM_RED 2
#define TEAM_BLU 3
#define RED_MAX 6

native bool Eternal_IsPunished(int client);   // eternal_sentinel: frogs and frozen cheaters

public Plugin myinfo =
{
    name = "Eternal MvM robots",
    author = "RedeEternalBR",
    description = "MvM: players on BLU become robots and pick one with !robo",
    version = "1.0.0",
    url = "https://www.redeeternal.com.br"
};

static const char g_sClassName[][] = { "", "scout", "sniper", "soldier", "demoman", "medic", "heavy", "pyro", "spy", "engineer" };
static const char g_sClassLabel[][] = { "", "Scout", "Sniper", "Soldier", "Demoman", "Medic", "Heavy", "Pyro", "Spy", "Engineer" };
// Menu order: the usual class order of the game.
static const TFClassType g_Order[] = { TFClass_Scout, TFClass_Soldier, TFClass_Pyro, TFClass_DemoMan, TFClass_Heavy,
    TFClass_Engineer, TFClass_Medic, TFClass_Sniper, TFClass_Spy };
// Giant health, as the stock giants of each class. 0 = no giant for that class (no boss model).
static const int g_iGiantHealth[] = { 0, 1600, 0, 3800, 3300, 0, 5000, 3000, 0, 0 };
static const int g_iBaseHealth[] = { 0, 125, 125, 200, 175, 150, 300, 175, 125, 125 };

bool g_bWantGiant[MAXPLAYERS + 1];   // asked for a giant: applies on the next spawn
bool g_bGiant[MAXPLAYERS + 1];       // is a giant right now
bool g_bRobot[MAXPLAYERS + 1];       // we gave this player the robot look
bool g_bMenuShown[MAXPLAYERS + 1];   // the !robo menu opened by itself once this map
bool g_bHeld[MAXPLAYERS + 1];        // frozen until the wave starts
bool g_bSentBack[MAXPLAYERS + 1];    // went back to spawn after the last wave
float g_fRespawned[MAXPLAYERS + 1];  // last respawn we asked for
bool g_bFromMenu;                    // the joinclass being handled came from !robo
bool g_bWaveRunning;
bool g_bTimers;
bool g_bNoGiant[MAXPLAYERS + 1];     // picked the normal robot over the giant: left out of the draw
int g_iLastGiant;                    // userid of the last one, so the draw goes around
float g_fGiantReady;                 // when BLU can have a giant again
float g_fPower;                      // RED's upgrades, 0.0 (none) to 1.0 (eternal_robots_full_upgrades)
StringMap g_Upgrades;                // attribute id -> Upgrade, from the game's own upgrade list
ConVar g_cvGiantCooldown, g_cvFull, g_cvDamageMin, g_cvDamageMax, g_cvHealthMax;

enum struct Upgrade
{
    float base;
    float step;
    float cap;
    int cost;
}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    MarkNativeAsOptional("Eternal_IsPunished");
    return APLRes_Success;
}

public void OnPluginStart()
{
    RegConsoleCmd("sm_robo", Cmd_Robot, "MvM: jogar no BLU como robô e escolher o robô.");
    RegConsoleCmd("sm_robos", Cmd_Robot, "MvM: jogar no BLU como robô e escolher o robô.");
    RegConsoleCmd("sm_robot", Cmd_Robot, "MvM: play on BLU as a robot and pick one.");
    RegConsoleCmd("sm_red", Cmd_Red, "MvM: voltar pro RED se tiver vaga.");

    g_cvGiantCooldown = CreateConVar("eternal_giant_cooldown", "120", "MvM: segundos até o BLU poder ter outro gigante humano depois que um morre.", _, true, 0.0);
    g_cvFull = CreateConVar("eternal_robots_full_upgrades", "5000", "MvM: média de créditos em upgrades por pessoa no RED que deixa os jogadores-robôs na força máxima.", _, true, 100.0);
    g_cvDamageMin = CreateConVar("eternal_robots_damage_min", "0.7", "MvM: dano dos jogadores-robôs com o RED sem upgrades (1.0 = normal).", _, true, 0.1);
    g_cvDamageMax = CreateConVar("eternal_robots_damage_max", "1.6", "MvM: dano dos jogadores-robôs com o RED cheio de upgrades.", _, true, 0.1);
    g_cvHealthMax = CreateConVar("eternal_robots_health_max", "2.0", "MvM: vida dos jogadores-robôs com o RED cheio de upgrades (sem upgrades é a normal).", _, true, 1.0);

    HookEvent("player_death", Event_Death);
    HookEvent("player_spawn", Event_Spawn);
    HookEvent("player_team", Event_Team);
    AddNormalSoundHook(OnSound);
    AddCommandListener(Listener_JoinClass, "joinclass");
    AddCommandListener(Listener_JoinClass, "join_class");
}

public void OnPluginEnd()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        Release(i);
        if (IsClientInGame(i) && g_bRobot[i])
        {
            ClearRobot(i);
        }
    }
}

// Not from OnPluginStart: during a map change the gamerules don't exist yet.
void StartTimers()
{
    if (g_bTimers || !IsMvM())
    {
        return;
    }
    g_bTimers = true;
    CreateTimer(0.2, Timer_Hold, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    CreateTimer(5.0, Timer_Power, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapStart()
{
    g_bTimers = false;
    for (int i = 1; i <= MaxClients; i++)
    {
        ResetClient(i);
        if (IsClientInGame(i))
        {
            g_bRobot[i] = g_bMenuShown[i] = IsHumanRobot(i);
            g_bGiant[i] = g_bWantGiant[i] = g_bRobot[i] && GetEntPropFloat(i, Prop_Send, "m_flModelScale") > 1.5;
        }
    }
    g_fGiantReady = 0.0;
    g_fPower = 0.0;
    g_bWaveRunning = false;
    if (!IsMvM())
    {
        return;
    }
    for (int c = 1; c <= 9; c++)
    {
        char model[PLATFORM_MAX_PATH];
        RobotModel(view_as<TFClassType>(c), false, model, sizeof(model));
        PrecacheModel(model, true);
        if (g_iGiantHealth[c] > 0)
        {
            RobotModel(view_as<TFClassType>(c), true, model, sizeof(model));
            PrecacheModel(model, true);
        }
    }
    StartTimers();
}

// tf_econ_data and the mission's convars are up by now.
public void OnConfigsExecuted()
{
    if (IsMvM())
    {
        StartTimers();
        LoadUpgrades();
        g_fPower = RedPower();
    }
}

public void OnClientDisconnect(int client)
{
    if (g_bGiant[client])
    {
        StartGiantCooldown();
    }
    ResetClient(client);
}

void ResetClient(int client)
{
    g_bWantGiant[client] = false;
    g_bGiant[client] = false;
    g_bRobot[client] = false;
    g_bMenuShown[client] = false;
    g_bHeld[client] = false;
    g_bSentBack[client] = false;
    g_fRespawned[client] = 0.0;
    g_bNoGiant[client] = false;
}

bool IsMvM()
{
    return GameRules_GetProp("m_bPlayingMannVsMachine") != 0;
}

bool IsHumanRobot(int client)
{
    return client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client)
        && GetClientTeam(client) == TEAM_BLU && IsMvM();
}

void RobotModel(TFClassType cls, bool giant, char[] model, int size)
{
    if (giant)
    {
        Format(model, size, "models/bots/%s_boss/bot_%s_boss.mdl", g_sClassName[cls], g_sClassName[cls]);
    }
    else
    {
        Format(model, size, "models/bots/%s/bot_%s.mdl", g_sClassName[cls], g_sClassName[cls]);
    }
}

// The human giant on BLU, or 0.
int CurrentGiant(int except = 0)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != except && IsHumanRobot(i) && (g_bGiant[i] || g_bWantGiant[i]))
        {
            return i;
        }
    }
    return 0;
}

int CountTeam(int team, bool humansOnly)
{
    int n = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == team && !IsClientSourceTV(i) && (!humansOnly || !IsFakeClient(i)))
        {
            n++;
        }
    }
    return n;
}

// ---- the menu ---------------------------------------------------------------------------------

public Action Cmd_Robot(int client, int args)
{
    if (client == 0)
    {
        return Plugin_Handled;
    }
    if (!IsMvM())
    {
        MC_ReplyToCommand(client, TAG ... "Robôs só no {skyblue}MvM{default}.");
        return Plugin_Handled;
    }
    ShowMenu(client);
    return Plugin_Handled;
}

public Action Cmd_Red(int client, int args)
{
    if (client == 0 || !IsMvM())
    {
        return Plugin_Handled;
    }
    if (GetClientTeam(client) == TEAM_RED)
    {
        MC_ReplyToCommand(client, TAG ... "Você já está no {red}RED{default}.");
    }
    else if (CountTeam(TEAM_RED, true) >= RED_MAX)
    {
        MC_ReplyToCommand(client, TAG ... "O {red}RED{default} está cheio (%d). Fica de robô: {gold}!robo", RED_MAX);
    }
    else
    {
        FakeClientCommand(client, "jointeam red");
    }
    return Plugin_Handled;
}

void AddGiantItem(Menu menu, int client, int cls, bool current)
{
    char info[8], label[64], why[48];
    Format(info, sizeof(info), "g%d", cls);
    bool ok = CanBeGiant(client, why, sizeof(why));
    if (ok)
    {
        Format(why, sizeof(why), "%d HP", GiantHealth(cls));
    }
    Format(label, sizeof(label), "Gigante %s - %s%s", g_sClassLabel[cls], why, current ? " (atual)" : "");
    menu.AddItem(info, label, ok ? ITEMDRAW_DEFAULT : ITEMDRAW_DISABLED);
}

// After the game's class screen: the same class, normal or giant.
void ShowGiantMenu(int client, int cls)
{
    char info[8], label[64];
    Menu menu = new Menu(Menu_Robot);
    menu.SetTitle("Essa wave tem gigantes");
    Format(info, sizeof(info), "n%d", cls);
    Format(label, sizeof(label), "Robô %s normal", g_sClassLabel[cls]);
    menu.AddItem(info, label);
    AddGiantItem(menu, client, cls, false);
    menu.Display(client, 20);
}

void ShowMenu(int client)
{
    Menu menu = new Menu(Menu_Robot);
    bool blu = GetClientTeam(client) == TEAM_BLU;
    TFClassType cls = TF2_GetPlayerClass(client);
    menu.SetTitle(blu ? "Escolha seu robô\n(vale no próximo respawn)" : "Jogar como robô no BLU");

    char info[8], label[64];
    for (int i = 0; i < sizeof(g_Order); i++)
    {
        int c = view_as<int>(g_Order[i]);
        bool current = blu && cls == g_Order[i] && !g_bWantGiant[client];
        Format(info, sizeof(info), "c%d", c);
        Format(label, sizeof(label), "Robô %s%s", g_sClassLabel[c], current ? " (atual)" : "");
        menu.AddItem(info, label);
    }

    bool giants = WaveHasGiants();
    if (!giants)
    {
        menu.AddItem("", "Gigante - essa wave não tem", ITEMDRAW_DISABLED);
    }
    for (int i = 0; giants && i < sizeof(g_Order); i++)
    {
        int c = view_as<int>(g_Order[i]);
        if (g_iGiantHealth[c] > 0)
        {
            AddGiantItem(menu, client, c, blu && cls == g_Order[i] && g_bWantGiant[client]);
        }
    }

    if (blu)
    {
        int red = CountTeam(TEAM_RED, true);
        Format(label, sizeof(label), "Voltar pro RED (%d/%d)", red, RED_MAX);
        menu.AddItem("red", label, red < RED_MAX ? ITEMDRAW_DEFAULT : ITEMDRAW_DISABLED);
    }
    menu.Display(client, 30);
}

public int Menu_Robot(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select && IsMvM())
    {
        char info[8];
        menu.GetItem(item, info, sizeof(info));
        if (StrEqual(info, "red"))
        {
            Cmd_Red(client, 0);
            return 0;
        }

        TFClassType cls = view_as<TFClassType>(StringToInt(info[1]));
        bool giant = info[0] == 'g';
        if (cls < TFClass_Scout || cls > TFClass_Engineer || (giant && g_iGiantHealth[cls] == 0))
        {
            return 0;
        }
        char why[48];
        if (giant && !CanBeGiant(client, why, sizeof(why)))
        {
            MC_PrintToChat(client, TAG ... "Gigante agora não dá: %s.", why);
            return 0;
        }

        g_bWantGiant[client] = giant;
        if (giant)
        {
            g_bNoGiant[client] = false;
        }
        else if (info[0] == 'n')
        {
            g_bNoGiant[client] = true;
            return 0;   // the class screen already changed the class
        }
        if (GetClientTeam(client) != TEAM_BLU)
        {
            FakeClientCommand(client, "jointeam blue");
            if (GetClientTeam(client) != TEAM_BLU)
            {
                g_bWantGiant[client] = false;
                MC_PrintToChat(client, TAG ... "Não deu para entrar no BLU agora. Tenta de novo daqui a pouco.");
                return 0;
            }
        }
        // The game's own class change: instant in spawn, otherwise on the next life.
        g_bFromMenu = true;
        FakeClientCommand(client, "joinclass %s", cls == TFClass_Heavy ? "heavyweapons" : g_sClassName[cls]);
        g_bFromMenu = false;
        if (!IsWaiting(client) && TF2_GetPlayerClass(client) == cls && IsPlayerAlive(client) && g_bGiant[client] != giant)
        {
            MC_PrintToChat(client, TAG ... "Vale no próximo respawn.");
        }
        MC_PrintToChat(client, TAG ... "Você vai ser %s {skyblue}%s{default}.", giant ? "o {gold}Gigante" : "o robô", g_sClassLabel[cls]);
    }
    return 0;
}

// ---- between waves ----------------------------------------------------------------------------

bool IsPunished(int client)
{
    return GetFeatureStatus(FeatureType_Native, "Eternal_IsPunished") == FeatureStatus_Available && Eternal_IsPunished(client);
}

bool IsWaiting(int client)
{
    return IsHumanRobot(client) && GameRules_GetRoundState() == RoundState_BetweenRounds && !IsPunished(client);
}

void Release(int client)
{
    if (g_bHeld[client] && IsClientInGame(client) && IsPlayerAlive(client) && GetEntityMoveType(client) == MOVETYPE_NONE && !IsPunished(client))
    {
        SetEntityMoveType(client, MOVETYPE_WALK);
    }
    g_bHeld[client] = false;
}

void Respawn(int client)
{
    g_bHeld[client] = false;
    g_bSentBack[client] = true;
    g_fRespawned[client] = GetGameTime();
    TF2_RespawnPlayer(client);
}

public Action Timer_Hold(Handle timer)
{
    bool running = GameRules_GetRoundState() == RoundState_RoundRunning;
    if (running && !g_bWaveRunning)
    {
        WaveStarted();
    }
    g_bWaveRunning = running;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsWaiting(i))
        {
            Release(i);
            g_bSentBack[i] = false;
            continue;
        }
        float since = GetGameTime() - g_fRespawned[i];
        if (!IsPlayerAlive(i))
        {
            // The game leaves BLU dead until the wave starts.
            if (since > 2.0 && TF2_GetPlayerClass(i) != TFClass_Unknown)
            {
                Respawn(i);
            }
            continue;
        }
        if (!g_bSentBack[i])
        {
            g_bSentBack[i] = true;
            float pos[3];
            GetClientAbsOrigin(i, pos);
            if (!TF2Util_IsPointInRespawnRoom(pos, i, true))
            {
                Respawn(i);
                continue;
            }
        }
        if (!g_bHeld[i] && since < 5.0 && !(GetEntityFlags(i) & FL_ONGROUND))
        {
            continue;   // let them land first
        }
        g_bHeld[i] = true;
        SetEntityMoveType(i, MOVETYPE_NONE);
        SetEntPropFloat(i, Prop_Send, "m_flNextAttack", GetGameTime() + 0.5);
    }
    return Plugin_Continue;
}

// A class change can leave a robot dead until the wave starts, so between waves it's done here.
public Action Listener_JoinClass(int client, const char[] command, int argc)
{
    if (!IsHumanRobot(client) || argc < 1)
    {
        return Plugin_Continue;
    }
    char want[24];
    GetCmdArg(1, want, sizeof(want));
    TFClassType cls = TFClass_Unknown;
    if (StrEqual(want, "heavyweapons", false))
    {
        cls = TFClass_Heavy;
    }
    else if (StrEqual(want, "random", false) || StrEqual(want, "auto", false))
    {
        cls = view_as<TFClassType>(GetRandomInt(1, 9));
    }
    else
    {
        for (int c = 1; c < sizeof(g_sClassName); c++)
        {
            if (StrEqual(want, g_sClassName[c], false))
            {
                cls = view_as<TFClassType>(c);
            }
        }
    }
    if (cls == TFClass_Unknown)
    {
        return Plugin_Continue;
    }
    if (!g_bFromMenu)
    {
        g_bWantGiant[client] = false;
        if (g_iGiantHealth[cls] > 0 && WaveHasGiants())
        {
            ShowGiantMenu(client, view_as<int>(cls));
        }
    }
    if (!IsWaiting(client))
    {
        return Plugin_Continue;
    }
    if (GetGameTime() - g_fRespawned[client] > 0.5)
    {
        TF2_SetPlayerClass(client, cls);
        RequestFrame(Frame_Respawn, GetClientUserId(client));
    }
    return Plugin_Handled;
}

void Frame_Respawn(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client != 0 && IsWaiting(client))
    {
        Respawn(client);
    }
}

// ---- giants -----------------------------------------------------------------------------------

#define WAVECLASS_MINIBOSS (1 << 3)

// What the wave bar at the top of the screen shows. A tank counts as a giant there, and here too.
bool WaveHasGiants()
{
    int res = FindEntityByClassname(-1, "tf_objective_resource");
    if (res == -1)
    {
        return false;
    }
    static const char flags[][] = { "m_nMannVsMachineWaveClassFlags", "m_nMannVsMachineWaveClassFlags2" };
    for (int a = 0; a < sizeof(flags); a++)
    {
        int n = GetEntPropArraySize(res, Prop_Send, flags[a]);
        for (int i = 0; i < n; i++)
        {
            if (GetEntProp(res, Prop_Send, flags[a], _, i) & WAVECLASS_MINIBOSS)
            {
                return true;
            }
        }
    }
    return false;
}

bool CanBeGiant(int client, char[] why, int len)
{
    int other = CurrentGiant(client);
    if (!WaveHasGiants())
    {
        strcopy(why, len, "essa wave não tem gigante");
    }
    else if (other != 0)
    {
        Format(why, len, "vaga com %N", other);
    }
    else if (!g_bGiant[client] && GetGameTime() < g_fGiantReady)
    {
        Format(why, len, "libera em %d s", RoundToCeil(g_fGiantReady - GetGameTime()));
    }
    else
    {
        return true;
    }
    return false;
}

bool InDraw(int client)
{
    if (!IsHumanRobot(client) || g_bNoGiant[client] || IsPunished(client))
    {
        return false;
    }
    if (GetClientUserId(client) != g_iLastGiant)
    {
        return true;
    }
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != client && IsHumanRobot(i) && !g_bNoGiant[i] && !IsPunished(i))
        {
            return false;   // someone else's turn
        }
    }
    return true;
}

// Wave start: if nobody picked the giant, one of the players gets it. After that it goes to whoever
// respawns once the cooldown is over (MakeRobot).
void DrawGiant()
{
    int all[MAXPLAYERS], n, fit[MAXPLAYERS], nFit;
    char why[48];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!InDraw(i) || !IsPlayerAlive(i) || !CanBeGiant(i, why, sizeof(why)))
        {
            continue;
        }
        all[n++] = i;
        if (g_iGiantHealth[TF2_GetPlayerClass(i)] > 0)
        {
            fit[nFit++] = i;
        }
    }
    if (n == 0)
    {
        return;
    }
    int client = nFit > 0 ? fit[GetRandomInt(0, nFit - 1)] : all[GetRandomInt(0, n - 1)];
    g_bWantGiant[client] = true;
    if (nFit > 0)
    {
        MakeRobot(client);
    }
    else
    {
        TF2_SetPlayerClass(client, TFClass_Heavy);
        Respawn(client);
    }
}

void AnnounceGiant(int client)
{
    g_iLastGiant = GetClientUserId(client);
    PrintCenterText(client, "Você é o GIGANTE!");
    MC_PrintToChatAll(TAG ... "{skyblue}%N{default} é o {gold}Gigante %s{default} com %d de vida!", client,
        g_sClassLabel[TF2_GetPlayerClass(client)], GetClientHealth(client));
}

void StartGiantCooldown()
{
    g_fGiantReady = GetGameTime() + g_cvGiantCooldown.FloatValue;
}

public void Event_Death(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client == 0 || !g_bGiant[client] || (event.GetInt("death_flags") & TF_DEATHFLAG_DEADRINGER))
    {
        return;
    }
    g_bWantGiant[client] = false;
    ClearGiant(client);
    StartGiantCooldown();
    if (IsHumanRobot(client))
    {
        MC_PrintToChat(client, TAG ... "Seu gigante caiu. Outro só daqui a {gold}%d s{default}.", g_cvGiantCooldown.IntValue);
    }
}

// ---- strength ---------------------------------------------------------------------------------

void LoadUpgrades()
{
    delete g_Upgrades;
    g_Upgrades = new StringMap();
    char path[PLATFORM_MAX_PATH];
    GameRules_GetPropString("m_pszCustomUpgradesFile", path, sizeof(path));
    KeyValues kv = new KeyValues("Upgrades");
    if ((!path[0] || !kv.ImportFromFile(path)) && !kv.ImportFromFile("scripts/items/mvm_upgrades.txt"))
    {
        LogError("No MvM upgrade list, robots stay at the strength of a RED without upgrades");
        delete kv;
        return;
    }
    if (kv.GotoFirstSubKey())
    {
        do
        {
            if (!kv.GotoFirstSubKey())
            {
                continue;
            }
            do
            {
                char attrib[64], step[16], key[12];
                kv.GetString("attribute", attrib, sizeof(attrib));
                kv.GetString("increment", step, sizeof(step));
                int id = attrib[0] ? TF2Econ_TranslateAttributeNameToDefinitionIndex(attrib) : -1;
                if (id < 0)
                {
                    continue;
                }
                Upgrade up;
                up.step = StringToFloat(step);
                up.base = StrContains(step, ".") != -1 ? 1.0 : 0.0;   // "0.25" adds to a multiplier, "25" to a plain number
                up.cap = kv.GetFloat("cap");
                up.cost = kv.GetNum("cost");
                IntToString(id, key, sizeof(key));
                if (up.step != 0.0)
                {
                    g_Upgrades.SetArray(key, up, sizeof(up), false);
                }
            }
            while (kv.GotoNextKey());
            kv.GoBack();
        }
        while (kv.GotoNextKey());
    }
    delete kv;
}

int UpgradeCost(int ent)
{
    int ids[20], total;
    int n = TF2Attrib_ListDefIndices(ent, ids, sizeof(ids));
    for (int i = 0; i < n && i < sizeof(ids); i++)
    {
        char key[12];
        Upgrade up;
        IntToString(ids[i], key, sizeof(key));
        if (!g_Upgrades.GetArray(key, up, sizeof(up)))
        {
            continue;
        }
        Address attrib = TF2Attrib_GetByDefIndex(ent, ids[i]);
        if (attrib == Address_Null)
        {
            continue;
        }
        int bought = RoundToNearest((TF2Attrib_GetValue(attrib) - up.base) / up.step);
        int most = RoundToNearest((up.cap - up.base) / up.step);
        if (bought > most)
        {
            bought = most;
        }
        if (bought > 0)
        {
            total += bought * up.cost;
        }
    }
    return total;
}

// Average credits in upgrades of the people on RED, read from what they have on right now, so
// refunds and lost waves count by themselves.
float RedPower()
{
    if (g_Upgrades == null)
    {
        return 0.0;
    }
    int people, total;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || GetClientTeam(i) != TEAM_RED)
        {
            continue;
        }
        people++;
        total += UpgradeCost(i);
        for (int slot = 0; slot <= 5; slot++)
        {
            int weapon = GetPlayerWeaponSlot(i, slot);
            if (weapon != -1)
            {
                total += UpgradeCost(weapon);
            }
        }
    }
    if (people == 0)
    {
        return 0.0;
    }
    float power = float(total) / float(people) / g_cvFull.FloatValue;
    return power > 1.0 ? 1.0 : power;
}

public Action Timer_Power(Handle timer)
{
    g_fPower = RedPower();
    return Plugin_Continue;
}

float Damage()
{
    return g_cvDamageMin.FloatValue + g_fPower * (g_cvDamageMax.FloatValue - g_cvDamageMin.FloatValue);
}

float Health()
{
    return 1.0 + g_fPower * (g_cvHealthMax.FloatValue - 1.0);
}

// How much of a full team of 6 people RED is; a bot counts as a fraction of one (eternal_mvmred, which
// does the same to the tank).
float RedTeam()
{
    static ConVar cvBot, cvMin;
    if (cvBot == null)
    {
        cvBot = FindConVar("eternal_tank_bot_share");
        cvMin = FindConVar("eternal_tank_health_min");
    }
    if (cvBot == null || cvMin == null)
    {
        return 1.0;
    }
    float share = (float(CountTeam(TEAM_RED, true)) + cvBot.FloatValue * float(CountTeam(TEAM_RED, false) - CountTeam(TEAM_RED, true))) / float(RED_MAX);
    if (share < cvMin.FloatValue)
    {
        return cvMin.FloatValue;
    }
    return share > 1.0 ? 1.0 : share;
}

// The stock giant's health, from 70% (RED without upgrades) to 130%, and down to half of that the
// fewer people RED has.
int GiantHealth(int cls)
{
    return RoundToNearest(float(g_iGiantHealth[cls]) * (0.7 + 0.6 * g_fPower) * (0.5 + 0.5 * RedTeam()) / 10.0) * 10;
}

void SetStrength(int client)
{
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    int health = g_bGiant[client] ? GiantHealth(cls) : RoundToNearest(float(g_iBaseHealth[cls]) * Health());
    TF2Attrib_SetByName(client, "max health additive bonus", float(health - g_iBaseHealth[cls]));
    TF2Attrib_SetByName(client, "damage bonus", Damage());
    SetEntityHealth(client, TF2Util_GetEntityMaxHealth(client));
}

void WaveStarted()
{
    g_fPower = RedPower();
    if (CurrentGiant() == 0)
    {
        DrawGiant();
    }
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsHumanRobot(i) && IsPlayerAlive(i) && g_bRobot[i])
        {
            SetStrength(i);
            if (g_bGiant[i])
            {
                AnnounceGiant(i);
            }
            MC_PrintToChat(i, TAG ... "Sua força segue os upgrades do {red}RED{default}: {gold}%d%%{default} de dano e {gold}%d{default} de vida.",
                RoundToNearest(Damage() * 100.0), GetClientHealth(i));
        }
    }
}

// ---- team and spawn ---------------------------------------------------------------------------

public void Event_Team(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client == 0 || IsFakeClient(client) || !IsMvM() || event.GetBool("disconnect"))
    {
        return;
    }
    if (event.GetInt("team") != TEAM_BLU)
    {
        if (g_bGiant[client])
        {
            StartGiantCooldown();
        }
        g_bWantGiant[client] = false;
        return;
    }
    if (!g_bMenuShown[client])
    {
        g_bMenuShown[client] = true;
        CreateTimer(1.0, Timer_Welcome, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
}

public Action Timer_Welcome(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (IsHumanRobot(client))
    {
        MC_PrintToChat(client, TAG ... "Você está no {blue}BLU{default} como robô! Escolha o robô com {gold}!robo{default}.");
        ShowMenu(client);
    }
    return Plugin_Stop;
}

public void Event_Spawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client == 0 || IsFakeClient(client))
    {
        return;
    }
    // After the other plugins' spawn work (loadout, models), so the robot look wins.
    CreateTimer(0.2, Timer_Apply, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_Apply(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return Plugin_Stop;
    }
    if (IsHumanRobot(client) && !IsFrog(client))
    {
        MakeRobot(client);
    }
    else if (g_bRobot[client])
    {
        ClearRobot(client);
    }
    return Plugin_Stop;
}

// The frog (eternal_sentinel/BeFrog) keeps its own model.
bool IsFrog(int client)
{
    char model[PLATFORM_MAX_PATH];
    GetEntPropString(client, Prop_Send, "m_iszCustomModel", model, sizeof(model));
    return StrContains(model, "frog", false) != -1;
}

void MakeRobot(int client)
{
    TFClassType cls = TF2_GetPlayerClass(client);
    if (cls < TFClass_Scout || cls > TFClass_Engineer)
    {
        return;
    }
    char why[48] = "essa classe não tem gigante";
    if (!g_bWantGiant[client] && g_bWaveRunning && g_iGiantHealth[cls] > 0 && InDraw(client) && CanBeGiant(client, why, sizeof(why)))
    {
        g_bWantGiant[client] = true;
    }
    bool wasGiant = g_bGiant[client];
    bool giant = g_bWantGiant[client] && g_iGiantHealth[cls] > 0 && CanBeGiant(client, why, sizeof(why));
    if (g_bWantGiant[client] && !giant)
    {
        g_bWantGiant[client] = false;
        MC_PrintToChat(client, TAG ... "Você voltou como robô normal: %s.", why);
    }

    char model[PLATFORM_MAX_PATH];
    RobotModel(cls, giant, model, sizeof(model));
    SetVariantString(model);
    AcceptEntityInput(client, "SetCustomModel");
    SetEntProp(client, Prop_Send, "m_bUseClassAnimations", 1);
    g_bRobot[client] = true;

    if (giant)
    {
        g_bGiant[client] = true;
        TF2Attrib_SetByName(client, "move speed penalty", 0.5);
        TF2Attrib_SetByName(client, "damage force reduction", 0.5);
        TF2Attrib_SetByName(client, "airblast vulnerability multiplier", 0.5);
        SetVariantString("1.75");
        AcceptEntityInput(client, "SetModelScale");
        TF2Util_UpdatePlayerSpeed(client);
    }
    else if (g_bGiant[client])
    {
        ClearGiant(client);
    }
    SetStrength(client);
    if (giant && !wasGiant && g_bWaveRunning)
    {
        AnnounceGiant(client);
    }
}

void ClearGiant(int client)
{
    g_bGiant[client] = false;
    TF2Attrib_RemoveByName(client, "move speed penalty");
    TF2Attrib_RemoveByName(client, "damage force reduction");
    TF2Attrib_RemoveByName(client, "airblast vulnerability multiplier");
    SetVariantString("1.0");
    AcceptEntityInput(client, "SetModelScale");
    TF2Util_UpdatePlayerSpeed(client);
}

void ClearRobot(int client)
{
    if (g_bGiant[client])
    {
        ClearGiant(client);
    }
    TF2Attrib_RemoveByName(client, "max health additive bonus");
    TF2Attrib_RemoveByName(client, "damage bonus");
    SetEntityHealth(client, TF2Util_GetEntityMaxHealth(client));
    if (!IsFrog(client))
    {
        SetVariantString("");
        AcceptEntityInput(client, "SetCustomModel");
    }
    g_bRobot[client] = false;
}

// ---- robot voice ------------------------------------------------------------------------------

// The MvM robots' lines are the class lines in vo/mvm/norm (vo/mvm/mght for giants), with
// "<class>_mvm_" (or "_mvm_m_") in the name. Lines without a robot version stay as they are.
public Action OnSound(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH], int &entity,
    int &channel, float &volume, int &level, int &pitch, int &flags, char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
    if (entity < 1 || entity > MaxClients || !g_bRobot[entity] || !IsHumanRobot(entity))
    {
        return Plugin_Continue;
    }
    if (StrContains(sample, "vo/", false) != 0 || StrContains(sample, "vo/mvm/", false) == 0)
    {
        return Plugin_Continue;
    }

    TFClassType cls = TF2_GetPlayerClass(entity);
    if (cls < TFClass_Scout || cls > TFClass_Engineer)
    {
        return Plugin_Continue;
    }
    bool giant = g_bGiant[entity];
    char from[16], to[24], robot[PLATFORM_MAX_PATH];
    Format(from, sizeof(from), "%s_", g_sClassName[cls]);
    Format(to, sizeof(to), giant ? "%s_mvm_m_" : "%s_mvm_", g_sClassName[cls]);

    strcopy(robot, sizeof(robot), sample);
    ReplaceStringEx(robot, sizeof(robot), "vo/", giant ? "vo/mvm/mght/" : "vo/mvm/norm/", -1, -1, false);
    if (ReplaceStringEx(robot, sizeof(robot), from, to, -1, -1, false) == -1)
    {
        return Plugin_Continue;
    }
    ReplaceString(robot, sizeof(robot), ".wav", ".mp3", false);

    char path[PLATFORM_MAX_PATH];
    Format(path, sizeof(path), "sound/%s", robot);
    if (!FileExists(path, true))
    {
        return Plugin_Continue;
    }
    PrecacheSound(robot);   // no-op once it's in the table
    strcopy(sample, sizeof(sample), robot);
    return Plugin_Changed;
}

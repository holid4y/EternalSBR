// MvM: people can play on BLU as robots. RED takes 6 players; anyone else (or anyone who wants
// to) joins BLU through sigsegv-mvm (sig_mvm_jointeam_blue_allow) instead of being kicked, and
// !robo picks the robot: one of the 9 classes, or a giant (one human giant at a time).
//
// The robot look is the game's own: robot model with class animations, robot voice lines, and
// for giants the boss model, 1.75 scale and giant health/speed. sigsegv-mvm does the rest
// (spawn protection, infinite ammo, no bomb).

#pragma semicolon 1
#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <morecolors>
#include <tf2>
#include <tf2_stocks>
#include <tf2attributes>
#include <tf2utils>
#pragma newdecls required

#define TAG "{gold}[RedeEternalBR]{default} "
#define TEAM_RED 2
#define TEAM_BLU 3
#define RED_MAX 6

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

public void OnPluginStart()
{
    RegConsoleCmd("sm_robo", Cmd_Robot, "MvM: jogar no BLU como robô e escolher o robô.");
    RegConsoleCmd("sm_robos", Cmd_Robot, "MvM: jogar no BLU como robô e escolher o robô.");
    RegConsoleCmd("sm_robot", Cmd_Robot, "MvM: play on BLU as a robot and pick one.");
    RegConsoleCmd("sm_red", Cmd_Red, "MvM: voltar pro RED se tiver vaga.");

    HookEvent("player_spawn", Event_Spawn);
    HookEvent("player_team", Event_Team);
    AddNormalSoundHook(OnSound);
}

public void OnMapStart()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        ResetClient(i);
    }
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    GetMapDisplayName(map, map, sizeof(map));
    if (StrContains(map, "mvm_", false) != 0)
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
}

public void OnClientDisconnect(int client)
{
    ResetClient(client);
}

void ResetClient(int client)
{
    g_bWantGiant[client] = false;
    g_bGiant[client] = false;
    g_bRobot[client] = false;
    g_bMenuShown[client] = false;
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

    int giant = CurrentGiant(client);
    for (int i = 0; i < sizeof(g_Order); i++)
    {
        int c = view_as<int>(g_Order[i]);
        if (g_iGiantHealth[c] == 0)
        {
            continue;
        }
        Format(info, sizeof(info), "g%d", c);
        if (giant != 0)
        {
            Format(label, sizeof(label), "Gigante %s (vaga com %N)", g_sClassLabel[c], giant);
            menu.AddItem(info, label, ITEMDRAW_DISABLED);
        }
        else
        {
            bool current = blu && cls == g_Order[i] && g_bWantGiant[client];
            Format(label, sizeof(label), "Gigante %s - %d HP%s", g_sClassLabel[c], g_iGiantHealth[c], current ? " (atual)" : "");
            menu.AddItem(info, label);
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
        if (giant && CurrentGiant(client) != 0)
        {
            MC_PrintToChat(client, TAG ... "Já tem um gigante humano no BLU. Escolha outro robô.");
            ShowMenu(client);
            return 0;
        }

        g_bWantGiant[client] = giant;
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
        FakeClientCommand(client, "joinclass %s", g_sClassName[cls]);
        if (TF2_GetPlayerClass(client) == cls && IsPlayerAlive(client) && g_bGiant[client] != giant)
        {
            MC_PrintToChat(client, TAG ... "Vale no próximo respawn.");
        }
        MC_PrintToChat(client, TAG ... "Você vai ser %s {skyblue}%s{default}.", giant ? "o {gold}Gigante" : "o robô", g_sClassLabel[cls]);
    }
    return 0;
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
    bool giant = g_bWantGiant[client] && g_iGiantHealth[cls] > 0 && CurrentGiant(client) == 0;
    if (g_bWantGiant[client] && !giant)
    {
        g_bWantGiant[client] = false;
        MC_PrintToChat(client, TAG ... "O gigante é só para %s. Escolha de novo com {gold}!robo{default}.",
            "Scout, Soldier, Pyro, Demoman e Heavy, um por vez");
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
        TF2Attrib_SetByName(client, "max health additive bonus", float(g_iGiantHealth[cls] - g_iBaseHealth[cls]));
        TF2Attrib_SetByName(client, "move speed penalty", 0.5);
        TF2Attrib_SetByName(client, "damage force reduction", 0.5);
        TF2Attrib_SetByName(client, "airblast vulnerability multiplier", 0.5);
        TF2Attrib_SetByName(client, "cannot pick up intelligence", 1.0);
        SetVariantString("1.75");
        AcceptEntityInput(client, "SetModelScale");
        SetEntityHealth(client, g_iGiantHealth[cls]);
        TF2Util_UpdatePlayerSpeed(client);
    }
    else if (g_bGiant[client])
    {
        ClearGiant(client);
    }
}

void ClearGiant(int client)
{
    g_bGiant[client] = false;
    TF2Attrib_RemoveByName(client, "max health additive bonus");
    TF2Attrib_RemoveByName(client, "move speed penalty");
    TF2Attrib_RemoveByName(client, "damage force reduction");
    TF2Attrib_RemoveByName(client, "airblast vulnerability multiplier");
    TF2Attrib_RemoveByName(client, "cannot pick up intelligence");
    SetVariantString("1.0");
    AcceptEntityInput(client, "SetModelScale");
    TF2Util_UpdatePlayerSpeed(client);
}

void ClearRobot(int client)
{
    if (g_bGiant[client])
    {
        ClearGiant(client);
        SetEntityHealth(client, TF2Util_GetEntityMaxHealth(client));
    }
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

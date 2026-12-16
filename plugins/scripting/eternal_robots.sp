// MvM robots that don't all look the same: some of them spawn wearing a hat of their class,
// and some giants get an unusual effect on it. Only stock TF2 items, so players download
// nothing, and only "hat" items, which sit on the head bone every robot model has.
// Robots the mission already dressed up, and the Sentry Buster, are left as they are.

#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
#include <tf2utils>
#undef REQUIRE_PLUGIN
#include <tf2attributes>
#define REQUIRE_PLUGIN

#pragma newdecls required

#define PLUGIN_VERSION "1.0.0"
#define MAX_HATS 2048

static const char g_sClassNames[][] = { "", "scout", "sniper", "soldier", "demoman", "medic", "heavy", "pyro", "spy", "engineer" };

ConVar g_cvChance;
ConVar g_cvGiantUnusual;

ArrayList g_Hats[10];         // defindexes per class
ArrayList g_Misc[10];         // one-region cosmetics that aren't hats, per class
ArrayList g_MiscRegion[10];   // their region
ArrayList g_Unusuals;         // cosmetic unusual effect ids
int g_HatRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_MiscRef[MAXPLAYERS + 1][2];

public Plugin myinfo =
{
    name        = "RedeEternalBR robot variety",
    author      = "holid4y",
    description = "MvM robots spawn with stock hats of their class",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/holid4y/EternalSBR"
};

public void OnPluginStart()
{
    g_cvChance       = CreateConVar("eternal_robot_hat_chance", "0.6", "Chance de um robô nascer de chapéu (0 a 1).", _, true, 0.0, true, 1.0);
    g_cvGiantUnusual = CreateConVar("eternal_robot_giant_unusual", "0.35", "Chance de um robô gigante de chapéu ganhar um efeito unusual (0 a 1).", _, true, 0.0, true, 1.0);
    AutoExecConfig(true, "eternal_robots");

    HookEvent("player_spawn", Event_Spawn);
    HookEvent("player_death", Event_Death);
    for (int i = 0; i <= MaxClients; i++)
    {
        g_MiscRef[i][0] = INVALID_ENT_REFERENCE;
        g_MiscRef[i][1] = INVALID_ENT_REFERENCE;
    }
    LoadHats();
}

void LoadHats()
{
    for (int c = 1; c <= 9; c++)
    {
        delete g_Hats[c];
        g_Hats[c] = new ArrayList();
        delete g_Misc[c];
        g_Misc[c] = new ArrayList();
        delete g_MiscRegion[c];
        g_MiscRegion[c] = new ArrayList(ByteCountToCells(32));
    }
    delete g_Unusuals;
    g_Unusuals = new ArrayList();

    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "configs/eternal_items.cfg");
    KeyValues kv = new KeyValues("eternal");
    if (!kv.ImportFromFile(path))
    {
        LogError("Could not read %s", path);
        delete kv;
        return;
    }

    if (kv.JumpToKey("effects") && kv.JumpToKey("unusual_cosmetic") && kv.GotoFirstSubKey(false))
    {
        char id[16];
        do
        {
            kv.GetSectionName(id, sizeof(id));
            g_Unusuals.Push(StringToInt(id));
        }
        while (kv.GotoNextKey(false));
    }
    kv.Rewind();

    if (kv.JumpToKey("items") && kv.GotoFirstSubKey())
    {
        char key[16], slot[16], regions[96], classes[96], padded[128];
        do
        {
            kv.GetString("s", slot, sizeof(slot));
            kv.GetString("r", regions, sizeof(regions));
            // Exactly one region each, so two picks never fight over the same body part;
            // robots only get "hat" (nothing that replaces or hides the head).
            if (!StrEqual(slot, "cosmetic") || regions[0] == '\0' || StrContains(regions, " ") != -1 || StrContains(regions, ",") != -1)
            {
                continue;
            }
            bool isHat = StrEqual(regions, "hat");
            kv.GetSectionName(key, sizeof(key));
            kv.GetString("c", classes, sizeof(classes));
            FormatEx(padded, sizeof(padded), " %s ", classes);
            for (int c = 1; c <= 9; c++)
            {
                char needle[16];
                FormatEx(needle, sizeof(needle), " %s ", g_sClassNames[c]);
                if (StrContains(padded, needle) == -1)
                {
                    continue;
                }
                if (isHat && g_Hats[c].Length < MAX_HATS)
                {
                    g_Hats[c].Push(StringToInt(key));
                }
                else if (!isHat && g_Misc[c].Length < MAX_HATS)
                {
                    g_Misc[c].Push(StringToInt(key));
                    g_MiscRegion[c].PushString(regions);
                }
            }
        }
        while (kv.GotoNextKey());
    }
    delete kv;
    LogMessage("Robot hats: %d for scouts, %d for heavies, %d unusual effects; %d other scout cosmetics", g_Hats[1].Length, g_Hats[6].Length, g_Unusuals.Length, g_Misc[1].Length);
}

bool IsMvM()
{
    return GameRules_GetProp("m_bPlayingMannVsMachine") != 0;
}

public void Event_Spawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client == 0 || !IsFakeClient(client))
    {
        return;
    }
    RemoveHat(client);
    if (IsMvM() && TF2_GetClientTeam(client) == TFTeam_Blue)
    {
        // The mission hands out its own items right after spawning: look after that.
        CreateTimer(0.4, Timer_Dress, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
    else if (IsMvM() && TF2_GetClientTeam(client) == TFTeam_Red)
    {
        // RED bots in MvM: the cosmetics plugin stays off there (it would dress the robots too).
        CreateTimer(0.5, Timer_DressRed, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
}

public void Event_Death(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client != 0 && IsFakeClient(client))
    {
        RemoveHat(client);
    }
}

public void OnClientDisconnect(int client)
{
    RemoveHat(client);
}

void RemoveHat(int client)
{
    for (int k = 0; k < 2; k++)
    {
        int w = EntRefToEntIndex(g_MiscRef[client][k]);
        g_MiscRef[client][k] = INVALID_ENT_REFERENCE;
        if (w > MaxClients && IsValidEntity(w))
        {
            if (IsClientInGame(client)) TF2_RemoveWearable(client, w);
            else RemoveEntity(w);
        }
    }
    int hat = EntRefToEntIndex(g_HatRef[client]);
    g_HatRef[client] = INVALID_ENT_REFERENCE;
    if (hat > MaxClients && IsValidEntity(hat))
    {
        if (IsClientInGame(client))
        {
            TF2_RemoveWearable(client, hat);
        }
        else
        {
            RemoveEntity(hat);
        }
    }
}

int Wear(int client, int def)
{
    int w = CreateEntityByName("tf_wearable");
    if (w == -1)
    {
        return -1;
    }
    SetEntProp(w, Prop_Send, "m_iItemDefinitionIndex", def);
    SetEntProp(w, Prop_Send, "m_bInitialized", 1);
    SetEntProp(w, Prop_Send, "m_iEntityQuality", 6);
    SetEntProp(w, Prop_Send, "m_iEntityLevel", 1);
    DispatchSpawn(w);
    SetEntProp(w, Prop_Send, "m_bValidatedAttachedEntity", 1);
    TF2Util_EquipPlayerWearable(client, w);
    TF2Util_SetWearableAlwaysValid(w, true);
    return w;
}

bool HasCosmeticWearable(int client)
{
    static const int gameplay[] = { 57, 133, 231, 405, 444, 608, 642, 1101 };
    int count = TF2Util_GetPlayerWearableCount(client);
    char cls[40];
    for (int i = 0; i < count; i++)
    {
        int w = TF2Util_GetPlayerWearable(client, i);
        if (w <= MaxClients || !IsValidEntity(w)) continue;
        GetEntityClassname(w, cls, sizeof(cls));
        if (!StrEqual(cls, "tf_wearable")) continue;
        int def = GetEntProp(w, Prop_Send, "m_iItemDefinitionIndex");
        bool isGameplay = false;
        for (int g = 0; g < sizeof(gameplay); g++)
        {
            if (def == gameplay[g]) { isGameplay = true; break; }
        }
        if (!isGameplay) return true;
    }
    return false;
}

// A RED bot gets a hat and up to two other cosmetics, each on its own body part.
public Action Timer_DressRed(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsPlayerAlive(client) || TF2_GetClientTeam(client) != TFTeam_Red)
    {
        return Plugin_Stop;
    }
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9 || g_Hats[cls] == null || HasCosmeticWearable(client))
    {
        return Plugin_Stop;
    }
    if (g_Hats[cls].Length > 0)
    {
        int hat = Wear(client, g_Hats[cls].Get(GetRandomInt(0, g_Hats[cls].Length - 1)));
        if (hat != -1) g_HatRef[client] = EntIndexToEntRef(hat);
    }
    char first[32], region[32];
    int n = GetRandomInt(1, 2);
    for (int k = 0, tries = 0; k < n && tries < 8 && g_Misc[cls].Length > 0; tries++)
    {
        int i = GetRandomInt(0, g_Misc[cls].Length - 1);
        g_MiscRegion[cls].GetString(i, region, sizeof(region));
        if (k > 0 && StrEqual(region, first))
        {
            continue;
        }
        int w = Wear(client, g_Misc[cls].Get(i));
        if (w == -1)
        {
            break;
        }
        g_MiscRef[client][k] = EntIndexToEntRef(w);
        strcopy(first, sizeof(first), region);
        k++;
    }
    return Plugin_Stop;
}

public Action Timer_Dress(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsPlayerAlive(client) || TF2_GetClientTeam(client) != TFTeam_Blue)
    {
        return Plugin_Stop;
    }

    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9 || g_Hats[cls] == null || g_Hats[cls].Length == 0)
    {
        return Plugin_Stop;
    }

    // Already wearing something from the mission (or a shield/boots): leave it alone.
    if (TF2Util_GetPlayerWearableCount(client) > 0)
    {
        return Plugin_Stop;
    }
    char model[PLATFORM_MAX_PATH];
    // Robots wear their model as the class's custom model; missions with their own models are skipped.
    GetEntPropString(client, Prop_Send, "m_iszCustomModel", model, sizeof(model));
    if (StrContains(model, "sentry_buster", false) != -1 || StrContains(model, "models/bots/", false) != 0)
    {
        return Plugin_Stop;
    }
    if (GetURandomFloat() >= g_cvChance.FloatValue)
    {
        return Plugin_Stop;
    }

    int hat = Wear(client, g_Hats[cls].Get(GetRandomInt(0, g_Hats[cls].Length - 1)));
    if (hat == -1)
    {
        return Plugin_Stop;
    }
    g_HatRef[client] = EntIndexToEntRef(hat);

    bool giant = GetEntProp(client, Prop_Send, "m_bIsMiniBoss") != 0;
    if (giant && g_Unusuals.Length > 0 && LibraryExists("tf2attributes") && GetURandomFloat() < g_cvGiantUnusual.FloatValue)
    {
        TF2Attrib_SetByDefIndex(hat, 134, float(g_Unusuals.Get(GetRandomInt(0, g_Unusuals.Length - 1))));
        SetEntProp(hat, Prop_Send, "m_iEntityQuality", 5);
        TF2Attrib_ClearCache(hat);
    }
    return Plugin_Stop;
}

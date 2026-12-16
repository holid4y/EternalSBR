// Cosmetics the server gives to specific players, on top of their own loadout.
// configs/eternal_gifts.cfg (stays on the server, it holds SteamIDs):
//
//   "gifts"
//   {
//       "[U:1:123456]"
//       {
//           "30835"    "pyro"     // item definition index, class (or "all")
//       }
//   }
//
// It also keeps the VIP list (data/eternal/vips.txt, one steamid64 per line, server only).
// VIPs get the custom1 flag, which opens the VIP effects in !loadout.
//   sm_vip <player|steamid64>    sm_unvip <player|steamid64>    sm_vips
#include <sourcemod>
#include <sdktools>
#include <tf2_stocks>
#include <tf2utils>
#include <morecolors>

#pragma semicolon 1
#pragma newdecls required

native bool Eternal_IsPunished(int client);   // eternal_sentinel, optional

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    MarkNativeAsOptional("Eternal_IsPunished");
    return APLRes_Success;
}

public Plugin myinfo =
{
    name        = "Eternal Gifts",
    author      = "RedeEternalBR",
    description = "Gives chosen players extra cosmetics and keeps the VIP list",
    version     = "1.1",
    url         = "https://github.com/holid4y/EternalSBR"
};

KeyValues g_Gifts = null;
StringMap g_Vips = null;            // steamid64 -> name when added
char g_sVipPath[PLATFORM_MAX_PATH];

public void OnPluginStart()
{
    HookEvent("post_inventory_application", Event_Inventory, EventHookMode_Post);
    RegAdminCmd("sm_gifts_reload", Cmd_Reload, ADMFLAG_CONFIG, "Recarrega o configs/eternal_gifts.cfg.");
    LoadGifts();

    RegAdminCmd("sm_vip", Cmd_Vip, ADMFLAG_ROOT, "sm_vip <jogador|steamid64>: dá VIP.");
    RegAdminCmd("sm_unvip", Cmd_Unvip, ADMFLAG_ROOT, "sm_unvip <jogador|steamid64>: tira o VIP.");
    RegAdminCmd("sm_vips", Cmd_Vips, ADMFLAG_ROOT, "Lista os VIPs.");
    g_Vips = new StringMap();
    BuildPath(Path_SM, g_sVipPath, sizeof(g_sVipPath), "data/eternal/vips.txt");
    LoadVips();
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsClientAuthorized(i))
        {
            OnClientPostAdminCheck(i);
        }
    }
}

// VIPs

void LoadVips()
{
    g_Vips.Clear();
    File file = OpenFile(g_sVipPath, "r");
    if (file == null)
    {
        return;
    }
    char line[128], id[32];
    while (file.ReadLine(line, sizeof(line)))
    {
        TrimString(line);
        int rest = BreakString(line, id, sizeof(id));
        if (id[0] == '\0' || id[0] == '/')
        {
            continue;
        }
        if (rest == -1)
        {
            g_Vips.SetString(id, "");
        }
        else
        {
            g_Vips.SetString(id, line[rest]);
        }
    }
    delete file;
}

void SaveVips()
{
    char dir[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, dir, sizeof(dir), "data/eternal");
    if (!DirExists(dir))
    {
        CreateDirectory(dir, 511);
    }
    File file = OpenFile(g_sVipPath, "w");
    if (file == null)
    {
        LogError("Could not write %s", g_sVipPath);
        return;
    }
    StringMapSnapshot snap = g_Vips.Snapshot();
    char id[32], name[96];
    for (int i = 0; i < snap.Length; i++)
    {
        snap.GetKey(i, id, sizeof(id));
        g_Vips.GetString(id, name, sizeof(name));
        file.WriteLine("%s %s", id, name);
    }
    delete snap;
    delete file;
}

public void OnClientPostAdminCheck(int client)
{
    char id[32];
    if (!IsFakeClient(client) && GetClientAuthId(client, AuthId_SteamID64, id, sizeof(id)) && g_Vips.ContainsKey(id))
    {
        AddUserFlags(client, Admin_Custom1);
    }
}

// A player on the server, or a steamid64 for someone who isn't.
bool ResolveVip(int client, char[] id, int maxlen, char[] name, int namelen, int &target)
{
    char arg[64];
    GetCmdArgString(arg, sizeof(arg));
    StripQuotes(arg);
    TrimString(arg);
    target = 0;
    if (strlen(arg) == 17 && StrContains(arg, "7656") == 0)
    {
        strcopy(id, maxlen, arg);
        strcopy(name, namelen, "");
        for (int i = 1; i <= MaxClients; i++)
        {
            char other[32];
            if (IsClientInGame(i) && GetClientAuthId(i, AuthId_SteamID64, other, sizeof(other)) && StrEqual(other, id))
            {
                target = i;
            }
        }
        return true;
    }
    target = FindTarget(client, arg, true, false);
    if (target == -1 || !GetClientAuthId(target, AuthId_SteamID64, id, maxlen))
    {
        target = 0;
        return false;
    }
    GetClientName(target, name, namelen);
    return true;
}

public Action Cmd_Vip(int client, int args)
{
    char id[32], name[96];
    int target;
    if (args < 1)
    {
        ReplyToCommand(client, "Uso: sm_vip <jogador|steamid64>");
        return Plugin_Handled;
    }
    if (!ResolveVip(client, id, sizeof(id), name, sizeof(name), target))
    {
        return Plugin_Handled;
    }
    g_Vips.SetString(id, name);
    SaveVips();
    if (target > 0)
    {
        AddUserFlags(target, Admin_Custom1);
        MC_PrintToChat(target, "{gold}[RedeEternalBR]{default} Agora você é {gold}VIP{default}! Veja os efeitos no !loadout.");
    }
    LogAction(client, target > 0 ? target : -1, "\"%L\" made %s a VIP", client, id);
    ReplyToCommand(client, "[RedeEternalBR] %s agora é VIP.", name[0] ? name : id);
    return Plugin_Handled;
}

public Action Cmd_Unvip(int client, int args)
{
    char id[32], name[96];
    int target;
    if (args < 1)
    {
        ReplyToCommand(client, "Uso: sm_unvip <jogador|steamid64>");
        return Plugin_Handled;
    }
    if (!ResolveVip(client, id, sizeof(id), name, sizeof(name), target))
    {
        return Plugin_Handled;
    }
    if (!g_Vips.Remove(id))
    {
        ReplyToCommand(client, "[RedeEternalBR] %s não é VIP.", name[0] ? name : id);
        return Plugin_Handled;
    }
    SaveVips();
    if (target > 0)
    {
        RemoveUserFlags(target, Admin_Custom1);
    }
    LogAction(client, target > 0 ? target : -1, "\"%L\" removed VIP from %s", client, id);
    ReplyToCommand(client, "[RedeEternalBR] %s não é mais VIP.", name[0] ? name : id);
    return Plugin_Handled;
}

public Action Cmd_Vips(int client, int args)
{
    StringMapSnapshot snap = g_Vips.Snapshot();
    char id[32], name[96];
    ReplyToCommand(client, "[RedeEternalBR] %d VIP(s):", snap.Length);
    for (int i = 0; i < snap.Length; i++)
    {
        snap.GetKey(i, id, sizeof(id));
        g_Vips.GetString(id, name, sizeof(name));
        ReplyToCommand(client, "  %s %s", id, name);
    }
    delete snap;
    return Plugin_Handled;
}

void LoadGifts()
{
    delete g_Gifts;
    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "configs/eternal_gifts.cfg");
    g_Gifts = new KeyValues("gifts");
    if (FileExists(path) && !g_Gifts.ImportFromFile(path))
    {
        LogError("Could not read %s", path);
    }
}

public Action Cmd_Reload(int client, int args)
{
    LoadGifts();
    ReplyToCommand(client, "[RedeEternalBR] Presentes recarregados.");
    return Plugin_Handled;
}

public void Event_Inventory(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client == 0 || IsFakeClient(client) || IsModeBlu(client)
        || (GetFeatureStatus(FeatureType_Native, "Eternal_IsPunished") == FeatureStatus_Available && Eternal_IsPunished(client)))
    {
        return;
    }

    char auth[32];
    if (!GetClientAuthId(client, AuthId_Steam3, auth, sizeof(auth)))
    {
        return;
    }

    g_Gifts.Rewind();
    if (!g_Gifts.JumpToKey(auth) || !g_Gifts.GotoFirstSubKey(false))
    {
        return;
    }

    char cls[16], def[12];
    TFClassType playerClass = TF2_GetPlayerClass(client);
    do
    {
        g_Gifts.GetSectionName(def, sizeof(def));
        g_Gifts.GetString(NULL_STRING, cls, sizeof(cls), "all");
        if (StrEqual(cls, "all", false) || TF2_GetClass(cls) == playerClass)
        {
            GiveWearable(client, StringToInt(def));
        }
    }
    while (g_Gifts.GotoNextKey(false));
}

void GiveWearable(int client, int defIndex)
{
    int ent = CreateEntityByName("tf_wearable");
    if (ent == -1)
    {
        return;
    }
    SetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex", defIndex);
    SetEntProp(ent, Prop_Send, "m_bInitialized", 1);
    SetEntProp(ent, Prop_Send, "m_iEntityQuality", 6);
    SetEntProp(ent, Prop_Send, "m_iEntityLevel", 1);
    DispatchSpawn(ent);
    TF2Util_EquipPlayerWearable(client, ent);
    // Not in their Steam loadout, so the game would take it off at the next check.
    TF2Util_SetWearableAlwaysValid(ent, true);
}

// The VSH boss (BLU on arena maps) and the Zombie Infection zombies (BLU on zi_ maps) wear what
// their mode gives them; nothing of ours goes on top.
bool IsModeBlu(int client)
{
    if (GetClientTeam(client) != 3)
    {
        return false;
    }
    if (FindEntityByClassname(-1, "tf_logic_arena") != -1)
    {
        return true;
    }
    char map[PLATFORM_MAX_PATH], name[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    GetMapDisplayName(map, name, sizeof(name));
    return StrContains(name, "zi_", false) == 0;
}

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
#include <sourcemod>
#include <sdktools>
#include <tf2_stocks>
#include <tf2utils>

#pragma semicolon 1
#pragma newdecls required

public Plugin myinfo =
{
    name        = "Eternal Gifts",
    author      = "RedeEternalBR",
    description = "Gives chosen players extra cosmetics",
    version     = "1.0",
    url         = "https://github.com/holid4y/EternalSBR"
};

KeyValues g_Gifts = null;

public void OnPluginStart()
{
    HookEvent("post_inventory_application", Event_Inventory, EventHookMode_Post);
    RegAdminCmd("sm_gifts_reload", Cmd_Reload, ADMFLAG_CONFIG, "Reloads configs/eternal_gifts.cfg.");
    LoadGifts();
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
    ReplyToCommand(client, "[RedeEternalBR] Gifts reloaded.");
    return Plugin_Handled;
}

public void Event_Inventory(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client == 0 || IsFakeClient(client))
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

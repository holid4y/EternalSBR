// Loadouts on RedeEternalBR: any weapon or cosmetic from the game, per class, saved between visits.
//
//   !items [nome]   pick items by slot, or search by name (Portuguese or English)
//   !loadout        see what this class has, take items off; VIPs and admins also pick
//                   unusual effects, Australium, professional killstreaks and paint
//
// VIP is the custom1 flag (eternal_gifts hands it out with sm_vip), or the "eternal_vip"
// override. The effects need tf2attributes; without it the VIP options just don't show.
//
// The item list (configs/eternal_items.cfg) comes from the server's items_game.txt through
// scripts/items-export.py. Items are handed out on every resupply, like the game's own.

#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <tf2>
#include <tf2_stocks>
#include <clientprefs>
#include <morecolors>
#include <tf2utils>
#undef REQUIRE_PLUGIN
#include <tf2attributes>

#define EF_NODRAW (1 << 5)
#define REQUIRE_PLUGIN

native bool Eternal_IsPunished(int client);   // eternal_sentinel: frogs and frozen cheaters

#pragma newdecls required

#define PLUGIN_VERSION "1.0.0"
#define TAG "{gold}[RedeEternalBR]{default} "

#define SLOTS 4          // primary, secondary, melee, watch
#define COSMETICS 4

static const char g_sSlots[SLOTS][] = { "primary", "secondary", "melee", "pda2" };
static const char g_sSlotTitles[SLOTS][] = { "Primária", "Secundária", "Corpo a corpo", "Relógio" };
static const int g_LoadoutSlot[SLOTS] = { 0, 1, 2, 6 };

static const char g_sClassNames[][] = { "", "scout", "sniper", "soldier", "demoman", "medic", "heavy", "pyro", "spy", "engineer" };
static const char g_sClassTitles[][] = { "", "Scout", "Sniper", "Soldier", "Demoman", "Medic", "Heavy", "Pyro", "Spy", "Engineer" };

enum struct Item
{
    int def;
    char name[64];
    char nameEn[64];
    char slot[12];
    char classes[96];
    char overrides[96];
    char ent[40];
    char regions[96];
    bool australium;
    bool medieval;
}

// VIP effect groups, as items-export.py writes them.
enum
{
    Fx_UnusualCosmetic = 0,
    Fx_UnusualWeapon,
    Fx_Sheen,
    Fx_Killstreaker,
    Fx_Paint,
    Fx_Count
}
static const char g_sFxGroups[Fx_Count][] = { "unusual_cosmetic", "unusual_weapon", "sheen", "killstreaker", "paint" };
static const char g_sFxTitles[Fx_Count][] = { "Efeito unusual", "Efeito unusual", "Brilho de killstreak", "Efeito de killstreak", "Tinta" };

enum struct Effect
{
    char value[24];      // attribute value; paints are "rgb rgb2"
    char name[64];
}
ArrayList g_Fx[Fx_Count];

// Per weapon slot: unusual, australium, sheen, killstreaker. Per cosmetic: unusual, paint.
// Paints are kept as their position in the list + 1, 0 = none.
#define WFX 4
#define CFX 2
int g_WeaponFx[MAXPLAYERS + 1][10][SLOTS][WFX];
int g_CosmeticFx[MAXPLAYERS + 1][10][COSMETICS][CFX];
Cookie g_CookieWeaponFx[10];

// Recoloured Australium from configs/eternal_aussie.cfg, if the server has one (it doesn't now:
// the extra models made every first download much longer). 0 off, 1 gold, 2 and up a colour.
#define MAX_AUSSIE 8
int g_AussieCount;
char g_AussieTitle[MAX_AUSSIE][32];
StringMap g_AussieModels[MAX_AUSSIE];
Cookie g_CookieCosmeticFx[10];

// The item the effect menus are about.
bool g_FxIsWeapon[MAXPLAYERS + 1];
int g_FxSlot[MAXPLAYERS + 1];
int g_FxGroup[MAXPLAYERS + 1];

ArrayList g_Items;        // sorted by name
StringMap g_ByDef;        // defindex -> index in g_Items

Cookie g_Cookie[10];
int g_Weapon[MAXPLAYERS + 1][10][SLOTS];
int g_Cosmetic[MAXPLAYERS + 1][10][COSMETICS];

// MvM: upgrades bought on weapons from !items. The game takes those weapons away on every respawn and
// ours comes back as a new one, so what was bought is kept here and put back. As in the game, a lost
// wave goes back to what people had when it started.
#define MAX_UPGRADES 48
enum struct Bought
{
    int n;
    int id[MAX_UPGRADES];
    float value[MAX_UPGRADES];
}
StringMap g_Bought;        // "steamid class item" -> Bought
StringMap g_WaveStart;     // the same when the wave started
int g_iWave;
bool g_bBoughtTimer;

// What the open item menu is showing.
int g_MenuSlot[MAXPLAYERS + 1];          // 0..SLOTS-1 weapons, SLOTS = cosmetics, -1 = search
char g_MenuSearch[MAXPLAYERS + 1][64];

public Plugin myinfo =
{
    name        = "RedeEternalBR loadouts",
    author      = "holid4y",
    description = "!items and !loadout: pick any weapon or cosmetic per class",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/holid4y/EternalSBR"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    MarkNativeAsOptional("Eternal_IsPunished");
    return APLRes_Success;
}

// A frog keeps no weapons, so it gets nothing from its loadout either.
bool IsPunished(int client)
{
    return GetFeatureStatus(FeatureType_Native, "Eternal_IsPunished") == FeatureStatus_Available && Eternal_IsPunished(client);
}

void EnsureBoughtTimer()
{
    if (g_Bought == null)
    {
        g_Bought = new StringMap();
    }
    if (g_WaveStart == null)
    {
        g_WaveStart = new StringMap();
    }
    if (!g_bBoughtTimer && GameRules_GetProp("m_bPlayingMannVsMachine"))
    {
        g_bBoughtTimer = true;
        CreateTimer(1.0, Timer_Bought, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }
}

public void OnMapStart()
{
    LoadAussie();
    delete g_Bought;
    delete g_WaveStart;
    g_Bought = new StringMap();
    g_WaveStart = new StringMap();
    g_iWave = 0;
    g_bBoughtTimer = false;
    EnsureBoughtTimer();
}

public void OnConfigsExecuted()
{
    EnsureBoughtTimer();
}

bool BoughtKey(int client, int cls, int def, char[] key, int len)
{
    char id[32];
    if (!GetClientAuthId(client, AuthId_Steam2, id, sizeof(id)))
    {
        return false;
    }
    Format(key, len, "%s %d %d", id, cls, def);
    return true;
}

// The looks the loadout itself puts on a weapon (ApplyWeaponFx).
bool IsFxAttribute(int id)
{
    return id == 134 || id == 542 || id == 2013 || id == 2014 || id == 2022 || id == 2025 || id == 2027;
}

public Action Timer_Bought(Handle timer)
{
    // not between the end of a lost wave and the respawn: they still hold what they bought in it
    RoundState state = GameRules_GetRoundState();
    if (state != RoundState_RoundRunning && state != RoundState_BetweenRounds)
    {
        return Plugin_Continue;
    }
    Item item;
    char key[64];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || !IsPlayerAlive(i) || GetClientTeam(i) != 2)
        {
            continue;
        }
        int cls = view_as<int>(TF2_GetPlayerClass(i));
        for (int s = 0; s < SLOTS; s++)
        {
            if (!GetItem(g_Weapon[i][cls][s], item))
            {
                continue;
            }
            int ent = TF2Util_GetPlayerLoadoutEntity(i, g_LoadoutSlot[s]);
            if (ent == -1 || GetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex") != item.def || !BoughtKey(i, cls, item.def, key, sizeof(key)))
            {
                continue;
            }
            Bought up;
            int ids[MAX_UPGRADES];
            int n = TF2Attrib_ListDefIndices(ent, ids, sizeof(ids));
            for (int a = 0; a < n && a < sizeof(ids); a++)
            {
                Address attrib = TF2Attrib_GetByDefIndex(ent, ids[a]);
                if (attrib != Address_Null && !IsFxAttribute(ids[a]))
                {
                    up.id[up.n] = ids[a];
                    up.value[up.n++] = TF2Attrib_GetValue(attrib);
                }
            }
            g_Bought.SetArray(key, up, sizeof(up));
        }
    }
    return Plugin_Continue;
}

void PutBackUpgrades(int client, int cls, int def, int ent)
{
    char key[64];
    Bought up;
    if (!GameRules_GetProp("m_bPlayingMannVsMachine") || GetClientTeam(client) != 2 || g_Bought == null
        || !BoughtKey(client, cls, def, key, sizeof(key)) || !g_Bought.GetArray(key, up, sizeof(up)) || up.n == 0)
    {
        return;
    }
    for (int i = 0; i < up.n; i++)
    {
        TF2Attrib_SetByDefIndex(ent, up.id[i], up.value[i]);
    }
    TF2Attrib_ClearCache(ent);
    if (HasEntProp(ent, Prop_Send, "m_iClip1") && GetEntProp(ent, Prop_Send, "m_iClip1") > 0)
    {
        SetEntProp(ent, Prop_Send, "m_iClip1", TF2Util_GetWeaponMaxClip(ent));
    }
}

int CurrentWave()
{
    int res = FindEntityByClassname(-1, "tf_objective_resource");
    return res == -1 ? 0 : GetEntProp(res, Prop_Send, "m_nMannVsMachineWaveCount");
}

public void Event_WaveBegin(Event event, const char[] name, bool dontBroadcast)
{
    Timer_Bought(null);
    delete g_WaveStart;
    g_WaveStart = g_Bought.Clone();
    g_iWave = CurrentWave();
}

public void Event_WaveFailed(Event event, const char[] name, bool dontBroadcast)
{
    delete g_Bought;
    g_Bought = g_WaveStart.Clone();
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    // the mission started over, and so did everyone's money
    if (g_iWave > 0 && CurrentWave() < g_iWave)
    {
        g_Bought.Clear();
        g_WaveStart.Clear();
        g_iWave = 0;
    }
}

void LoadAussie()
{
    for (int i = 0; i < g_AussieCount; i++)
    {
        delete g_AussieModels[i];
    }
    g_AussieCount = 0;

    char path[PLATFORM_MAX_PATH], key[PLATFORM_MAX_PATH], value[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "configs/eternal_aussie.cfg");
    KeyValues kv = new KeyValues("eternal_aussie");
    if (!kv.ImportFromFile(path) || !kv.GotoFirstSubKey())
    {
        delete kv;
        return;
    }
    do
    {
        int c = g_AussieCount++;
        kv.GetString("title", g_AussieTitle[c], sizeof(g_AussieTitle[]));
        g_AussieModels[c] = new StringMap();
        if (kv.JumpToKey("models"))
        {
            if (kv.GotoFirstSubKey(false))
            {
                do
                {
                    kv.GetSectionName(key, sizeof(key));
                    kv.GetString(NULL_STRING, value, sizeof(value));
                    g_AussieModels[c].SetString(key, value);
                    PrecacheModel(value);
                }
                while (kv.GotoNextKey(false));
                kv.GoBack();
            }
            kv.GoBack();
        }
        if (kv.JumpToKey("files"))
        {
            if (kv.GotoFirstSubKey(false))
            {
                do
                {
                    kv.GetString(NULL_STRING, value, sizeof(value));
                    // not used by any TF2 client today, and every file slows a first join
                    if (StrContains(value, ".dx80.vtx") == -1 && StrContains(value, ".sw.vtx") == -1)
                    {
                        AddFileToDownloadsTable(value);
                    }
                }
                while (kv.GotoNextKey(false));
                kv.GoBack();
            }
            kv.GoBack();
        }
    }
    while (g_AussieCount < MAX_AUSSIE && kv.GotoNextKey());
    delete kv;
}

void AussieName(int value, char[] name, int maxlen)
{
    if (value <= 0)
    {
        strcopy(name, maxlen, "não");
    }
    else if (value - 2 >= 0 && value - 2 < g_AussieCount)
    {
        strcopy(name, maxlen, g_AussieTitle[value - 2]);
    }
    else
    {
        strcopy(name, maxlen, "dourado");
    }
}

// Weapons that got a colour: entity -> colour + 1.
int g_WeaponAussie[2049];
// What is shown in place of the active weapon, per player.
int g_AussieView[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_AussieArms[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_AussieWorld[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_AussieHidden[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };

void ApplyAussieColour(int ent, int colour)
{
    char swap[PLATFORM_MAX_PATH];
    g_WeaponAussie[ent] = colour + 1;
    if (!AussieModelFor(ent, swap, sizeof(swap)))
    {
        g_WeaponAussie[ent] = 0;
    }
}

bool AussieModelFor(int weapon, char[] swap, int maxlen)
{
    int colour = g_WeaponAussie[weapon] - 1;
    if (colour < 0 || colour >= g_AussieCount)
    {
        return false;
    }
    char model[PLATFORM_MAX_PATH];
    GetEntPropString(weapon, Prop_Data, "m_ModelName", model, sizeof(model));
    for (int i = 0; model[i] != '\0'; i++)
    {
        model[i] = CharToLower(model[i]);
    }
    return g_AussieModels[colour].GetString(model, swap, maxlen);
}

public void OnEntityDestroyed(int entity)
{
    if (entity > 0 && entity < sizeof(g_WeaponAussie))
    {
        g_WeaponAussie[entity] = 0;
    }
}

public void OnClientPutInServer(int client)
{
    SDKHook(client, SDKHook_WeaponSwitchPost, OnWeaponSwitchPost);
}

public void OnWeaponSwitchPost(int client, int weapon)
{
    UpdateAussieView(client);
}

public void Event_DeathAussie(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client != 0 && !(event.GetInt("death_flags") & 32))   // 32: feign death
    {
        DetachAussie(client);
    }
}

public void Event_TeamAussie(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client != 0)
    {
        DetachAussie(client);
    }
}

// The weapon you hold in first person is drawn by the client on top of the viewmodel, from the
// item's own model, so a server-side model swap only shows to others. Instead the real
// viewmodel is hidden and the arms and the coloured weapon go on it as viewmodel wearables, and
// in third person a wearable with the coloured model covers the invisible weapon.
void UpdateAussieView(int client)
{
    DetachAussie(client);
    if (!IsClientInGame(client) || !IsPlayerAlive(client) || IsModeBlu(client))
    {
        return;
    }
    int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    char model[PLATFORM_MAX_PATH], arms[PLATFORM_MAX_PATH];
    if (weapon <= MaxClients || !IsValidEntity(weapon) || !AussieModelFor(weapon, model, sizeof(model)))
    {
        return;
    }
    ArmModel(client, arms, sizeof(arms));
    PrecacheModel(arms);

    g_AussieArms[client] = Wear(client, "tf_wearable_vm", arms);
    g_AussieView[client] = Wear(client, "tf_wearable_vm", model);
    g_AussieWorld[client] = Wear(client, "tf_wearable", model);

    int view = GetEntPropEnt(client, Prop_Send, "m_hViewModel");
    if (view > MaxClients && IsValidEntity(view))
    {
        SetEntProp(view, Prop_Send, "m_fEffects", GetEntProp(view, Prop_Send, "m_fEffects") | EF_NODRAW);
    }
    SetEntityRenderMode(weapon, RENDER_TRANSCOLOR);
    SetEntityRenderColor(weapon, 255, 255, 255, 0);
    g_AussieHidden[client] = EntIndexToEntRef(weapon);
}

void DetachAussie(int client)
{
    bool had = false;
    int refs[3];
    refs[0] = g_AussieArms[client];
    refs[1] = g_AussieView[client];
    refs[2] = g_AussieWorld[client];
    for (int i = 0; i < sizeof(refs); i++)
    {
        if (refs[i] != INVALID_ENT_REFERENCE && refs[i] != 0)
        {
            had = true;
        }
        int ent = EntRefToEntIndex(refs[i]);
        if (ent > MaxClients && IsClientInGame(client))
        {
            TF2_RemoveWearable(client, ent);
        }
    }
    g_AussieArms[client] = g_AussieView[client] = g_AussieWorld[client] = INVALID_ENT_REFERENCE;

    if (g_AussieHidden[client] != INVALID_ENT_REFERENCE && g_AussieHidden[client] != 0)
    {
        had = true;
    }
    int weapon = EntRefToEntIndex(g_AussieHidden[client]);
    if (weapon > MaxClients)
    {
        SetEntityRenderMode(weapon, RENDER_NORMAL);
        SetEntityRenderColor(weapon, 255, 255, 255, 255);
    }
    g_AussieHidden[client] = INVALID_ENT_REFERENCE;

    if (had && IsClientInGame(client))
    {
        int view = GetEntPropEnt(client, Prop_Send, "m_hViewModel");
        if (view > MaxClients && IsValidEntity(view))
        {
            SetEntProp(view, Prop_Send, "m_fEffects", GetEntProp(view, Prop_Send, "m_fEffects") & ~EF_NODRAW);
        }
    }
}

// Item 65535 (none): tf2_modelmanager leaves these alone when it hides cosmetics.
int Wear(int client, const char[] classname, const char[] model)
{
    int ent = CreateEntityByName(classname);
    if (ent == -1)
    {
        return INVALID_ENT_REFERENCE;
    }
    SetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex", 65535);
    DispatchSpawn(ent);
    SetEntityModel(ent, model);
    TF2Util_EquipPlayerWearable(client, ent);
    TF2Util_SetWearableAlwaysValid(ent, true);
    return EntIndexToEntRef(ent);
}

void ArmModel(int client, char[] out, int maxlen)
{
    static const char arms[][] =
    {
        "",
        "models/weapons/c_models/c_scout_arms.mdl",
        "models/weapons/c_models/c_sniper_arms.mdl",
        "models/weapons/c_models/c_soldier_arms.mdl",
        "models/weapons/c_models/c_demo_arms.mdl",
        "models/weapons/c_models/c_medic_arms.mdl",
        "models/weapons/c_models/c_heavy_arms.mdl",
        "models/weapons/c_models/c_pyro_arms.mdl",
        "models/weapons/c_models/c_spy_arms.mdl",
        "models/weapons/c_models/c_engineer_arms.mdl"
    };
    TFClassType cls = TF2_GetPlayerClass(client);
    int melee = GetPlayerWeaponSlot(client, TFWeaponSlot_Melee);
    if (cls == TFClass_Engineer && melee != -1 && GetEntProp(melee, Prop_Send, "m_iItemDefinitionIndex") == 142)
    {
        strcopy(out, maxlen, "models/weapons/c_models/c_engineer_gunslinger.mdl");
        return;
    }
    strcopy(out, maxlen, arms[view_as<int>(cls)]);
}

public void OnPluginStart()
{
    RegConsoleCmd("sm_items", Cmd_Items, "Escolher armas e cosméticos: !items [nome]");
    RegConsoleCmd("sm_itens", Cmd_Items, "Escolher armas e cosméticos: !itens [nome]");
    RegConsoleCmd("sm_loadout", Cmd_Loadout, "Ver e tirar os itens do seu loadout.");
    RegAdminCmd("sm_items_reload", Cmd_Reload, ADMFLAG_CONFIG, "Recarrega o configs/eternal_items.cfg.");

    char name[32];
    for (int c = 1; c <= 9; c++)
    {
        FormatEx(name, sizeof(name), "eternal_loadout_%s", g_sClassNames[c]);
        g_Cookie[c] = new Cookie(name, "Loadout da RedeEternalBR", CookieAccess_Private);
        FormatEx(name, sizeof(name), "eternal_fx_w_%s", g_sClassNames[c]);
        g_CookieWeaponFx[c] = new Cookie(name, "Efeitos VIP das armas", CookieAccess_Private);
        FormatEx(name, sizeof(name), "eternal_fx_c_%s", g_sClassNames[c]);
        g_CookieCosmeticFx[c] = new Cookie(name, "Efeitos VIP dos cosméticos", CookieAccess_Private);
    }

    HookEvent("post_inventory_application", Event_Inventory, EventHookMode_Post);
    HookEvent("mvm_begin_wave", Event_WaveBegin);
    HookEvent("mvm_wave_failed", Event_WaveFailed);
    HookEvent("teamplay_round_start", Event_RoundStart);
    HookEvent("player_death", Event_DeathAussie);
    HookEvent("player_team", Event_TeamAussie);
    g_Bought = new StringMap();
    g_WaveStart = new StringMap();
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
        }
    }
    g_ByDef = new StringMap();
    LoadItems();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && AreClientCookiesCached(i))
        {
            OnClientCookiesCached(i);
        }
    }
}

void LoadItems()
{
    delete g_Items;
    g_Items = new ArrayList(sizeof(Item));
    g_ByDef.Clear();
    for (int g = 0; g < Fx_Count; g++)
    {
        delete g_Fx[g];
        g_Fx[g] = new ArrayList(sizeof(Effect));
    }

    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "configs/eternal_items.cfg");
    KeyValues kv = new KeyValues("eternal");
    if (!kv.ImportFromFile(path))
    {
        LogError("Could not read %s (run scripts/items-export.py)", path);
        delete kv;
        return;
    }

    Effect fx;
    if (kv.JumpToKey("effects"))
    {
        for (int g = 0; g < Fx_Count; g++)
        {
            if (kv.JumpToKey(g_sFxGroups[g]))
            {
                if (kv.GotoFirstSubKey(false))
                {
                    do
                    {
                        kv.GetSectionName(fx.value, sizeof(fx.value));
                        kv.GetString(NULL_STRING, fx.name, sizeof(fx.name));
                        g_Fx[g].PushArray(fx);
                    }
                    while (kv.GotoNextKey(false));
                    kv.GoBack();
                }
                kv.GoBack();
            }
        }
        kv.GoBack();
    }

    if (!kv.JumpToKey("items") || !kv.GotoFirstSubKey())
    {
        LogError("No items in %s", path);
        delete kv;
        return;
    }

    Item item;
    char key[16];
    do
    {
        kv.GetSectionName(key, sizeof(key));
        item.def = StringToInt(key);
        kv.GetString("n", item.name, sizeof(item.name));
        kv.GetString("en", item.nameEn, sizeof(item.nameEn));
        kv.GetString("s", item.slot, sizeof(item.slot));
        kv.GetString("c", item.classes, sizeof(item.classes));
        kv.GetString("o", item.overrides, sizeof(item.overrides));
        kv.GetString("e", item.ent, sizeof(item.ent));
        kv.GetString("r", item.regions, sizeof(item.regions));
        item.australium = kv.GetNum("au") == 1;
        item.medieval = kv.GetNum("m") == 1;
        g_ByDef.SetValue(key, g_Items.PushArray(item));
    }
    while (kv.GotoNextKey());
    delete kv;
    LogMessage("Loaded %d items, %d unusual effects, %d paints", g_Items.Length, g_Fx[Fx_UnusualCosmetic].Length, g_Fx[Fx_Paint].Length);
}

public Action Cmd_Reload(int client, int args)
{
    LoadItems();
    ReplyToCommand(client, "[RedeEternalBR] %d itens carregados.", g_Items.Length);
    return Plugin_Handled;
}

bool GetItem(int def, Item item)
{
    char key[16];
    int index;
    IntToString(def, key, sizeof(key));
    if (def <= 0 || !g_ByDef.GetValue(key, index))
    {
        return false;
    }
    g_Items.GetArray(index, item);
    return true;
}

// The slot this item takes for that class (-1 = can't use it), SLOTS = cosmetic.
int SlotFor(Item item, int cls)
{
    char name[16];
    FormatEx(name, sizeof(name), "%s", g_sClassNames[cls]);
    if (!HasWord(item.classes, name))
    {
        return -1;
    }
    if (StrEqual(item.slot, "cosmetic"))
    {
        return SLOTS;
    }

    char slot[12];
    strcopy(slot, sizeof(slot), item.slot);
    FormatEx(name, sizeof(name), "%s=", g_sClassNames[cls]);
    int at = StrContains(item.overrides, name);
    if (at != -1)
    {
        strcopy(slot, sizeof(slot), item.overrides[at + strlen(name)]);
        int space = FindCharInString(slot, ' ');
        if (space != -1)
        {
            slot[space] = '\0';
        }
    }
    for (int i = 0; i < SLOTS; i++)
    {
        if (StrEqual(slot, g_sSlots[i]))
        {
            return i;
        }
    }
    return -1;
}

bool HasWord(const char[] list, const char[] word)
{
    char padded[128], needle[32];
    FormatEx(padded, sizeof(padded), " %s ", list);
    FormatEx(needle, sizeof(needle), " %s ", word);
    return StrContains(padded, needle) != -1;
}

// Saving

public void OnClientCookiesCached(int client)
{
    char value[128], parts[2][64], nums[COSMETICS][12];
    for (int c = 1; c <= 9; c++)
    {
        for (int s = 0; s < SLOTS; s++)
        {
            g_Weapon[client][c][s] = 0;
        }
        for (int s = 0; s < COSMETICS; s++)
        {
            g_Cosmetic[client][c][s] = 0;
        }

        LoadFx(client, c);
        g_Cookie[c].Get(client, value, sizeof(value));
        if (value[0] == '\0')
        {
            continue;
        }
        ExplodeString(value, "|", parts, sizeof(parts), sizeof(parts[]));
        int n = ExplodeString(parts[0], ",", nums, sizeof(nums), sizeof(nums[]));
        for (int s = 0; s < n && s < SLOTS; s++)
        {
            g_Weapon[client][c][s] = StringToInt(nums[s]);
        }
        n = ExplodeString(parts[1], ",", nums, sizeof(nums), sizeof(nums[]));
        for (int s = 0; s < n && s < COSMETICS; s++)
        {
            g_Cosmetic[client][c][s] = StringToInt(nums[s]);
        }
    }
}

// "u.a.s.k,..." for weapons and "u.p,..." for cosmetics.
void LoadFx(int client, int cls)
{
    char value[128], entries[COSMETICS][32], parts[WFX][12];
    g_CookieWeaponFx[cls].Get(client, value, sizeof(value));
    int n = value[0] ? ExplodeString(value, ",", entries, sizeof(entries), sizeof(entries[])) : 0;
    for (int s = 0; s < SLOTS; s++)
    {
        for (int f = 0; f < WFX; f++)
        {
            g_WeaponFx[client][cls][s][f] = 0;
        }
        if (s < n)
        {
            int m = ExplodeString(entries[s], ".", parts, sizeof(parts), sizeof(parts[]));
            for (int f = 0; f < m && f < WFX; f++)
            {
                g_WeaponFx[client][cls][s][f] = StringToInt(parts[f]);
            }
        }
    }

    g_CookieCosmeticFx[cls].Get(client, value, sizeof(value));
    n = value[0] ? ExplodeString(value, ",", entries, sizeof(entries), sizeof(entries[])) : 0;
    for (int s = 0; s < COSMETICS; s++)
    {
        for (int f = 0; f < CFX; f++)
        {
            g_CosmeticFx[client][cls][s][f] = 0;
        }
        if (s < n)
        {
            int m = ExplodeString(entries[s], ".", parts, sizeof(parts), sizeof(parts[]));
            for (int f = 0; f < m && f < CFX; f++)
            {
                g_CosmeticFx[client][cls][s][f] = StringToInt(parts[f]);
            }
        }
    }
}

void Save(int client, int cls)
{
    if (!AreClientCookiesCached(client))
    {
        return;
    }
    char value[128];
    FormatEx(value, sizeof(value), "%d,%d,%d,%d|%d,%d,%d,%d",
        g_Weapon[client][cls][0], g_Weapon[client][cls][1], g_Weapon[client][cls][2], g_Weapon[client][cls][3],
        g_Cosmetic[client][cls][0], g_Cosmetic[client][cls][1], g_Cosmetic[client][cls][2], g_Cosmetic[client][cls][3]);
    g_Cookie[cls].Set(client, value);

    char fx[100];
    FormatEx(fx, sizeof(fx), "%d.%d.%d.%d,%d.%d.%d.%d,%d.%d.%d.%d,%d.%d.%d.%d",
        g_WeaponFx[client][cls][0][0], g_WeaponFx[client][cls][0][1], g_WeaponFx[client][cls][0][2], g_WeaponFx[client][cls][0][3],
        g_WeaponFx[client][cls][1][0], g_WeaponFx[client][cls][1][1], g_WeaponFx[client][cls][1][2], g_WeaponFx[client][cls][1][3],
        g_WeaponFx[client][cls][2][0], g_WeaponFx[client][cls][2][1], g_WeaponFx[client][cls][2][2], g_WeaponFx[client][cls][2][3],
        g_WeaponFx[client][cls][3][0], g_WeaponFx[client][cls][3][1], g_WeaponFx[client][cls][3][2], g_WeaponFx[client][cls][3][3]);
    g_CookieWeaponFx[cls].Set(client, fx);
    FormatEx(fx, sizeof(fx), "%d.%d,%d.%d,%d.%d,%d.%d",
        g_CosmeticFx[client][cls][0][0], g_CosmeticFx[client][cls][0][1], g_CosmeticFx[client][cls][1][0], g_CosmeticFx[client][cls][1][1],
        g_CosmeticFx[client][cls][2][0], g_CosmeticFx[client][cls][2][1], g_CosmeticFx[client][cls][3][0], g_CosmeticFx[client][cls][3][1]);
    g_CookieCosmeticFx[cls].Set(client, fx);
}

bool IsVip(int client)
{
    return (GetUserFlagBits(client) & (ADMFLAG_ROOT | ADMFLAG_GENERIC | ADMFLAG_CUSTOM1)) != 0
        || CheckCommandAccess(client, "eternal_vip", ADMFLAG_CUSTOM1, true);
}

bool CanUseFx()
{
    return LibraryExists("tf2attributes");
}

// Effects only show up for VIPs, so someone who loses VIP keeps the items without the extras.
void ApplyWeaponFx(int client, int cls, int slot, int ent)
{
    if (ent > 0 && ent < sizeof(g_WeaponAussie))
    {
        g_WeaponAussie[ent] = 0;   // the weapon may be the same entity as before
    }
    if (ent == -1 || !CanUseFx() || !IsVip(client))
    {
        return;
    }
    int unusual = g_WeaponFx[client][cls][slot][0];
    bool australium = g_WeaponFx[client][cls][slot][1] != 0;
    int sheen = g_WeaponFx[client][cls][slot][2];
    int killstreaker = g_WeaponFx[client][cls][slot][3];

    if (australium)
    {
        TF2Attrib_SetByDefIndex(ent, 2027, 1.0);   // is australium item
        TF2Attrib_SetByDefIndex(ent, 2022, 1.0);   // loot rarity
        TF2Attrib_SetByDefIndex(ent, 542, 1.0);    // item style override: the gold one
        SetEntProp(ent, Prop_Send, "m_iEntityQuality", 11);
        int colour = g_WeaponFx[client][cls][slot][1] - 2;
        if (colour >= 0 && colour < g_AussieCount)
        {
            ApplyAussieColour(ent, colour);
        }
    }
    if (unusual > 0)
    {
        TF2Attrib_SetByDefIndex(ent, 134, float(unusual));
        SetEntProp(ent, Prop_Send, "m_iEntityQuality", 5);
    }
    if (sheen > 0 || killstreaker > 0)
    {
        TF2Attrib_SetByDefIndex(ent, 2025, killstreaker > 0 ? 3.0 : 2.0);   // professional / specialized
        if (sheen > 0)
        {
            TF2Attrib_SetByDefIndex(ent, 2014, float(sheen));
        }
        if (killstreaker > 0)
        {
            TF2Attrib_SetByDefIndex(ent, 2013, float(killstreaker));
        }
    }
    TF2Attrib_ClearCache(ent);
}

void ApplyCosmeticFx(int client, int cls, int slot, int ent)
{
    if (ent == -1 || !CanUseFx() || !IsVip(client))
    {
        return;
    }
    int unusual = g_CosmeticFx[client][cls][slot][0];
    int paint = g_CosmeticFx[client][cls][slot][1];
    if (unusual > 0)
    {
        TF2Attrib_SetByDefIndex(ent, 134, float(unusual));
        SetEntProp(ent, Prop_Send, "m_iEntityQuality", 5);
    }
    if (paint > 0 && paint <= g_Fx[Fx_Paint].Length)
    {
        Effect fx;
        g_Fx[Fx_Paint].GetArray(paint - 1, fx);
        char rgb[2][12];
        ExplodeString(fx.value, " ", rgb, sizeof(rgb), sizeof(rgb[]));
        TF2Attrib_SetByDefIndex(ent, 142, float(StringToInt(rgb[0])));
        TF2Attrib_SetByDefIndex(ent, 261, float(StringToInt(rgb[1][0] ? rgb[1] : rgb[0])));
    }
    TF2Attrib_ClearCache(ent);
}

// Handing items out

public void Event_Inventory(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client != 0 && !IsFakeClient(client) && !IsPunished(client))
    {
        // After the game and the other plugins are done with the inventory.
        RequestFrame(Frame_Apply, GetClientUserId(client));
    }
}

public void Frame_Apply(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client != 0 && IsClientInGame(client) && IsPlayerAlive(client) && !IsPunished(client))
    {
        Apply(client);
        UpdateAussieView(client);
    }
}

void Apply(int client)
{
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        return;
    }

    // Versus Saxton Hale (arena maps): the boss is left alone, and everyone else only gets
    // cosmetics, since VSH rebalances the weapons of each class itself.
    bool arena = FindEntityByClassname(-1, "tf_logic_arena") != -1;
    if (IsModeBlu(client))
    {
        return;
    }

    Item item;
    bool changed = false;
    // Medieval allows melee, watches and items marked allowed_in_medieval_mode in items_game.txt.
    bool medieval = GameRules_GetProp("m_bPlayingMedieval") != 0;
    for (int s = 0; s < SLOTS && !arena; s++)
    {
        if (GetItem(g_Weapon[client][cls][s], item) && SlotFor(item, cls) == s && (!medieval || item.medieval || s >= 2))
        {
            ApplyWeaponFx(client, cls, s, GiveWeapon(client, cls, s, item, changed));
        }
    }

    for (int s = 0; s < COSMETICS; s++)
    {
        if (GetItem(g_Cosmetic[client][cls][s], item) && SlotFor(item, cls) == SLOTS)
        {
            RemoveClashing(client, item);
            ApplyCosmeticFx(client, cls, s, GiveWearable(client, item.def));
        }
    }

    if (changed)
    {
        int active = GetPlayerWeaponSlot(client, 0);
        if (active == -1)
        {
            active = GetPlayerWeaponSlot(client, 1);
        }
        if (active == -1)
        {
            active = GetPlayerWeaponSlot(client, 2);
        }
        if (active != -1)
        {
            char cname[64];
            GetEntityClassname(active, cname, sizeof(cname));
            FakeClientCommandEx(client, "use %s", cname);
        }
    }
}

// Returns the entity that now holds the item (-1 if it couldn't be made).
int GiveWeapon(int client, int cls, int slot, Item item, bool &changed)
{
    int old = TF2Util_GetPlayerLoadoutEntity(client, g_LoadoutSlot[slot]);
    if (old != -1 && IsValidEntity(old) && GetEntProp(old, Prop_Send, "m_iItemDefinitionIndex") == item.def)
    {
        return old;
    }

    char cname[64];
    TranslateClassname(item.ent, cls, cname, sizeof(cname));
    int ent = CreateEntityByName(cname);
    if (ent == -1)
    {
        LogError("Could not create %s for item %d", cname, item.def);
        return -1;
    }

    if (old != -1 && IsValidEntity(old))
    {
        if (TF2Util_IsEntityWearable(old))
        {
            TF2_RemoveWearable(client, old);
        }
        else
        {
            RemovePlayerItem(client, old);
            RemoveEntity(old);
        }
    }

    SetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex", item.def);
    SetEntProp(ent, Prop_Send, "m_bInitialized", 1);
    SetEntProp(ent, Prop_Send, "m_iEntityQuality", 6);
    SetEntProp(ent, Prop_Send, "m_iEntityLevel", 1);
    DispatchSpawn(ent);
    SetEntProp(ent, Prop_Send, "m_bValidatedAttachedEntity", 1);

    if (StrContains(cname, "tf_wearable") == 0)
    {
        TF2Util_EquipPlayerWearable(client, ent);
        TF2Util_SetWearableAlwaysValid(ent, true);
        PutBackUpgrades(client, cls, item.def, ent);
        return ent;
    }

    EquipPlayerWeapon(client, ent);
    PutBackUpgrades(client, cls, item.def, ent);
    int ammo = GetEntProp(ent, Prop_Send, "m_iPrimaryAmmoType");
    if (ammo > 0)
    {
        SetEntProp(client, Prop_Send, "m_iAmmo", TF2Util_GetPlayerMaxAmmo(client, ammo), _, ammo);
    }
    changed = true;
    return ent;
}

int GiveWearable(int client, int def)
{
    int ent = CreateEntityByName("tf_wearable");
    if (ent == -1)
    {
        return -1;
    }
    SetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex", def);
    SetEntProp(ent, Prop_Send, "m_bInitialized", 1);
    SetEntProp(ent, Prop_Send, "m_iEntityQuality", 6);
    SetEntProp(ent, Prop_Send, "m_iEntityLevel", 1);
    DispatchSpawn(ent);
    SetEntProp(ent, Prop_Send, "m_bValidatedAttachedEntity", 1);
    TF2Util_EquipPlayerWearable(client, ent);
    TF2Util_SetWearableAlwaysValid(ent, true);
    return ent;
}

// Takes off the player's own cosmetics that sit where the new one goes.
void RemoveClashing(int client, Item item)
{
    if (item.regions[0] == '\0')
    {
        return;
    }
    char regions[8][32];
    int n = ExplodeString(item.regions, " ", regions, sizeof(regions), sizeof(regions[]));
    Item other;
    for (int i = TF2Util_GetPlayerWearableCount(client) - 1; i >= 0; i--)
    {
        int wearable = TF2Util_GetPlayerWearable(client, i);
        if (wearable == -1 || !GetItem(GetEntProp(wearable, Prop_Send, "m_iItemDefinitionIndex"), other) || !StrEqual(other.slot, "cosmetic"))
        {
            continue;
        }
        for (int r = 0; r < n; r++)
        {
            if (regions[r][0] != '\0' && HasWord(other.regions, regions[r]))
            {
                TF2_RemoveWearable(client, wearable);
                break;
            }
        }
    }
}

// Multi-class items name a generic entity; each class needs its own.
void TranslateClassname(const char[] ent, int cls, char[] out, int maxlen)
{
    TFClassType tc = view_as<TFClassType>(cls);
    strcopy(out, maxlen, ent);
    if (StrEqual(ent, "saxxy"))
    {
        switch (tc)
        {
            case TFClass_Scout:    strcopy(out, maxlen, "tf_weapon_bat");
            case TFClass_Soldier:  strcopy(out, maxlen, "tf_weapon_shovel");
            case TFClass_DemoMan:  strcopy(out, maxlen, "tf_weapon_bottle");
            case TFClass_Engineer: strcopy(out, maxlen, "tf_weapon_wrench");
            case TFClass_Medic:    strcopy(out, maxlen, "tf_weapon_bonesaw");
            case TFClass_Sniper:   strcopy(out, maxlen, "tf_weapon_club");
            case TFClass_Spy:      strcopy(out, maxlen, "tf_weapon_knife");
            case TFClass_Heavy:    strcopy(out, maxlen, "tf_weapon_fists");
            default:               strcopy(out, maxlen, "tf_weapon_fireaxe");
        }
    }
    else if (StrEqual(ent, "tf_weapon_shotgun"))
    {
        switch (tc)
        {
            case TFClass_Soldier:  strcopy(out, maxlen, "tf_weapon_shotgun_soldier");
            case TFClass_Pyro:     strcopy(out, maxlen, "tf_weapon_shotgun_pyro");
            case TFClass_Heavy:    strcopy(out, maxlen, "tf_weapon_shotgun_hwg");
            default:               strcopy(out, maxlen, "tf_weapon_shotgun_primary");
        }
    }
    else if (StrEqual(ent, "tf_weapon_pistol") && tc == TFClass_Scout)
    {
        strcopy(out, maxlen, "tf_weapon_pistol_scout");
    }
    else if (StrEqual(ent, "tf_weapon_parachute"))
    {
        strcopy(out, maxlen, tc == TFClass_DemoMan ? "tf_weapon_parachute_primary" : "tf_weapon_parachute_secondary");
    }
}

// !items

public Action Cmd_Items(int client, int args)
{
    if (client == 0 || !IsClientInGame(client))
    {
        ReplyToCommand(client, "Só dentro do jogo.");
        return Plugin_Handled;
    }
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        MC_ReplyToCommand(client, TAG ... "Escolha uma classe primeiro.");
        return Plugin_Handled;
    }

    if (args > 0)
    {
        GetCmdArgString(g_MenuSearch[client], sizeof(g_MenuSearch[]));
        StripQuotes(g_MenuSearch[client]);
        TrimString(g_MenuSearch[client]);
        g_MenuSlot[client] = -1;
        ShowItemList(client, 0);
        return Plugin_Handled;
    }

    Menu menu = new Menu(Menu_Category);
    menu.SetTitle("Itens do %s\nDica: !items <nome> procura direto", g_sClassTitles[cls]);
    char info[4];
    Item probe;
    for (int s = 0; s <= SLOTS; s++)
    {
        // Only slots this class has something for (the watch is Spy only).
        bool any = false;
        for (int i = 0; i < g_Items.Length && !any; i++)
        {
            g_Items.GetArray(i, probe);
            any = SlotFor(probe, cls) == s;
        }
        if (any)
        {
            IntToString(s, info, sizeof(info));
            menu.AddItem(info, s == SLOTS ? "Cosméticos" : g_sSlotTitles[s]);
        }
    }
    menu.AddItem("loadout", "Meu loadout (!loadout)");
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

public int Menu_Category(Menu menu, MenuAction action, int client, int choice)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        char info[16];
        menu.GetItem(choice, info, sizeof(info));
        if (StrEqual(info, "loadout"))
        {
            ShowLoadout(client);
            return 0;
        }
        g_MenuSlot[client] = StringToInt(info);
        g_MenuSearch[client][0] = '\0';
        ShowItemList(client, 0);
    }
    return 0;
}

void ShowItemList(int client, int first)
{
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        return;
    }

    Menu menu = new Menu(Menu_Pick);
    if (g_MenuSlot[client] == -1)
    {
        menu.SetTitle("Busca: %s", g_MenuSearch[client]);
    }
    else
    {
        menu.SetTitle("%s do %s", g_MenuSlot[client] == SLOTS ? "Cosméticos" : g_sSlotTitles[g_MenuSlot[client]], g_sClassTitles[cls]);
    }

    Item item;
    char info[16], label[96];
    for (int i = 0; i < g_Items.Length; i++)
    {
        g_Items.GetArray(i, item);
        int slot = SlotFor(item, cls);
        if (slot == -1)
        {
            continue;
        }
        if (g_MenuSlot[client] == -1)
        {
            if (StrContains(item.name, g_MenuSearch[client], false) == -1 && StrContains(item.nameEn, g_MenuSearch[client], false) == -1)
            {
                continue;
            }
        }
        else if (slot != g_MenuSlot[client])
        {
            continue;
        }

        IntToString(item.def, info, sizeof(info));
        if (g_MenuSlot[client] == -1)
        {
            FormatEx(label, sizeof(label), "%s (%s)", item.name, slot == SLOTS ? "cosmético" : g_sSlotTitles[slot]);
            menu.AddItem(info, label);
        }
        else
        {
            menu.AddItem(info, item.name);
        }
    }

    if (menu.ItemCount == 0)
    {
        delete menu;
        MC_PrintToChat(client, TAG ... "Nada encontrado para o {orange}%s{default}.", g_sClassTitles[cls]);
        return;
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, first, MENU_TIME_FOREVER);
}

public int Menu_Pick(Menu menu, MenuAction action, int client, int choice)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Cancel && choice == MenuCancel_ExitBack)
    {
        Cmd_Items(client, 0);
    }
    else if (action == MenuAction_Select)
    {
        char info[16];
        menu.GetItem(choice, info, sizeof(info));
        Pick(client, StringToInt(info));
        ShowItemList(client, menu.Selection);
    }
    return 0;
}

void Pick(int client, int def)
{
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    Item item;
    if (cls < 1 || cls > 9 || !GetItem(def, item))
    {
        return;
    }
    int slot = SlotFor(item, cls);
    if (slot == -1)
    {
        return;
    }

    if (slot < SLOTS)
    {
        g_Weapon[client][cls][slot] = def;
        ClearWeaponFx(client, cls, slot);
    }
    else
    {
        int free = -1;
        for (int s = 0; s < COSMETICS; s++)
        {
            if (g_Cosmetic[client][cls][s] == def)
            {
                MC_PrintToChat(client, TAG ... "{lightgreen}%s{default} já está no seu loadout.", item.name);
                return;
            }
            if (free == -1 && g_Cosmetic[client][cls][s] == 0)
            {
                free = s;
            }
        }
        if (free == -1)
        {
            MC_PrintToChat(client, TAG ... "Já tem {orange}%d cosméticos{default}. Tire um no {lightgreen}!loadout{default}.", COSMETICS);
            return;
        }
        g_Cosmetic[client][cls][free] = def;
        ClearCosmeticFx(client, cls, free);
    }
    Save(client, cls);
    bool weapon = slot != SLOTS;
    if (weapon && GameRules_GetProp("m_bPlayingMedieval") && !item.medieval && slot < 2)
    {
        MC_PrintToChat(client, TAG ... "{lightgreen}%s{default} salvo no loadout do %s. No Medieval só valem armas brancas e itens permitidos pelo modo; ela volta nos outros modos.", item.name, g_sClassTitles[cls]);
        return;
    }
    if (weapon && FindEntityByClassname(-1, "tf_logic_arena") != -1)
    {
        MC_PrintToChat(client, TAG ... "{lightgreen}%s{default} salvo no loadout do %s. No Saxton Hale as armas são as do modo; ela volta nos outros modos.", item.name, g_sClassTitles[cls]);
        return;
    }
    MC_PrintToChat(client, TAG ... "{lightgreen}%s{default} no loadout do %s. %s", item.name, g_sClassTitles[cls], Refresh(client) ? "Já está com você." : "Vale no próximo armário ou respawn.");
}

// In the spawn room the change shows right away; anywhere else it waits for a resupply,
// so nobody refills health and ammo mid-fight.
bool Refresh(int client)
{
    if (!IsPlayerAlive(client) || IsPunished(client))
    {
        return false;
    }
    float pos[3];
    GetClientAbsOrigin(client, pos);
    if (!TF2Util_IsPointInRespawnRoom(pos, client, true))
    {
        return false;
    }
    TF2_RegeneratePlayer(client);
    return true;
}

// !loadout

public Action Cmd_Loadout(int client, int args)
{
    if (client == 0 || !IsClientInGame(client))
    {
        ReplyToCommand(client, "Só dentro do jogo.");
        return Plugin_Handled;
    }
    ShowLoadout(client);
    return Plugin_Handled;
}

void ShowLoadout(int client)
{
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        MC_PrintToChat(client, TAG ... "Escolha uma classe primeiro.");
        return;
    }

    Menu menu = new Menu(Menu_Loadout);
    Item item;
    char info[8], label[96];
    bool any = false;
    for (int s = 0; s < SLOTS; s++)
    {
        if (GetItem(g_Weapon[client][cls][s], item))
        {
            FormatEx(info, sizeof(info), "w%d", s);
            FormatEx(label, sizeof(label), "%s: %s", g_sSlotTitles[s], item.name);
            menu.AddItem(info, label);
            any = true;
        }
    }
    for (int s = 0; s < COSMETICS; s++)
    {
        if (GetItem(g_Cosmetic[client][cls][s], item))
        {
            FormatEx(info, sizeof(info), "c%d", s);
            FormatEx(label, sizeof(label), "Cosmético: %s", item.name);
            menu.AddItem(info, label);
            any = true;
        }
    }
    if (any)
    {
        menu.SetTitle("Loadout do %s\nEscolha um item para mexer nele", g_sClassTitles[cls]);
        menu.AddItem("clear", "Tirar tudo");
    }
    else
    {
        menu.SetTitle("Loadout do %s\nNada escolhido ainda", g_sClassTitles[cls]);
    }
    menu.AddItem("items", "Adicionar itens (!items)");
    menu.Display(client, MENU_TIME_FOREVER);
}

public int Menu_Loadout(Menu menu, MenuAction action, int client, int choice)
{
    if (action == MenuAction_End)
    {
        delete menu;
        return 0;
    }
    if (action != MenuAction_Select)
    {
        return 0;
    }

    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        return 0;
    }
    char info[8];
    menu.GetItem(choice, info, sizeof(info));
    if (StrEqual(info, "items"))
    {
        Cmd_Items(client, 0);
        return 0;
    }
    if (StrEqual(info, "clear"))
    {
        for (int s = 0; s < SLOTS; s++)
        {
            g_Weapon[client][cls][s] = 0;
        }
        for (int s = 0; s < COSMETICS; s++)
        {
            g_Cosmetic[client][cls][s] = 0;
        }
    }
    else
    {
        g_FxIsWeapon[client] = info[0] == 'w';
        g_FxSlot[client] = StringToInt(info[1]);
        ShowItemOptions(client);
        return 0;
    }
    for (int s = 0; s < SLOTS; s++)
    {
        ClearWeaponFx(client, cls, s);
    }
    for (int s = 0; s < COSMETICS; s++)
    {
        ClearCosmeticFx(client, cls, s);
    }
    Save(client, cls);
    MC_PrintToChat(client, TAG ... "Item tirado. %s", Refresh(client) ? "" : "Vale no próximo armário ou respawn.");
    ShowLoadout(client);
    return 0;
}

// One item of the loadout: take it off, or (VIP) dress it up.

void ClearWeaponFx(int client, int cls, int slot)
{
    for (int f = 0; f < WFX; f++)
    {
        g_WeaponFx[client][cls][slot][f] = 0;
    }
}

void ClearCosmeticFx(int client, int cls, int slot)
{
    for (int f = 0; f < CFX; f++)
    {
        g_CosmeticFx[client][cls][slot][f] = 0;
    }
}

// Name of the chosen effect in a group, or "nenhum".
void FxName(int group, int value, char[] out, int maxlen)
{
    strcopy(out, maxlen, "nenhum");
    if (value <= 0)
    {
        return;
    }
    Effect fx;
    if (group == Fx_Paint)
    {
        if (value <= g_Fx[group].Length)
        {
            g_Fx[group].GetArray(value - 1, fx);
            strcopy(out, maxlen, fx.name);
        }
        return;
    }
    for (int i = 0; i < g_Fx[group].Length; i++)
    {
        g_Fx[group].GetArray(i, fx);
        if (StringToInt(fx.value) == value)
        {
            strcopy(out, maxlen, fx.name);
            return;
        }
    }
}

void ShowItemOptions(int client)
{
    int cls = view_as<int>(TF2_GetPlayerClass(client));
    int slot = g_FxSlot[client];
    bool weapon = g_FxIsWeapon[client];
    Item item;
    if (cls < 1 || cls > 9 || !GetItem(weapon ? g_Weapon[client][cls][slot] : g_Cosmetic[client][cls][slot], item))
    {
        ShowLoadout(client);
        return;
    }

    Menu menu = new Menu(Menu_ItemOptions);
    menu.SetTitle("%s", item.name);
    menu.AddItem("remove", "Tirar do loadout");

    char label[128], name[64];
    if (!IsVip(client))
    {
        menu.AddItem("vip", "Efeitos VIP: unusual, australium, killstreak, tinta");
    }
    else if (!CanUseFx())
    {
        menu.AddItem("nofx", "Efeitos VIP fora do ar agora");
    }
    else if (weapon)
    {
        FxName(Fx_UnusualWeapon, g_WeaponFx[client][cls][slot][0], name, sizeof(name));
        FormatEx(label, sizeof(label), "Unusual: %s", name);
        menu.AddItem("fx1", label);
        if (item.australium)
        {
            AussieName(g_WeaponFx[client][cls][slot][1], name, sizeof(name));
            FormatEx(label, sizeof(label), "Australium: %s", name);
            menu.AddItem("au", label);
        }
        FxName(Fx_Sheen, g_WeaponFx[client][cls][slot][2], name, sizeof(name));
        FormatEx(label, sizeof(label), "Brilho de killstreak: %s", name);
        menu.AddItem("fx2", label);
        FxName(Fx_Killstreaker, g_WeaponFx[client][cls][slot][3], name, sizeof(name));
        FormatEx(label, sizeof(label), "Efeito de killstreak: %s", name);
        menu.AddItem("fx3", label);
    }
    else
    {
        FxName(Fx_UnusualCosmetic, g_CosmeticFx[client][cls][slot][0], name, sizeof(name));
        FormatEx(label, sizeof(label), "Unusual: %s", name);
        menu.AddItem("fx0", label);
        FxName(Fx_Paint, g_CosmeticFx[client][cls][slot][1], name, sizeof(name));
        FormatEx(label, sizeof(label), "Tinta: %s", name);
        menu.AddItem("fx4", label);
    }
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

public int Menu_ItemOptions(Menu menu, MenuAction action, int client, int choice)
{
    if (action == MenuAction_End)
    {
        delete menu;
        return 0;
    }
    if (action == MenuAction_Cancel && choice == MenuCancel_ExitBack)
    {
        ShowLoadout(client);
        return 0;
    }
    if (action != MenuAction_Select)
    {
        return 0;
    }

    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        return 0;
    }
    int slot = g_FxSlot[client];
    char info[8];
    menu.GetItem(choice, info, sizeof(info));

    if (StrEqual(info, "remove"))
    {
        if (g_FxIsWeapon[client])
        {
            g_Weapon[client][cls][slot] = 0;
            ClearWeaponFx(client, cls, slot);
        }
        else
        {
            g_Cosmetic[client][cls][slot] = 0;
            ClearCosmeticFx(client, cls, slot);
        }
        Save(client, cls);
        MC_PrintToChat(client, TAG ... "Item tirado. %s", Refresh(client) ? "" : "Vale no próximo armário ou respawn.");
        ShowLoadout(client);
    }
    else if (StrEqual(info, "vip"))
    {
        MC_PrintToChat(client, TAG ... "Os efeitos {gold}unusual{default}, {gold}australium{default}, {gold}killstreak{default} e {gold}tinta{default} são para {gold}VIPs{default}. Fale com a staff.");
        ShowItemOptions(client);
    }
    else if (StrEqual(info, "nofx"))
    {
        ShowItemOptions(client);
    }
    else if (StrEqual(info, "au"))
    {
        // off, gold, then each colour
        g_WeaponFx[client][cls][slot][1] = (g_WeaponFx[client][cls][slot][1] + 1) % (2 + g_AussieCount);
        Save(client, cls);
        Refresh(client);
        ShowItemOptions(client);
    }
    else if (info[0] == 'f')
    {
        g_FxGroup[client] = StringToInt(info[2]);
        ShowFxList(client, 0);
    }
    return 0;
}

void ShowFxList(int client, int first)
{
    int group = g_FxGroup[client];
    Menu menu = new Menu(Menu_FxPick);
    menu.SetTitle("%s", g_sFxTitles[group]);
    menu.AddItem("0", "Nenhum");
    Effect fx;
    char info[12];
    for (int i = 0; i < g_Fx[group].Length; i++)
    {
        g_Fx[group].GetArray(i, fx);
        // Paints are saved by position; the rest by the game's own number.
        if (group == Fx_Paint)
        {
            IntToString(i + 1, info, sizeof(info));
        }
        else
        {
            strcopy(info, sizeof(info), fx.value);
        }
        menu.AddItem(info, fx.name);
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, first, MENU_TIME_FOREVER);
}

public int Menu_FxPick(Menu menu, MenuAction action, int client, int choice)
{
    if (action == MenuAction_End)
    {
        delete menu;
        return 0;
    }
    if (action == MenuAction_Cancel && choice == MenuCancel_ExitBack)
    {
        ShowItemOptions(client);
        return 0;
    }
    if (action != MenuAction_Select || !IsVip(client))
    {
        return 0;
    }

    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 1 || cls > 9)
    {
        return 0;
    }
    char info[12];
    menu.GetItem(choice, info, sizeof(info));
    int value = StringToInt(info);
    int slot = g_FxSlot[client];
    switch (g_FxGroup[client])
    {
        case Fx_UnusualWeapon:    g_WeaponFx[client][cls][slot][0] = value;
        case Fx_Sheen:            g_WeaponFx[client][cls][slot][2] = value;
        case Fx_Killstreaker:     g_WeaponFx[client][cls][slot][3] = value;
        case Fx_UnusualCosmetic:  g_CosmeticFx[client][cls][slot][0] = value;
        case Fx_Paint:            g_CosmeticFx[client][cls][slot][1] = value;
    }
    Save(client, cls);
    MC_PrintToChat(client, TAG ... "Pronto! %s", Refresh(client) ? "Já está com você." : "Vale no próximo armário ou respawn.");
    ShowItemOptions(client);
    return 0;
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

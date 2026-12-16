// Model Manager for RedeEternalBR
// Based on TF2 Equipment Manager by Damizean and Model Manager 1.0.4 by FlaminSarge.
// Models come from configs/tf2modelmanager/tf2_modellist.cfg plus any .cfg dropped in
// configs/tf2modelmanager/models.d/. The choice is saved per class, by model name.

#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <tf2>
#include <tf2_stocks>
#include <clientprefs>
#include <morecolors>

#pragma newdecls required

#define PLUGIN_NAME             "[TF2] Model Manager"
#define PLUGIN_AUTHOR           "FlaminSarge, holid4y"
#define PLUGIN_VERSION          "2.1.0"
#define PLUGIN_URL              "https://github.com/holid4y/EternalSBR"
#define CVAR_FLAGS              FCVAR_NOTIFY

#define MAX_ITEM_NAME           128
#define MAX_ADMIN_OVERRIDES     256
#define MAX_STEAMID_LIST        512
#define MAX_AUTH_LEN            64
#define MAX_OVERRIDE_TOKENS     16
#define MAX_OVERRIDE_TOKEN_LEN  32
#define MAX_FLAG_TOKENS         32
#define MAX_FLAG_TOKEN_LEN      48

// Player state flags
#define PLAYER_OVERRIDE         (1 << 1)
#define PLAYER_LOCK             (1 << 2)

// Item behavior flags
#define FLAG_ADMIN_ONLY         (1 << 0)
#define FLAG_USER_DEFAULT       (1 << 1)
#define FLAG_ADMIN_DEFAULT      (1 << 2)
#define FLAG_HIDDEN             (1 << 3)
#define FLAG_INVISIBLE          (1 << 4)
#define FLAG_NO_ANIM            (1 << 5)
#define FLAG_HIDE_HATS          (1 << 6)
#define FLAG_REQUIRES_STEAMID   (1 << 7)
#define FLAG_HIDE_WEAPONS       (1 << 8)

// Bodygroup setting flags
#define FLAG_HIDE_SCOUT_HAT         (1 << 0)
#define FLAG_HIDE_SCOUT_HEADPHONES  (1 << 1)
#define FLAG_HIDE_SCOUT_FEET        (1 << 2)
#define FLAG_HIDE_SCOUT_DOGTAGS     (1 << 3)
#define FLAG_SHOW_SOLDIER_ROCKET    (1 << 4)
#define FLAG_HIDE_SOLDIER_HELMET    (1 << 5)
#define FLAG_HIDE_SOLDIER_GRENADES  (1 << 6)
#define FLAG_HIDE_PYRO_HEAD         (1 << 7)
#define FLAG_HIDE_PYRO_GRENADES     (1 << 8)
#define FLAG_SHOW_DEMO_SMILE        (1 << 9)
#define FLAG_HIDE_DEMO_FEET         (1 << 10)
#define FLAG_HIDE_HEAVY_HANDS       (1 << 11)
#define FLAG_HIDE_ENGINEER_HELMET   (1 << 12)
#define FLAG_SHOW_ENGINEER_ARM      (1 << 13)
#define FLAG_HIDE_MEDIC_BACKPACK    (1 << 14)
#define FLAG_SHOW_SNIPER_ARROWS     (1 << 15)
#define FLAG_HIDE_SNIPER_HAT        (1 << 16)
#define FLAG_SHOW_SNIPER_DARTS      (1 << 17)
#define FLAG_SHOW_SPY_MASK          (1 << 18)

// Game bodygroup bits
#define BODYGROUP_SCOUT_HAT         (1 << 0)
#define BODYGROUP_SCOUT_HEADPHONES  (1 << 1)
#define BODYGROUP_SCOUT_SHOESSOCKS  (1 << 2)
#define BODYGROUP_SCOUT_DOGTAGS     (1 << 3)
#define BODYGROUP_SOLDIER_ROCKET    (1 << 0)
#define BODYGROUP_SOLDIER_HELMET    (1 << 1)
#define BODYGROUP_SOLDIER_GRENADES  (1 << 3)
#define BODYGROUP_PYRO_HEAD         (1 << 0)
#define BODYGROUP_PYRO_GRENADES     (1 << 1)
#define BODYGROUP_DEMO_SMILE        (1 << 0)
#define BODYGROUP_DEMO_SHOES        (1 << 1)
#define BODYGROUP_HEAVY_HANDS       (1 << 0)
#define BODYGROUP_ENGINEER_HELMET   (1 << 0)
#define BODYGROUP_ENGINEER_ARM      (1 << 1)
#define BODYGROUP_MEDIC_BACKPACK    (1 << 0)
#define BODYGROUP_SNIPER_ARROWS     (1 << 0)
#define BODYGROUP_SNIPER_HAT        (1 << 1)
#define BODYGROUP_SNIPER_BULLETS    (1 << 2)
#define BODYGROUP_SPY_MASK          (1 << 0)

// Class bitmask
#define CLASS_UNKNOWN           (1 << 0)
#define CLASS_SCOUT             (1 << 1)
#define CLASS_SNIPER            (1 << 2)
#define CLASS_SOLDIER           (1 << 3)
#define CLASS_DEMOMAN           (1 << 4)
#define CLASS_MEDIC             (1 << 5)
#define CLASS_HEAVY             (1 << 6)
#define CLASS_PYRO              (1 << 7)
#define CLASS_SPY               (1 << 8)
#define CLASS_ENGINEER          (1 << 9)
#define CLASS_ALL               (0x3FF)

// Team bitmask
#define TEAM_RED                (1 << 2)
#define TEAM_BLU                (1 << 3)
#define TEAM_ALL                (TEAM_RED | TEAM_BLU)

enum struct ModelItem
{
    char name[MAX_ITEM_NAME];
    char model[PLATFORM_MAX_PATH];
    int flags;
    int bodygroupFlags;
    int classes;
    int teams;
    char adminOverrides[MAX_ADMIN_OVERRIDES];
    char steamIds[MAX_STEAMID_LIST];
}

enum struct TokenBitDef
{
    char token[32];
    int bit;
}

enum struct BodygroupDef
{
    char token[32];
    TFClassType playerClass;
    int flagBit;
    int gameBit;
}

// Chat triggers need the sm_ prefix to work (!mm runs sm_mm).
static const char g_sMenuCommands[][] =
{
    "model",
    "models",
    "modelo",
    "modelos",
    "equipmodels",
    "equip",
    "mm",
    "em"
};

// No .dx80.vtx or .sw.vtx: TF2 has no DirectX 8 or software mode any more, and each file is
// one more request on a first join (they are downloaded one at a time).
static const char g_sModelCompanionExts[][] =
{
    ".dx90.vtx",
    ".vvd",
    ".phy"
};

// Gameplay wearables that count as weapons rather than cosmetic hats:
// Razorback (57), Gunboats (133), Darwin's Danger Shield (231), Ali Baba's Wee Booties (405),
// Mantreads (444), Bootlegger (608), Cozy Camper (642), B.A.S.E. Jumper (1101)
static const int g_iGameplayWearableDefs[] =
{
    57, 133, 231, 405, 444, 608, 642, 1101
};

static const char g_sCookieNames[10][] =
{
    "",
    "tf_modelmanager_scout",
    "tf_modelmanager_sniper",
    "tf_modelmanager_soldier",
    "tf_modelmanager_demoman",
    "tf_modelmanager_medic",
    "tf_modelmanager_heavy",
    "tf_modelmanager_pyro",
    "tf_modelmanager_spy",
    "tf_modelmanager_engineer"
};

ArrayList g_Items = null;
StringMap g_ItemIndexByName = null;
// Cosmetic refits shipped with a model: "<item index>|<stock model>" -> refit, and refit -> stock.
StringMap g_Refits = null;
StringMap g_RefitStock = null;
ArrayList g_ItemFlagTable = null;
ArrayList g_ClassFlagTable = null;
ArrayList g_TeamFlagTable = null;
ArrayList g_BodygroupTable = null;

int g_iPlayerItem[MAXPLAYERS + 1] = { -1, ... };
int g_iPlayerFlags[MAXPLAYERS + 1];
int g_iPlayerBGroups[MAXPLAYERS + 1];
int g_iBotItem[MAXPLAYERS + 1] = { -1, ... };            // the model a bot drew for its class this map
TFClassType g_iBotItemClass[MAXPLAYERS + 1];
bool g_bReapplyQueued[MAXPLAYERS + 1];
ConVar g_hCvarBotChance;
bool g_bRotationTauntSet[MAXPLAYERS + 1];
TFClassType g_iPlayerSpawnClass[MAXPLAYERS + 1] = { TFClass_Unknown, ... };

ConVar g_hCvarVersion = null;
ConVar g_hCvarAdminFlags = null;
ConVar g_hCvarAdminOverride = null;
ConVar g_hCvarAnnounce = null;
ConVar g_hCvarAnnouncePlugin = null;
ConVar g_hCvarAnnounceInterval = null;
ConVar g_hCvarWelcomeDelay = null;
ConVar g_hCvarForceDefaultOnUsers = null;
ConVar g_hCvarForceDefaultOnAdmins = null;
ConVar g_hCvarDelayOnSpawn = null;
ConVar g_hCvarBlockTriggers = null;
ConVar g_hCvarFileList = null;
ConVar g_hCvarDropinDir = null;
ConVar g_hCvarMaxItems = null;

Cookie g_hCookies[10];
Menu g_hMenuMain = null;
Handle g_hAnnounceTimer = null;

bool g_bLateLoad = false;
bool g_bAdminOverride = false;
bool g_bAnnounce = true;
bool g_bAnnouncePlugin = true;
bool g_bForceUsers = false;
bool g_bForceAdmins = false;
bool g_bBlockTriggers = true;
float g_fSpawnDelay = 0.1;
float g_fWelcomeDelay = 30.0;
float g_fAnnounceInterval = 900.0;
int g_iAdminFlags = ADMFLAG_GENERIC;
int g_iMaxItems = 256;
char g_sConfigFilePath[PLATFORM_MAX_PATH];
char g_sDropinDir[PLATFORM_MAX_PATH];

public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = "Manages custom player models in TF2 with class/team/admin/SteamID rules and drop-in configs.",
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;

    if (GetEngineVersion() != Engine_TF2)
    {
        strcopy(error, err_max, "[SM] TF2 Model Manager is only supported on Team Fortress 2.");
        return APLRes_SilentFailure;
    }

    return APLRes_Success;
}

public void OnPluginStart()
{
    LoadTranslations("common.phrases");
    LoadTranslations("tf2_modelmanager.phrases");

    InitMappingTables();

    g_Items = new ArrayList(sizeof(ModelItem));
    g_ItemIndexByName = new StringMap();
    g_Refits = new StringMap();
    g_RefitStock = new StringMap();

    // ConVars
    g_hCvarVersion              = CreateConVar("tf_models_version",           PLUGIN_VERSION, PLUGIN_NAME, CVAR_FLAGS | FCVAR_SPONLY | FCVAR_DONTRECORD);
    g_hCvarAdminFlags           = CreateConVar("tf_models_admin_flags",       "b",            "Admin flags considered administrators for Model Manager.", CVAR_FLAGS);
    g_hCvarAdminOverride        = CreateConVar("tf_models_admin_override",    "0",            "Administrators with tf_models_admin_override_access see all items regardless of class/team.", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvarAnnounce             = CreateConVar("tf_models_announce",          "1",            "Periodically announces Model Manager commands in chat.", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvarAnnouncePlugin       = CreateConVar("tf_models_announce_plugin",   "1",            "Announces plugin info to players after joining.", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvarAnnounceInterval     = CreateConVar("tf_models_announce_interval", "900.0",        "Interval in seconds between periodic announcements.", CVAR_FLAGS, true, 30.0);
    g_hCvarWelcomeDelay         = CreateConVar("tf_models_welcome_delay",     "30.0",         "Delay in seconds before sending the welcome message after join.", CVAR_FLAGS, true, 1.0);
    g_hCvarForceDefaultOnUsers  = CreateConVar("tf_models_force_users",       "0",            "Forces the USER_DEFAULT model on regular players.", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvarForceDefaultOnAdmins = CreateConVar("tf_models_force_admins",      "0",            "Forces the ADMIN_DEFAULT model on administrators.", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvarDelayOnSpawn         = CreateConVar("tf_models_delayonspawn",      "0.1",          "Delay in seconds before re-equipping models after inventory application.", CVAR_FLAGS, true, 0.0, true, 5.0);
    g_hCvarBlockTriggers        = CreateConVar("tf_models_blocktriggers",     "1",            "Hides !command triggers for Model Manager in chat.", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvarFileList             = CreateConVar("tf_models_list",              "tf2_modellist","Main model list file relative to sourcemod/configs/tf2modelmanager/ (without .cfg).", CVAR_FLAGS);
    g_hCvarDropinDir            = CreateConVar("tf_models_dropin_dir",        "models.d",     "Subdirectory under sourcemod/configs/tf2modelmanager/ for drop-in *.cfg model files.", CVAR_FLAGS);
    g_hCvarMaxItems             = CreateConVar("tf_models_max_items",         "256",          "Maximum number of models loaded to protect server precache tables.", CVAR_FLAGS, true, 1.0, true, 2048.0);

    // Cookies per TF2 class
    for (int cls = 1; cls < sizeof(g_hCookies); cls++)
    {
        g_hCookies[cls] = RegClientCookie(g_sCookieNames[cls], "Saved TF2 Model Manager selection", CookieAccess_Protected);
    }

    // Menu command aliases (single source of truth)
    char cmdName[32];
    for (int i = 0; i < sizeof(g_sMenuCommands); i++)
    {
        FormatEx(cmdName, sizeof(cmdName), "sm_%s", g_sMenuCommands[i]);
        RegAdminCmd(cmdName, Cmd_Menu, 0, "Shows the model manager menu.");
    }
    RegAdminCmd("tf_models", Cmd_Menu, 0, "Shows the model manager menu.");

    // Admin commands
    RegAdminCmd("tf_models_equip",    Cmd_EquipItem,         ADMFLAG_CHEATS, "Forces a model onto target client(s).");
    RegAdminCmd("tf_models_remove",   Cmd_RemoveItem,        ADMFLAG_CHEATS, "Removes the active model from target client(s).");
    RegAdminCmd("tf_models_lock",     Cmd_LockEquipment,     ADMFLAG_CHEATS, "Locks or unlocks a client's model.");
    RegAdminCmd("tf_models_override", Cmd_OverrideEquipment, ADMFLAG_CHEATS, "Enables or disables restriction overriding for a client.");
    RegAdminCmd("tf_models_reload",   Cmd_Reload,            ADMFLAG_CHEATS, "Reloads model configs and rebuilds menus.");

    AddCommandListener(Cmd_BlockTriggers, "say");
    AddCommandListener(Cmd_BlockTriggers, "say_team");

    // Events
    HookEvent("post_inventory_application", Event_InventoryApplication, EventHookMode_Post);
    HookEvent("player_death",               Event_PlayerDeath,          EventHookMode_Post);
    HookEvent("player_spawn",               Event_PlayerSpawn,          EventHookMode_Post);
    HookEvent("player_team",                Event_PlayerTeam,           EventHookMode_Post);

    // ConVar change hooks
    g_hCvarAdminFlags.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarAdminOverride.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarAnnounce.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarAnnouncePlugin.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarAnnounceInterval.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarWelcomeDelay.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarForceDefaultOnUsers.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarForceDefaultOnAdmins.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarDelayOnSpawn.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarBlockTriggers.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarFileList.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarDropinDir.AddChangeHook(Cvar_UpdateCfg);
    g_hCvarMaxItems.AddChangeHook(Cvar_UpdateCfg);

    g_hCvarBotChance = CreateConVar("tf_models_bot_chance", "0.3", "Chance that a bot plays its class with one of the server's models (0 = never).", _, true, 0.0, true, 1.0);

    AutoExecConfig(true, "tf2_modelmanager");

    if (g_bLateLoad)
    {
        for (int client = 1; client <= MaxClients; client++)
        {
            if (IsValidClient(client))
            {
                ResetClientState(client);
                g_iPlayerSpawnClass[client] = TF2_GetPlayerClass(client);
                g_iPlayerBGroups[client] = GetEntProp(client, Prop_Send, "m_nBody");
            }
        }
    }
}

public void OnPluginEnd()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsValidClient(client))
        {
            continue;
        }
        Item_Remove(client, false);
        RemoveValveHat(client, true);
        HideWeapons(client, true);
    }

    delete g_hMenuMain;
    delete g_hAnnounceTimer;
    delete g_Items;
    delete g_ItemIndexByName;
    delete g_ItemFlagTable;
    delete g_ClassFlagTable;
    delete g_TeamFlagTable;
    delete g_BodygroupTable;
}

// The models and refits are precached here and not after the configs: people who stay through a
// map change start loading as soon as the map is up, and ~300 precaches landing after that all go
// into their first update, which overflows ("Reliable snapshot overflow" drops all of them).
public void OnMapStart()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        g_iBotItemClass[i] = TFClass_Unknown;   // bots draw again on every map
    }
    Configs_ItemListParse();
}

public void OnConfigsExecuted()
{
    g_hCvarVersion.SetString(PLUGIN_VERSION);
    SyncCvarsFromHandles();
    RestartAnnounceTimer();

    // only again if the config changed where the lists are
    char path[PLATFORM_MAX_PATH], dir[PLATFORM_MAX_PATH];
    g_hCvarFileList.GetString(path, sizeof(path));
    g_hCvarDropinDir.GetString(dir, sizeof(dir));
    if (!StrEqual(path, g_sConfigFilePath) || !StrEqual(dir, g_sDropinDir))
    {
        Configs_ItemListParse();
    }
}

public void OnMapEnd()
{
    delete g_hMenuMain;
}

public void OnClientPutInServer(int client)
{
    ResetClientState(client);

    if (g_bAnnouncePlugin && !IsFakeClient(client))
    {
        CreateTimer(g_fWelcomeDelay, Timer_Welcome, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
}

public void OnClientDisconnect(int client)
{
    Item_Remove(client, false);
    ResetClientState(client);
}

void InitMappingTables()
{
    g_ItemFlagTable = new ArrayList(sizeof(TokenBitDef));
    AddTokenBit(g_ItemFlagTable, "USER_DEFAULT",  FLAG_USER_DEFAULT);
    AddTokenBit(g_ItemFlagTable, "ADMIN_DEFAULT", FLAG_ADMIN_DEFAULT);
    AddTokenBit(g_ItemFlagTable, "ADMIN_ONLY",    FLAG_ADMIN_ONLY);
    AddTokenBit(g_ItemFlagTable, "HIDDEN",        FLAG_HIDDEN);
    AddTokenBit(g_ItemFlagTable, "INVISIBLE",     FLAG_INVISIBLE);
    AddTokenBit(g_ItemFlagTable, "REMOVE_VALVE",  FLAG_HIDE_HATS);
    AddTokenBit(g_ItemFlagTable, "HIDE_HATS",     FLAG_HIDE_HATS);
    AddTokenBit(g_ItemFlagTable, "NO_ANIM",       FLAG_NO_ANIM);
    AddTokenBit(g_ItemFlagTable, "HIDE_WEAPONS",  FLAG_HIDE_WEAPONS);

    g_ClassFlagTable = new ArrayList(sizeof(TokenBitDef));
    AddTokenBit(g_ClassFlagTable, "SCOUT",    CLASS_SCOUT);
    AddTokenBit(g_ClassFlagTable, "SNIPER",   CLASS_SNIPER);
    AddTokenBit(g_ClassFlagTable, "SOLDIER",  CLASS_SOLDIER);
    AddTokenBit(g_ClassFlagTable, "DEMOMAN",  CLASS_DEMOMAN);
    AddTokenBit(g_ClassFlagTable, "MEDIC",    CLASS_MEDIC);
    AddTokenBit(g_ClassFlagTable, "HEAVY",    CLASS_HEAVY);
    AddTokenBit(g_ClassFlagTable, "PYRO",     CLASS_PYRO);
    AddTokenBit(g_ClassFlagTable, "SPY",      CLASS_SPY);
    AddTokenBit(g_ClassFlagTable, "ENGINEER", CLASS_ENGINEER);
    AddTokenBit(g_ClassFlagTable, "ALL",      CLASS_ALL);

    g_TeamFlagTable = new ArrayList(sizeof(TokenBitDef));
    AddTokenBit(g_TeamFlagTable, "RED", TEAM_RED);
    AddTokenBit(g_TeamFlagTable, "BLU", TEAM_BLU);
    AddTokenBit(g_TeamFlagTable, "ALL", TEAM_ALL);

    g_BodygroupTable = new ArrayList(sizeof(BodygroupDef));
    AddBodygroupDef("HIDE_SCOUT_HAT",         TFClass_Scout,    FLAG_HIDE_SCOUT_HAT,        BODYGROUP_SCOUT_HAT);
    AddBodygroupDef("HIDE_SCOUT_HEADPHONES",  TFClass_Scout,    FLAG_HIDE_SCOUT_HEADPHONES, BODYGROUP_SCOUT_HEADPHONES);
    AddBodygroupDef("HIDE_SCOUT_FEET",        TFClass_Scout,    FLAG_HIDE_SCOUT_FEET,       BODYGROUP_SCOUT_SHOESSOCKS);
    AddBodygroupDef("HIDE_SCOUT_DOGTAGS",     TFClass_Scout,    FLAG_HIDE_SCOUT_DOGTAGS,    BODYGROUP_SCOUT_DOGTAGS);
    AddBodygroupDef("SHOW_SOLDIER_ROCKET",    TFClass_Soldier,  FLAG_SHOW_SOLDIER_ROCKET,   BODYGROUP_SOLDIER_ROCKET);
    AddBodygroupDef("HIDE_SOLDIER_HELMET",    TFClass_Soldier,  FLAG_HIDE_SOLDIER_HELMET,   BODYGROUP_SOLDIER_HELMET);
    AddBodygroupDef("HIDE_SOLDIER_GRENADES",  TFClass_Soldier,  FLAG_HIDE_SOLDIER_GRENADES, BODYGROUP_SOLDIER_GRENADES);
    AddBodygroupDef("HIDE_PYRO_HEAD",         TFClass_Pyro,     FLAG_HIDE_PYRO_HEAD,        BODYGROUP_PYRO_HEAD);
    AddBodygroupDef("HIDE_PYRO_GRENADES",     TFClass_Pyro,     FLAG_HIDE_PYRO_GRENADES,    BODYGROUP_PYRO_GRENADES);
    AddBodygroupDef("SHOW_DEMO_SMILE",        TFClass_DemoMan,  FLAG_SHOW_DEMO_SMILE,       BODYGROUP_DEMO_SMILE);
    AddBodygroupDef("HIDE_DEMO_FEET",         TFClass_DemoMan,  FLAG_HIDE_DEMO_FEET,        BODYGROUP_DEMO_SHOES);
    AddBodygroupDef("HIDE_HEAVY_HANDS",       TFClass_Heavy,    FLAG_HIDE_HEAVY_HANDS,      BODYGROUP_HEAVY_HANDS);
    AddBodygroupDef("HIDE_ENGINEER_HELMET",   TFClass_Engineer, FLAG_HIDE_ENGINEER_HELMET,  BODYGROUP_ENGINEER_HELMET);
    AddBodygroupDef("SHOW_ENGINEER_ROBOTARM", TFClass_Engineer, FLAG_SHOW_ENGINEER_ARM,     BODYGROUP_ENGINEER_ARM);
    AddBodygroupDef("HIDE_MEDIC_BACKPACK",    TFClass_Medic,    FLAG_HIDE_MEDIC_BACKPACK,   BODYGROUP_MEDIC_BACKPACK);
    AddBodygroupDef("SHOW_SNIPER_ARROWS",     TFClass_Sniper,   FLAG_SHOW_SNIPER_ARROWS,    BODYGROUP_SNIPER_ARROWS);
    AddBodygroupDef("HIDE_SNIPER_HAT",        TFClass_Sniper,   FLAG_HIDE_SNIPER_HAT,       BODYGROUP_SNIPER_HAT);
    AddBodygroupDef("SHOW_SNIPER_DARTS",      TFClass_Sniper,   FLAG_SHOW_SNIPER_DARTS,     BODYGROUP_SNIPER_BULLETS);
    AddBodygroupDef("SHOW_SPY_MASK",          TFClass_Spy,      FLAG_SHOW_SPY_MASK,         BODYGROUP_SPY_MASK);
}

void AddTokenBit(ArrayList table, const char[] token, int bit)
{
    TokenBitDef def;
    strcopy(def.token, sizeof(def.token), token);
    def.bit = bit;
    table.PushArray(def);
}

void AddBodygroupDef(const char[] token, TFClassType playerClass, int flagBit, int gameBit)
{
    BodygroupDef def;
    strcopy(def.token, sizeof(def.token), token);
    def.playerClass = playerClass;
    def.flagBit = flagBit;
    def.gameBit = gameBit;
    g_BodygroupTable.PushArray(def);
}

void ResetClientState(int client)
{
    g_iPlayerItem[client] = -1;
    g_iBotItem[client] = -1;
    g_iBotItemClass[client] = TFClass_Unknown;
    g_bReapplyQueued[client] = false;
    g_iPlayerFlags[client] = 0;
    g_iPlayerBGroups[client] = 0;
    g_bRotationTauntSet[client] = false;
    g_iPlayerSpawnClass[client] = TFClass_Unknown;
}

public void Cvar_UpdateCfg(ConVar convar, const char[] oldValue, const char[] newValue)
{
    bool intervalChanged = (convar == g_hCvarAnnounceInterval);
    SyncCvarsFromHandles();

    if (intervalChanged)
    {
        RestartAnnounceTimer();
    }
}

void SyncCvarsFromHandles()
{
    g_bAdminOverride    = g_hCvarAdminOverride.BoolValue;
    g_bAnnounce         = g_hCvarAnnounce.BoolValue;
    g_bAnnouncePlugin   = g_hCvarAnnouncePlugin.BoolValue;
    g_fAnnounceInterval = g_hCvarAnnounceInterval.FloatValue;
    g_fWelcomeDelay     = g_hCvarWelcomeDelay.FloatValue;
    g_bForceUsers       = g_hCvarForceDefaultOnUsers.BoolValue;
    g_bForceAdmins      = g_hCvarForceDefaultOnAdmins.BoolValue;
    g_fSpawnDelay       = g_hCvarDelayOnSpawn.FloatValue;
    g_bBlockTriggers    = g_hCvarBlockTriggers.BoolValue;
    g_iMaxItems         = g_hCvarMaxItems.IntValue;

    char adminFlags[32];
    g_hCvarAdminFlags.GetString(adminFlags, sizeof(adminFlags));
    g_iAdminFlags = ReadFlagString(adminFlags);

    g_hCvarFileList.GetString(g_sConfigFilePath, sizeof(g_sConfigFilePath));
    g_hCvarDropinDir.GetString(g_sDropinDir, sizeof(g_sDropinDir));
}

void RestartAnnounceTimer()
{
    delete g_hAnnounceTimer;
    g_hAnnounceTimer = CreateTimer(g_fAnnounceInterval, Timer_Announce, _, TIMER_REPEAT);
}

// EVENTS & TF2 CONDITIONS
public void TF2_OnConditionAdded(int client, TFCond condition)
{
    if (!IsValidClient(client))
    {
        return;
    }

    if (condition == TFCond_Taunting && GetEntProp(client, Prop_Send, "m_bCustomModelRotates") && !g_bRotationTauntSet[client])
    {
        SetEntProp(client, Prop_Send, "m_bCustomModelRotates", 0);
        g_bRotationTauntSet[client] = true;
    }
}

public void TF2_OnConditionRemoved(int client, TFCond condition)
{
    if (!IsValidClient(client))
    {
        return;
    }

    if (condition == TFCond_Taunting && !GetEntProp(client, Prop_Send, "m_bCustomModelRotates") && g_bRotationTauntSet[client])
    {
        SetEntProp(client, Prop_Send, "m_bCustomModelRotates", 1);
        g_bRotationTauntSet[client] = false;
    }
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int deathFlags = event.GetInt("death_flags");
    if (deathFlags & TF_DEATHFLAG_DEADRINGER)
    {
        return;
    }

    int client = GetClientOfUserId(event.GetInt("userid"));
    if (IsValidClient(client))
    {
        Item_Remove(client, false);
    }
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (IsValidClient(client))
    {
        g_bRotationTauntSet[client] = false;
    }
}

public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (IsValidClient(client) && g_iPlayerItem[client] != -1)
    {
        Item_Remove(client, false);
        RemoveValveHat(client, true);
    }
}

public void Event_InventoryApplication(Event event, const char[] name, bool dontBroadcast)
{
    int userid = event.GetInt("userid");
    int client = GetClientOfUserId(userid);
    if (!IsValidClient(client))
    {
        return;
    }
    if (IsModeBlu(client))
    {
        if (g_iPlayerItem[client] != -1)
        {
            Item_Remove(client, false);
            RemoveValveHat(client, true);
        }
        return;
    }

    TFClassType playerClass = TF2_GetPlayerClass(client);
    if (playerClass != TFClass_Unknown && playerClass != g_iPlayerSpawnClass[client])
    {
        Item_Remove(client, false);
    }

    g_iPlayerSpawnClass[client] = playerClass;
    RemoveValveHat(client, true);
    HideWeapons(client, true);

    CreateTimer(g_fSpawnDelay, Timer_EquipItem, userid, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_EquipItem(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!IsValidClient(client) || !IsPlayerAlive(client) || IsModeBlu(client))
    {
        return Plugin_Stop;
    }

    g_iPlayerBGroups[client] = GetEntProp(client, Prop_Send, "m_nBody");
    g_iPlayerItem[client] = IsFakeClient(client) ? Bot_PickItem(client) : Item_RetrieveSlotCookie(client);

    if (!Item_IsWearable(client, g_iPlayerItem[client]))
    {
        Item_Remove(client, false);
        g_iPlayerItem[client] = Item_FindDefaultItem(client);
    }

    if (g_iPlayerItem[client] != -1)
    {
        Item_Equip(client, g_iPlayerItem[client], false);
    }

    return Plugin_Stop;
}

// ITEM EQUIP / REMOVE
bool Item_Equip(int client, int itemIndex, bool adminForce = false)
{
    if (!IsValidClient(client))
    {
        return false;
    }

    if (!Item_IsWearable(client, itemIndex, adminForce))
    {
        return false;
    }

    if (!IsPlayerAlive(client))
    {
        g_iPlayerItem[client] = itemIndex;
        return true;
    }

    Item_Remove(client, false);

    ModelItem item;
    g_Items.GetArray(itemIndex, item);

    if (!(item.flags & FLAG_INVISIBLE))
    {
        bool noAnim = view_as<bool>(item.flags & FLAG_NO_ANIM);
        SetVariantString(item.model);
        AcceptEntityInput(client, "SetCustomModel");
        SetEntProp(client, Prop_Send, "m_bCustomModelRotates", noAnim ? 1 : 0);
        SetEntProp(client, Prop_Send, "m_bUseClassAnimations", noAnim ? 0 : 1);
    }

    g_iPlayerItem[client] = itemIndex;
    SetEntProp(client, Prop_Send, "m_nBody", CalculateBodyGroups(client));

    if (item.flags & FLAG_HIDE_HATS)
    {
        RemoveValveHat(client, false);
    }
    else
    {
        ApplyRefits(client, itemIndex, true);
    }

    if (item.flags & FLAG_HIDE_WEAPONS)
    {
        HideWeapons(client, false);
    }

    return true;
}

void Item_Remove(int client, bool checkValid = true)
{
    if (checkValid && !IsValidClient(client))
    {
        return;
    }

    if (client <= 0 || client > MaxClients || g_iPlayerItem[client] == -1)
    {
        return;
    }

    g_iPlayerItem[client] = -1;
    g_bRotationTauntSet[client] = false;

    if (IsValidClient(client))
    {
        ApplyRefits(client, -1, false);
        HideWeapons(client, true);
        SetVariantString("");
        AcceptEntityInput(client, "SetCustomModel");
        SetEntProp(client, Prop_Send, "m_bCustomModelRotates", 0);
        SetEntProp(client, Prop_Send, "m_bUseClassAnimations", 1);
        SetVariantString("ParticleEffectStop");
        AcceptEntityInput(client, "DispatchEffect");
        SetEntProp(client, Prop_Send, "m_nBody", CalculateBodyGroups(client));
    }
}

void Configs_ItemListParse()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        g_iPlayerFlags[client] = 0;
        g_iPlayerItem[client] = -1;
    }

    g_hCvarFileList.GetString(g_sConfigFilePath, sizeof(g_sConfigFilePath));
    g_hCvarDropinDir.GetString(g_sDropinDir, sizeof(g_sDropinDir));

    Item_ParseAllConfigs();

    delete g_hMenuMain;
    g_hMenuMain = Menu_BuildMain();
}

void Item_ParseAllConfigs()
{
    g_Items.Clear();
    g_ItemIndexByName.Clear();
    g_Refits.Clear();
    g_RefitStock.Clear();

    char mainPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, mainPath, sizeof(mainPath), "configs/tf2modelmanager/%s.cfg", g_sConfigFilePath);

    bool loadedAny = false;
    if (FileExists(mainPath, false) || FileExists(mainPath, true))
    {
        Item_ParseConfigFile(mainPath);
        loadedAny = true;
    }

    // Load drop-in *.cfg files from configs/tf2modelmanager/<dropin_dir>/
    if (g_sDropinDir[0] != '\0')
    {
        char dropinPath[PLATFORM_MAX_PATH];
        BuildPath(Path_SM, dropinPath, sizeof(dropinPath), "configs/tf2modelmanager/%s", g_sDropinDir);

        DirectoryListing dir = OpenDirectory(dropinPath);
        if (dir != null)
        {
            char entry[PLATFORM_MAX_PATH];
            FileType ftype;
            while (dir.GetNext(entry, sizeof(entry), ftype))
            {
                if (ftype != FileType_File)
                {
                    continue;
                }

                int len = strlen(entry);
                if (len <= 4 || !StrEqual(entry[len - 4], ".cfg", false))
                {
                    continue;
                }

                char fullPath[PLATFORM_MAX_PATH];
                FormatEx(fullPath, sizeof(fullPath), "%s/%s", dropinPath, entry);
                Item_ParseConfigFile(fullPath);
                loadedAny = true;
            }
            delete dir;
        }
    }

    if (!loadedAny)
    {
        LogError("[TF2] Model Manager: No model config files found (checked \"%s\" and drop-in dir \"%s\").", mainPath, g_sDropinDir);
    }
}

void Item_ParseConfigFile(const char[] filePath)
{
    KeyValues kv = new KeyValues("tf2_modelmanager");
    if (!kv.ImportFromFile(filePath))
    {
        LogError("[TF2] Model Manager: Failed to parse KeyValues file \"%s\".", filePath);
        delete kv;
        return;
    }

    if (!kv.GotoFirstSubKey(false))
    {
        LogError("[TF2] Model Manager: Config \"%s\" has no model sections.", filePath);
        delete kv;
        return;
    }

    char lineBuf[256];
    do
    {
        if (g_Items.Length >= g_iMaxItems)
        {
            LogMessage("[TF2] Model Manager: Reached max model cap (%d); remaining entries skipped to protect precache tables.", g_iMaxItems);
            break;
        }

        ModelItem item;
        kv.GetSectionName(item.name, sizeof(item.name));
        TrimString(item.name);

        if (item.name[0] == '\0')
        {
            continue;
        }

        char lowerName[MAX_ITEM_NAME];
        strcopy(lowerName, sizeof(lowerName), item.name);
        StringToLower(lowerName);

        int existingIdx = -1;
        if (g_ItemIndexByName.GetValue(lowerName, existingIdx))
        {
            LogError("[TF2] Model Manager: Duplicate model name \"%s\" in \"%s\": skipping duplicate.", item.name, filePath);
            continue;
        }

        kv.GetString("model", item.model, sizeof(item.model), "");
        TrimString(item.model);

        kv.GetString("flags", lineBuf, sizeof(lineBuf), "");
        item.flags = ParseTokenBitmask(lineBuf, g_ItemFlagTable);

        kv.GetString("bodygroups", lineBuf, sizeof(lineBuf), "");
        item.bodygroupFlags = ParseBodygroupBitmask(lineBuf);

        kv.GetString("classes", lineBuf, sizeof(lineBuf), "ALL");
        item.classes = ParseTokenBitmask(lineBuf, g_ClassFlagTable);

        kv.GetString("teams", lineBuf, sizeof(lineBuf), "ALL");
        item.teams = ParseTokenBitmask(lineBuf, g_TeamFlagTable);

        kv.GetString("admin", lineBuf, sizeof(lineBuf), "");
        NormalizeAdminOverrides(item.adminOverrides, sizeof(item.adminOverrides), lineBuf);

        kv.GetString("steamid", item.steamIds, sizeof(item.steamIds), "");
        TrimString(item.steamIds);
        if (item.steamIds[0] != '\0')
        {
            item.flags |= FLAG_REQUIRES_STEAMID;
        }

        if (!(item.flags & FLAG_INVISIBLE))
        {
            if (item.model[0] == '\0' || !FileExists(item.model, true))
            {
                LogError("[TF2] Model Manager: Model file \"%s\" (item \"%s\") not found. Excluding from list.", item.model, item.name);
                continue;
            }

            ProcessModelDependencies(item.model);
            PrecacheModel(item.model, true);
            AddFileToDownloadsTable(item.model);
        }

        int newIdx = g_Items.PushArray(item);
        g_ItemIndexByName.SetValue(lowerName, newIdx);
        Item_ParseRefits(kv, newIdx);
    }
    while (kv.GotoNextKey(false));

    delete kv;
}

// Optional "cosmetics" block: "<stock cosmetic model>" "<refit made for this body>".
// Refit files are precached and downloaded through the model's .dep file.
void Item_ParseRefits(KeyValues kv, int itemIndex)
{
    if (!kv.JumpToKey("cosmetics", false))
    {
        return;
    }

    if (kv.GotoFirstSubKey(false))
    {
        char stockModel[PLATFORM_MAX_PATH], refit[PLATFORM_MAX_PATH], key[PLATFORM_MAX_PATH + 8];
        do
        {
            kv.GetSectionName(stockModel, sizeof(stockModel));
            kv.GetString(NULL_STRING, refit, sizeof(refit), "");
            StringToLower(stockModel);
            StringToLower(refit);
            if (refit[0] == '\0' || !FileExists(refit, true))
            {
                continue;
            }
            PrecacheModel(refit, true);
            ProcessModelDependencies(refit);
            FormatEx(key, sizeof(key), "%d|%s", itemIndex, stockModel);
            g_Refits.SetString(key, refit);
            g_RefitStock.SetString(refit, stockModel);
        }
        while (kv.GotoNextKey(false));
        kv.GoBack();
    }
    kv.GoBack();
}

// Swaps the client's cosmetics to the refits of their model, or back to stock.
void ApplyRefits(int client, int itemIndex, bool toRefit)
{
    static const char wearableClasses[][] = { "tf_wearable", "tf_wearable_demoshield", "tf_wearable_razorback" };
    char model[PLATFORM_MAX_PATH], swap[PLATFORM_MAX_PATH], key[PLATFORM_MAX_PATH + 8];

    for (int c = 0; c < sizeof(wearableClasses); c++)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, wearableClasses[c])) != -1)
        {
            // item 65535: not a cosmetic (eternal_loadout's coloured Australium weapons)
            if (GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity") != client
                || GetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex") == 65535)
            {
                continue;
            }
            GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
            StringToLower(model);

            if (toRefit)
            {
                FormatEx(key, sizeof(key), "%d|%s", itemIndex, model);
                if (!g_Refits.GetString(key, swap, sizeof(swap)))
                {
                    // No refit for this one: it would clip through the model, so it's hidden.
                    SetEntityRenderMode(ent, RENDER_TRANSCOLOR);
                    SetEntityRenderColor(ent, 255, 255, 255, 0);
                    continue;
                }
            }
            else
            {
                SetEntityRenderMode(ent, RENDER_NORMAL);
                SetEntityRenderColor(ent, 255, 255, 255, 255);
                if (!g_RefitStock.GetString(model, swap, sizeof(swap)))
                {
                    continue;
                }
            }

            SetEntityModel(ent, swap);
            // Econ items draw from the override slots when they are set.
            int index = GetEntProp(ent, Prop_Send, "m_nModelIndex");
            for (int i = 0; i < 4; i++)
            {
                if (i == 0 || GetEntProp(ent, Prop_Send, "m_nModelIndexOverrides", _, i) != 0)
                {
                    SetEntProp(ent, Prop_Send, "m_nModelIndexOverrides", index, _, i);
                }
            }
        }
    }
}

void ProcessModelDependencies(const char[] modelPath)
{
    // Auto-add standard Source companion files (.vvd, .dx80.vtx, .dx90.vtx, .sw.vtx, .phy)
    int len = strlen(modelPath);
    if (len > 4 && StrEqual(modelPath[len - 4], ".mdl", false))
    {
        char basePath[PLATFORM_MAX_PATH];
        strcopy(basePath, sizeof(basePath), modelPath);
        basePath[len - 4] = '\0';

        char companionPath[PLATFORM_MAX_PATH];
        for (int i = 0; i < sizeof(g_sModelCompanionExts); i++)
        {
            FormatEx(companionPath, sizeof(companionPath), "%s%s", basePath, g_sModelCompanionExts[i]);
            if (FileExists(companionPath, true))
            {
                AddFileToDownloadsTable(companionPath);
            }
        }
    }

    // Read optional .dep file (never aborts outer config parse on error)
    char depPath[PLATFORM_MAX_PATH];
    FormatEx(depPath, sizeof(depPath), "%s.dep", modelPath);
    if (!FileExists(depPath, true))
    {
        return;
    }

    File depFile = OpenFile(depPath, "r", true);
    if (depFile == null)
    {
        LogError("[TF2] Model Manager: Could not open dependencies file \"%s\": continuing without it.", depPath);
        return;
    }

    char line[PLATFORM_MAX_PATH];
    while (!depFile.EndOfFile() && depFile.ReadLine(line, sizeof(line)))
    {
        CleanString(line);
        if (line[0] == '\0' || (line[0] == '/' && line[1] == '/'))
        {
            continue;
        }

        if (!FileExists(line, true))
        {
            continue;
        }

        // Materials only need downloading: the model loads them. Precaching them as decals
        // overflows the decal table (512) once a few models are installed and kills the server.
        int lineLen = strlen(line);
        if (lineLen > 4 && StrEqual(line[lineLen - 4], ".mdl", false))
        {
            PrecacheModel(line, true);
        }
        else if (lineLen > 4 && StrEqual(line[lineLen - 4], ".pcf", false))
        {
            PrecacheGeneric(line, true);
        }

        if (StrContains(line, ".dx80.vtx", false) == -1 && StrContains(line, ".sw.vtx", false) == -1)
        {
            AddFileToDownloadsTable(line);
        }
    }

    delete depFile;
}

int ParseTokenBitmask(const char[] input, ArrayList table)
{
    if (input[0] == '\0')
    {
        return 0;
    }

    char normalized[256];
    strcopy(normalized, sizeof(normalized), input);
    ReplaceString(normalized, sizeof(normalized), ",", " ");
    ReplaceString(normalized, sizeof(normalized), ";", " ");
    ReplaceString(normalized, sizeof(normalized), "|", " ");

    char tokens[MAX_FLAG_TOKENS][MAX_FLAG_TOKEN_LEN];
    int tokenCount = ExplodeString(normalized, " ", tokens, MAX_FLAG_TOKENS, MAX_FLAG_TOKEN_LEN);

    int mask = 0;
    TokenBitDef def;
    int tableLen = table.Length;

    for (int t = 0; t < tokenCount; t++)
    {
        TrimString(tokens[t]);
        if (tokens[t][0] == '\0')
        {
            continue;
        }

        for (int i = 0; i < tableLen; i++)
        {
            table.GetArray(i, def);
            if (StrEqual(tokens[t], def.token, false))
            {
                mask |= def.bit;
                break;
            }
        }
    }

    return mask;
}

int ParseBodygroupBitmask(const char[] input)
{
    if (input[0] == '\0')
    {
        return 0;
    }

    char normalized[256];
    strcopy(normalized, sizeof(normalized), input);
    ReplaceString(normalized, sizeof(normalized), ",", " ");
    ReplaceString(normalized, sizeof(normalized), ";", " ");
    ReplaceString(normalized, sizeof(normalized), "|", " ");

    char tokens[MAX_FLAG_TOKENS][MAX_FLAG_TOKEN_LEN];
    int tokenCount = ExplodeString(normalized, " ", tokens, MAX_FLAG_TOKENS, MAX_FLAG_TOKEN_LEN);

    int mask = 0;
    BodygroupDef def;
    int tableLen = g_BodygroupTable.Length;

    for (int t = 0; t < tokenCount; t++)
    {
        TrimString(tokens[t]);
        if (tokens[t][0] == '\0')
        {
            continue;
        }

        for (int i = 0; i < tableLen; i++)
        {
            g_BodygroupTable.GetArray(i, def);
            if (StrEqual(tokens[t], def.token, false))
            {
                mask |= def.flagBit;
                break;
            }
        }
    }

    return mask;
}

void NormalizeAdminOverrides(char[] destination, int maxLen, const char[] rawOverrides)
{
    char work[MAX_ADMIN_OVERRIDES];
    strcopy(work, sizeof(work), rawOverrides);
    TrimString(work);
    ReplaceString(work, sizeof(work), ",", " ");
    ReplaceString(work, sizeof(work), ";", " ");

    char tokens[MAX_OVERRIDE_TOKENS][MAX_OVERRIDE_TOKEN_LEN];
    int count = ExplodeString(work, " ", tokens, MAX_OVERRIDE_TOKENS, MAX_OVERRIDE_TOKEN_LEN);

    destination[0] = '\0';
    for (int i = 0; i < count; i++)
    {
        TrimString(tokens[i]);
        if (tokens[i][0] == '\0')
        {
            continue;
        }

        if (destination[0] != '\0')
        {
            StrCat(destination, maxLen, ";;");
        }
        StrCat(destination, maxLen, tokens[i]);
    }
}

bool Item_IsWearable(int client, int itemIndex, bool adminForce = false)
{
    if (itemIndex < 0 || itemIndex >= g_Items.Length)
    {
        return false;
    }

    // Bots wear only what anyone may wear, never on the robot/boss/zombie side.
    if (IsFakeClient(client))
    {
        ModelItem botItem;
        g_Items.GetArray(itemIndex, botItem);
        return !IsModeBlu(client)
            && !(botItem.flags & (FLAG_ADMIN_ONLY | FLAG_REQUIRES_STEAMID | FLAG_INVISIBLE))
            && botItem.adminOverrides[0] == '\0'
            && (Client_ClassFlags(client) & botItem.classes)
            && (Client_TeamFlags(client) & botItem.teams);
    }

    if (g_iPlayerFlags[client] & PLAYER_OVERRIDE)
    {
        return true;
    }

    ModelItem item;
    g_Items.GetArray(itemIndex, item);

    if (!adminForce)
    {
        if ((item.flags & FLAG_ADMIN_ONLY) && !IsUserAdmin(client))
        {
            return false;
        }

        if (!ClientHasItemOverrides(client, item.adminOverrides))
        {
            return false;
        }

        if (g_bAdminOverride && CheckCommandAccess(client, "tf_models_admin_override_access", ADMFLAG_ROOT, true))
        {
            return true;
        }
    }

    if (!(Client_ClassFlags(client) & item.classes))
    {
        return false;
    }

    if (!(Client_TeamFlags(client) & item.teams))
    {
        return false;
    }

    if (!adminForce && (item.flags & FLAG_REQUIRES_STEAMID))
    {
        if (!ClientMatchesSteamIdList(client, item.steamIds))
        {
            return false;
        }
    }

    return true;
}

bool ClientHasItemOverrides(int client, const char[] overrides)
{
    if (overrides[0] == '\0')
    {
        return true;
    }

    char tokens[MAX_OVERRIDE_TOKENS][MAX_OVERRIDE_TOKEN_LEN];
    int count = ExplodeString(overrides, ";;", tokens, MAX_OVERRIDE_TOKENS, MAX_OVERRIDE_TOKEN_LEN);
    for (int i = 0; i < count; i++)
    {
        if (tokens[i][0] == '\0')
        {
            continue;
        }

        if (!CheckCommandAccess(client, tokens[i], 0))
        {
            return false;
        }
    }

    return true;
}

bool ClientMatchesSteamIdList(int client, const char[] steamIdList)
{
    if (IsFakeClient(client))
    {
        return false;
    }

    char auth2[MAX_AUTH_LEN];
    char auth3[MAX_AUTH_LEN];
    char auth64[MAX_AUTH_LEN];

    bool has2  = GetClientAuthId(client, AuthId_Steam2, auth2, sizeof(auth2));
    bool has3  = GetClientAuthId(client, AuthId_Steam3, auth3, sizeof(auth3));
    bool has64 = GetClientAuthId(client, AuthId_SteamID64, auth64, sizeof(auth64));

    if (!has2 && !has3 && !has64)
    {
        return false;
    }

    char normalized[MAX_STEAMID_LIST];
    strcopy(normalized, sizeof(normalized), steamIdList);
    ReplaceString(normalized, sizeof(normalized), ",", " ");
    ReplaceString(normalized, sizeof(normalized), ";", " ");

    char tokens[MAX_FLAG_TOKENS][MAX_AUTH_LEN];
    int count = ExplodeString(normalized, " ", tokens, MAX_FLAG_TOKENS, MAX_AUTH_LEN);
    for (int i = 0; i < count; i++)
    {
        TrimString(tokens[i]);
        if (tokens[i][0] == '\0')
        {
            continue;
        }

        if ((has2 && StrEqual(tokens[i], auth2, false)) ||
            (has3 && StrEqual(tokens[i], auth3, false)) ||
            (has64 && StrEqual(tokens[i], auth64, false)))
        {
            return true;
        }
    }

    return false;
}

int Item_FindDefaultItem(int client)
{
    int flagFilter = 0;
    if (g_bForceAdmins && IsUserAdmin(client))
    {
        flagFilter = FLAG_ADMIN_DEFAULT;
    }
    else if (g_bForceUsers)
    {
        flagFilter = FLAG_USER_DEFAULT;
    }

    if (flagFilter == 0)
    {
        return -1;
    }

    ModelItem item;
    int total = g_Items.Length;
    for (int i = 0; i < total; i++)
    {
        g_Items.GetArray(i, item);
        if (!(item.flags & flagFilter))
        {
            continue;
        }

        if (Item_IsWearable(client, i, false))
        {
            return i;
        }
    }

    return -1;
}

int Item_RetrieveSlotCookie(int client)
{
    if (IsFakeClient(client) || !AreClientCookiesCached(client))
    {
        return -1;
    }

    TFClassType playerClass = TF2_GetPlayerClass(client);
    int clsIdx = view_as<int>(playerClass);
    if (clsIdx <= 0 || clsIdx >= sizeof(g_hCookies))
    {
        return -1;
    }

    char cookieVal[MAX_ITEM_NAME];
    g_hCookies[clsIdx].Get(client, cookieVal, sizeof(cookieVal));
    TrimString(cookieVal);

    if (cookieVal[0] == '\0' || StrEqual(cookieVal, "-1"))
    {
        return -1;
    }

    // Lookup by name (case-insensitive)
    char lowerVal[MAX_ITEM_NAME];
    strcopy(lowerVal, sizeof(lowerVal), cookieVal);
    StringToLower(lowerVal);

    int itemIndex = -1;
    if (g_ItemIndexByName.GetValue(lowerVal, itemIndex))
    {
        return itemIndex;
    }

    // Legacy numeric cookie migration (v1.0.4 stored integer indices)
    int parsedIdx = -1;
    if (StringToIntEx(cookieVal, parsedIdx) == strlen(cookieVal) && parsedIdx >= 0 && parsedIdx < g_Items.Length)
    {
        ModelItem item;
        g_Items.GetArray(parsedIdx, item);
        g_hCookies[clsIdx].Set(client, item.name);
        return parsedIdx;
    }

    return -1;
}

void Item_SetSlotCookie(int client)
{
    if (IsFakeClient(client) || !AreClientCookiesCached(client))
    {
        return;
    }

    TFClassType playerClass = IsPlayerAlive(client)
        ? TF2_GetPlayerClass(client)
        : view_as<TFClassType>(GetEntProp(client, Prop_Send, "m_iDesiredPlayerClass"));

    int clsIdx = view_as<int>(playerClass);
    if (clsIdx <= 0 || clsIdx >= sizeof(g_hCookies))
    {
        return;
    }

    int itemIndex = g_iPlayerItem[client];
    if (itemIndex < 0 || itemIndex >= g_Items.Length)
    {
        g_hCookies[clsIdx].Set(client, "");
        return;
    }

    ModelItem item;
    g_Items.GetArray(itemIndex, item);
    g_hCookies[clsIdx].Set(client, item.name);
}

int Client_ClassFlags(int client)
{
    TFClassType playerClass = IsPlayerAlive(client)
        ? TF2_GetPlayerClass(client)
        : view_as<TFClassType>(GetEntProp(client, Prop_Send, "m_iDesiredPlayerClass"));

    return (1 << view_as<int>(playerClass));
}

int Client_TeamFlags(int client)
{
    return (1 << GetClientTeam(client));
}

Menu Menu_BuildMain()
{
    Menu menu = new Menu(Menu_Manager, MenuAction_DisplayItem | MenuAction_Display);
    menu.AddItem("equip",  "Menu_Equip");
    menu.AddItem("remove", "Menu_Remove");
    menu.SetTitle("Menu_Main");
    return menu;
}

Menu Menu_BuildItemList(int client)
{
    Menu menu = new Menu(Menu_Manager);
    ModelItem item;
    int total = g_Items.Length;

    for (int i = 0; i < total; i++)
    {
        if (!Item_IsWearable(client, i, false))
        {
            continue;
        }

        g_Items.GetArray(i, item);
        if (item.flags & FLAG_HIDDEN)
        {
            continue;
        }

        menu.AddItem(item.name, item.name);
    }

    menu.SetTitle("%T", "Menu_SelectItem", client);
    return menu;
}

public int Menu_Manager(Menu menu, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            if (!IsValidClient(param1))
            {
                return 0;
            }

            if (menu == g_hMenuMain)
            {
                char info[16];
                menu.GetItem(param2, info, sizeof(info));

                if (StrEqual(info, "equip"))
                {
                    Menu listMenu = Menu_BuildItemList(param1);
                    if (listMenu.ItemCount == 0)
                    {
                        delete listMenu;
                        MC_PrintToChat(param1, "{gold}[RedeEternalBR]{default} Nenhum modelo disponível para esta classe ou time.");
                        return 0;
                    }
                    listMenu.Display(param1, MENU_TIME_FOREVER);
                }
                else if (StrEqual(info, "remove"))
                {
                    Item_Remove(param1, false);
                    RemoveValveHat(param1, true);
                    HideWeapons(param1, true);
                    Item_SetSlotCookie(param1);
                    MC_PrintToChat(param1, "%t", "Message_RemovedItem");
                }
            }
            else
            {
                char itemName[MAX_ITEM_NAME];
                menu.GetItem(param2, itemName, sizeof(itemName));

                char lowerName[MAX_ITEM_NAME];
                strcopy(lowerName, sizeof(lowerName), itemName);
                StringToLower(lowerName);

                int itemIndex = -1;
                if (!g_ItemIndexByName.GetValue(lowerName, itemIndex) || !Item_Equip(param1, itemIndex, false))
                {
                    MC_PrintToChat(param1, "{gold}[RedeEternalBR]{default} O modelo escolhido não está disponível agora.");
                    return 0;
                }

                Item_SetSlotCookie(param1);
                ModelItem item;
                g_Items.GetArray(itemIndex, item);
                MC_PrintToChat(param1, "%t", "Message_EquippedItem", item.name);
            }
        }

        case MenuAction_DisplayItem:
        {
            char phrase[64];
            menu.GetItem(param2, "", 0, _, phrase, sizeof(phrase));
            char translated[128];
            FormatEx(translated, sizeof(translated), "%T", phrase, param1);
            return RedrawMenuItem(translated);
        }

        case MenuAction_Display:
        {
            if (menu == g_hMenuMain)
            {
                Panel panel = view_as<Panel>(param2);
                char translated[128];
                FormatEx(translated, sizeof(translated), "%T", "Menu_Main", param1);
                panel.SetTitle(translated);
            }
        }

        case MenuAction_End:
        {
            if (menu != g_hMenuMain)
            {
                delete menu;
            }
        }
    }

    return 0;
}

public Action Cmd_BlockTriggers(int client, const char[] command, int argc)
{
    if (!g_bBlockTriggers || !IsValidClient(client) || argc < 1)
    {
        return Plugin_Continue;
    }

    char arg[64];
    GetCmdArg(1, arg, sizeof(arg));
    TrimString(arg);

    if (arg[0] != '!')
    {
        return Plugin_Continue;
    }

    // Extract first word in case of "!mm extra"
    char firstWord[64];
    BreakString(arg[1], firstWord, sizeof(firstWord));

    for (int i = 0; i < sizeof(g_sMenuCommands); i++)
    {
        if (StrEqual(firstWord, g_sMenuCommands[i], false))
        {
            return Plugin_Handled;
        }
    }

    return Plugin_Continue;
}

public Action Cmd_Menu(int client, int args)
{
    if (!IsValidClient(client))
    {
        ReplyToCommand(client, "[TF2] Command is in-game only.");
        return Plugin_Handled;
    }

    if (!CheckCommandAccess(client, "tf_models", 0))
    {
        MC_PrintToChat(client, "%t", "Error_AccessLevel");
        return Plugin_Handled;
    }

    if (!IsUserAdmin(client) && (g_iPlayerFlags[client] & PLAYER_LOCK))
    {
        MC_PrintToChat(client, "%t", "Error_EquipmentLocked");
        return Plugin_Handled;
    }

    if (g_hMenuMain != null)
    {
        g_hMenuMain.Display(client, MENU_TIME_FOREVER);
    }

    return Plugin_Handled;
}

public Action Cmd_EquipItem(int client, int args)
{
    if (args < 2)
    {
        ReplyToCommand(client, "[TF2] Usage: tf_models_equip <#id|name> <item name>");
        return Plugin_Handled;
    }

    char fullArgs[256];
    GetCmdArgString(fullArgs, sizeof(fullArgs));

    char targetArg[64];
    int pos = BreakString(fullArgs, targetArg, sizeof(targetArg));
    if (pos == -1)
    {
        ReplyToCommand(client, "[TF2] Usage: tf_models_equip <#id|name> <item name>");
        return Plugin_Handled;
    }

    char itemQuery[MAX_ITEM_NAME];
    strcopy(itemQuery, sizeof(itemQuery), fullArgs[pos]);
    TrimString(itemQuery);
    StripQuotes(itemQuery);

    int matchedIndex = -1;
    int matchCount = 0;
    char matchNames[256];
    ModelItem item;

    int total = g_Items.Length;
    for (int i = 0; i < total; i++)
    {
        g_Items.GetArray(i, item);
        if (StrEqual(item.name, itemQuery, false))
        {
            matchedIndex = i;
            matchCount = 1;
            break;
        }
        else if (StrContains(item.name, itemQuery, false) != -1)
        {
            matchCount++;
            matchedIndex = i;
            if (matchCount == 1)
            {
                strcopy(matchNames, sizeof(matchNames), item.name);
            }
            else
            {
                StrCat(matchNames, sizeof(matchNames), ", ");
                StrCat(matchNames, sizeof(matchNames), item.name);
            }
        }
    }

    if (matchedIndex == -1)
    {
        ReplyToCommand(client, "[TF2] Unknown item: \"%s\"", itemQuery);
        return Plugin_Handled;
    }

    if (matchCount != 1)
    {
        ReplyToCommand(client, "[TF2] Multiple items matched \"%s\". Try: %s", itemQuery, matchNames);
        return Plugin_Handled;
    }

    char targetName[MAX_TARGET_LENGTH];
    int targetList[MAXPLAYERS];
    bool tnIsMl = false;
    int targetCount = ProcessTargetString(
        targetArg, client, targetList, MAXPLAYERS,
        COMMAND_FILTER_CONNECTED, targetName, sizeof(targetName), tnIsMl
    );

    if (targetCount <= 0)
    {
        ReplyToTargetError(client, targetCount);
        return Plugin_Handled;
    }

    g_Items.GetArray(matchedIndex, item);

    char msgBuf[MC_MAX_MESSAGE_LENGTH];
    SetGlobalTransTarget(client);
    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];
        if (!IsValidClient(target))
        {
            continue;
        }

        if (!Item_IsWearable(target, matchedIndex, true))
        {
            if (client != 0)
            {
                MC_PrintToChat(client, "%t", "Error_CantWear", target);
            }
            else
            {
                FormatEx(msgBuf, sizeof(msgBuf), "%t", "Error_CantWear", target);
                MC_RemoveTags(msgBuf, sizeof(msgBuf));
                ReplyToCommand(client, "%s", msgBuf);
            }
            continue;
        }

        Item_Equip(target, matchedIndex, true);
        Item_SetSlotCookie(target);
        MC_PrintToChat(target, "%t", "Message_ForcedEquip", item.name);
    }

    if (tnIsMl)
    {
        ReplyToCommand(client, "[TF2] Forced model '%s' on %t", item.name, targetName);
    }
    else
    {
        ReplyToCommand(client, "[TF2] Forced model '%s' on %s", item.name, targetName);
    }

    return Plugin_Handled;
}

public Action Cmd_RemoveItem(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "[TF2] Usage: tf_models_remove <#id|name>");
        return Plugin_Handled;
    }

    char targetArg[64];
    GetCmdArg(1, targetArg, sizeof(targetArg));

    char targetName[MAX_TARGET_LENGTH];
    int targetList[MAXPLAYERS];
    bool tnIsMl = false;
    int targetCount = ProcessTargetString(
        targetArg, client, targetList, MAXPLAYERS,
        COMMAND_FILTER_CONNECTED, targetName, sizeof(targetName), tnIsMl
    );

    if (targetCount <= 0)
    {
        ReplyToTargetError(client, targetCount);
        return Plugin_Handled;
    }

    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];
        if (!IsValidClient(target))
        {
            continue;
        }

        Item_Remove(target, false);
        RemoveValveHat(target, true);
        HideWeapons(target, true);
        Item_SetSlotCookie(target);
        MC_PrintToChat(target, "%t", "Message_ForcedRemove");
    }

    return Plugin_Handled;
}

public Action Cmd_LockEquipment(int client, int args)
{
    if (args < 2)
    {
        ReplyToCommand(client, "[TF2] Usage: tf_models_lock <#id|name> <0|1>");
        return Plugin_Handled;
    }

    char targetArg[64];
    char stateArg[8];
    GetCmdArg(1, targetArg, sizeof(targetArg));
    GetCmdArg(2, stateArg, sizeof(stateArg));

    char targetName[MAX_TARGET_LENGTH];
    int targetList[MAXPLAYERS];
    bool tnIsMl = false;
    int targetCount = ProcessTargetString(
        targetArg, client, targetList, MAXPLAYERS,
        COMMAND_FILTER_CONNECTED, targetName, sizeof(targetName), tnIsMl
    );

    if (targetCount <= 0)
    {
        ReplyToTargetError(client, targetCount);
        return Plugin_Handled;
    }

    bool lockState = (StringToInt(stateArg) != 0);
    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];
        if (!IsValidClient(target) || IsUserAdmin(target))
        {
            continue;
        }

        if (lockState)
        {
            g_iPlayerFlags[target] |= PLAYER_LOCK;
            MC_PrintToChat(target, "%t", "Message_Locked");
        }
        else
        {
            g_iPlayerFlags[target] &= ~PLAYER_LOCK;
            MC_PrintToChat(target, "%t", "Message_Unlocked");
        }
    }

    if (tnIsMl)
    {
        ReplyToCommand(client, "[RedeEternalBR] Modelo %s para %t", lockState ? "travado" : "destravado", targetName);
    }
    else
    {
        ReplyToCommand(client, "[RedeEternalBR] Modelo %s para %s", lockState ? "travado" : "destravado", targetName);
    }

    return Plugin_Handled;
}

public Action Cmd_OverrideEquipment(int client, int args)
{
    if (args < 2)
    {
        ReplyToCommand(client, "[TF2] Usage: tf_models_override <#id|name> <0|1>");
        return Plugin_Handled;
    }

    char targetArg[64];
    char stateArg[8];
    GetCmdArg(1, targetArg, sizeof(targetArg));
    GetCmdArg(2, stateArg, sizeof(stateArg));

    char targetName[MAX_TARGET_LENGTH];
    int targetList[MAXPLAYERS];
    bool tnIsMl = false;
    int targetCount = ProcessTargetString(
        targetArg, client, targetList, MAXPLAYERS,
        COMMAND_FILTER_CONNECTED, targetName, sizeof(targetName), tnIsMl
    );

    if (targetCount <= 0)
    {
        ReplyToTargetError(client, targetCount);
        return Plugin_Handled;
    }

    bool overrideState = (StringToInt(stateArg) != 0);
    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];
        if (!IsValidClient(target))
        {
            continue;
        }

        if (overrideState)
        {
            g_iPlayerFlags[target] |= PLAYER_OVERRIDE;
            MC_PrintToChat(target, "%t", "Message_Override_On");
        }
        else
        {
            g_iPlayerFlags[target] &= ~PLAYER_OVERRIDE;
            MC_PrintToChat(target, "%t", "Message_Override_Off");
        }
    }

    if (tnIsMl)
    {
        ReplyToCommand(client, "[RedeEternalBR] Liberação de modelos %s para %t", overrideState ? "ligada" : "desligada", targetName);
    }
    else
    {
        ReplyToCommand(client, "[RedeEternalBR] Liberação de modelos %s para %s", overrideState ? "ligada" : "desligada", targetName);
    }

    return Plugin_Handled;
}

public Action Cmd_Reload(int client, int args)
{
    // Item indices change after a reload, so take every model off and put it back by name.
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsValidClient(i))
        {
            Item_Remove(i, false);
        }
    }

    SyncCvarsFromHandles();
    Item_ParseAllConfigs();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsValidClient(i) && !IsFakeClient(i) && IsPlayerAlive(i))
        {
            CreateTimer(0.1, Timer_EquipItem, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
        }
    }

    delete g_hMenuMain;
    g_hMenuMain = Menu_BuildMain();

    ReplyToCommand(client, "[TF2] Model Manager: model list reloaded, found %d models.", g_Items.Length);
    return Plugin_Handled;
}

public Action Timer_Welcome(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!IsValidClient(client))
    {
        return Plugin_Stop;
    }

    MC_PrintToChat(client, "%t", "Announce_Plugin", PLUGIN_NAME, PLUGIN_VERSION, PLUGIN_AUTHOR);
    return Plugin_Stop;
}

public Action Timer_Announce(Handle timer)
{
    if (!g_bAnnounce)
    {
        return Plugin_Continue;
    }

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsValidClient(client) || IsFakeClient(client))
        {
            continue;
        }

        if (!CheckCommandAccess(client, "tf_models", 0))
        {
            continue;
        }

        MC_PrintToChat(client, "%t", "Announce_Command");
    }

    return Plugin_Continue;
}

// BODYGROUPS, WEAPONS & COSMETICS
int CalculateBodyGroups(int client)
{
    int bodyGroups = g_iPlayerBGroups[client];
    int itemIndex = g_iPlayerItem[client];
    if (itemIndex < 0 || itemIndex >= g_Items.Length)
    {
        return bodyGroups;
    }

    ModelItem item;
    g_Items.GetArray(itemIndex, item);
    int itemGroups = item.bodygroupFlags;
    bool hideHats = view_as<bool>(item.flags & FLAG_HIDE_HATS);
    if (itemGroups == 0 && !hideHats)
    {
        return bodyGroups;
    }

    TFClassType playerClass = TF2_GetPlayerClass(client);
    BodygroupDef def;
    int len = g_BodygroupTable.Length;
    for (int i = 0; i < len; i++)
    {
        g_BodygroupTable.GetArray(i, def);
        if (def.playerClass != playerClass)
        {
            continue;
        }
        // Cosmetics hide parts of the body (shoes hide the feet). Ours are taken off, so
        // what they hid comes back, or the model is left without feet.
        if (hideHats && StrContains(def.token, "HIDE_") == 0)
        {
            bodyGroups &= ~def.gameBit;
        }
        if (itemGroups & def.flagBit)
        {
            bodyGroups |= def.gameBit;
        }
    }

    return bodyGroups;
}

void HideWeapons(int client, bool unhide = false)
{
    SetWearablesVisibility(client, true, unhide);

    int maxWeapons = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
    for (int i = 0; i < maxWeapons; i++)
    {
        int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
        if (weapon <= MaxClients || !IsValidEntity(weapon))
        {
            continue;
        }

        char classname[64];
        if (GetEntityClassname(weapon, classname, sizeof(classname)) && StrContains(classname, "weapon", false) != -1)
        {
            SetEntityRenderMode(weapon, unhide ? RENDER_NORMAL : RENDER_TRANSCOLOR);
            SetEntityRenderColor(weapon, 255, 255, 255, unhide ? 255 : 5);
        }
    }
}

void RemoveValveHat(int client, bool unhide = false)
{
    SetWearablesVisibility(client, false, unhide);

    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "tf_powerup_bottle")) != -1)
    {
        if (GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity") == client)
        {
            SetEntityRenderMode(ent, unhide ? RENDER_NORMAL : RENDER_TRANSCOLOR);
            SetEntityRenderColor(ent, 255, 255, 255, unhide ? 255 : 0);
        }
    }
}

void SetWearablesVisibility(int client, bool gameplayOnly, bool unhide)
{
    static const char wearableClasses[][] =
    {
        "tf_wearable",
        "tf_wearable_demoshield",
        "tf_wearable_razorback"
    };

    for (int c = 0; c < sizeof(wearableClasses); c++)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, wearableClasses[c])) != -1)
        {
            // item 65535: not a cosmetic (eternal_loadout's coloured Australium weapons)
            if (GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity") != client
                || GetEntProp(ent, Prop_Send, "m_iItemDefinitionIndex") == 65535)
            {
                continue;
            }

            bool isGameplay = IsGameplayWearable(ent, wearableClasses[c]);
            if (isGameplay != gameplayOnly)
            {
                continue;
            }

            // An invisible cosmetic still hides body parts on the client (shoes take the feet off
            // FemmeScout), so a model that takes no cosmetics loses them until the next resupply.
            if (!unhide && !gameplayOnly)
            {
                TF2_RemoveWearable(client, ent);
                continue;
            }

            SetEntityRenderMode(ent, unhide ? RENDER_NORMAL : RENDER_TRANSCOLOR);
            SetEntityRenderColor(ent, 255, 255, 255, unhide ? 255 : 0);
        }
    }
}

bool IsGameplayWearable(int entity, const char[] classname)
{
    if (StrEqual(classname, "tf_wearable_demoshield") || StrEqual(classname, "tf_wearable_razorback"))
    {
        return true;
    }

    int defIdx = GetEntProp(entity, Prop_Send, "m_iItemDefinitionIndex");
    for (int i = 0; i < sizeof(g_iGameplayWearableDefs); i++)
    {
        if (defIdx == g_iGameplayWearableDefs[i])
        {
            return true;
        }
    }

    return false;
}

bool IsUserAdmin(int client)
{
    AdminId admin = GetUserAdmin(client);
    if (admin == INVALID_ADMIN_ID)
    {
        return false;
    }

    return view_as<bool>(GetAdminFlags(admin, Access_Effective) & (g_iAdminFlags | ADMFLAG_ROOT));
}

bool IsValidClient(int client)
{
    return (client > 0 && client <= MaxClients && IsClientInGame(client));
}

void CleanString(char[] buffer)
{
    int len = strlen(buffer);
    for (int i = 0; i < len; i++)
    {
        if (buffer[i] == '\r' || buffer[i] == '\n' || buffer[i] == '\t')
        {
            buffer[i] = ' ';
        }
    }
    TrimString(buffer);
}

void StringToLower(char[] buffer)
{
    int len = strlen(buffer);
    for (int i = 0; i < len; i++)
    {
        buffer[i] = CharToLower(buffer[i]);
    }
}

// The VSH boss (BLU on arena maps), the Zombie Infection zombies (BLU on zi_ maps) and the MvM
// robot players wear what their mode gives them; nothing of ours goes on top.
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
    // MvM: people on BLU are robots (eternal_mvmrobots)
    if (GameRules_GetProp("m_bPlayingMannVsMachine"))
    {
        return true;
    }
    char map[PLATFORM_MAX_PATH], name[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    GetMapDisplayName(map, name, sizeof(name));
    return StrContains(name, "zi_", false) == 0;
}

// A bot keeps the model it drew for a class until the map ends or it changes class.
int Bot_PickItem(int client)
{
    TFClassType playerClass = TF2_GetPlayerClass(client);
    if (g_iBotItemClass[client] == playerClass)
    {
        return g_iBotItem[client];
    }
    g_iBotItemClass[client] = playerClass;
    g_iBotItem[client] = -1;
    if (GetURandomFloat() >= g_hCvarBotChance.FloatValue)
    {
        return -1;
    }
    int picks[64], count;
    int total = g_Items.Length;
    for (int i = 0; i < total && count < sizeof(picks); i++)
    {
        if (Item_IsWearable(client, i))
        {
            picks[count++] = i;
        }
    }
    if (count > 0)
    {
        g_iBotItem[client] = picks[GetURandomInt() % count];
    }
    return g_iBotItem[client];
}

// Cosmetics given after the model (!itens, gifts, the bots' cosmetics) come in visible and put
// back the body parts they hide, like the feet under shoes. Each new one gets the model's rules.
public void OnEntityCreated(int entity, const char[] classname)
{
    if (StrEqual(classname, "tf_wearable") || StrEqual(classname, "tf_wearable_demoshield")
        || StrEqual(classname, "tf_wearable_razorback") || StrEqual(classname, "tf_powerup_bottle"))
    {
        SDKHook(entity, SDKHook_SpawnPost, Wearable_SpawnPost);
    }
}

void Wearable_SpawnPost(int entity)
{
    CreateTimer(0.1, Timer_WearableOwner, EntIndexToEntRef(entity), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_WearableOwner(Handle timer, int ref)
{
    int entity = EntRefToEntIndex(ref);
    if (entity == INVALID_ENT_REFERENCE)
    {
        return Plugin_Stop;
    }
    int client = GetEntPropEnt(entity, Prop_Send, "m_hOwnerEntity");
    if (client >= 1 && client <= MaxClients && g_iPlayerItem[client] != -1 && !g_bReapplyQueued[client])
    {
        g_bReapplyQueued[client] = true;
        RequestFrame(Frame_Reapply, GetClientUserId(client));
    }
    return Plugin_Stop;
}

void Frame_Reapply(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0)
    {
        return;
    }
    g_bReapplyQueued[client] = false;
    int itemIndex = g_iPlayerItem[client];
    if (!IsPlayerAlive(client) || IsModeBlu(client) || itemIndex < 0 || itemIndex >= g_Items.Length)
    {
        return;
    }
    ModelItem item;
    g_Items.GetArray(itemIndex, item);
    g_iPlayerBGroups[client] = GetEntProp(client, Prop_Send, "m_nBody");
    SetEntProp(client, Prop_Send, "m_nBody", CalculateBodyGroups(client));
    if (item.flags & FLAG_HIDE_HATS)
    {
        RemoveValveHat(client, false);
    }
    else
    {
        ApplyRefits(client, itemIndex, true);
    }
    if (item.flags & FLAG_HIDE_WEAPONS)
    {
        HideWeapons(client, false);
    }
}

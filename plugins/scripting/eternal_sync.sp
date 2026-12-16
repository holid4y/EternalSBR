// Eternal Sync: tells the Eternal launcher that this server's files can be installed before joining.
// It only adds the tag "esync:<host>" to sv_tags; the files come from the FastDL, listed by eternal-sync.py.

#include <sourcemod>

#pragma semicolon 1
#pragma newdecls required

#define PLUGIN_VERSION "1.0.0"
#define TAG_PREFIX     "esync:"
// Steam cuts the tags of a server at 127 characters.
#define MAX_TAGS       127

public Plugin myinfo =
{
    name        = "Eternal Sync",
    author      = "holid4y",
    description = "Lets players install this server's files from the Eternal launcher before joining",
    version     = PLUGIN_VERSION,
    url         = "https://www.redeeternal.com.br/en/sync/"
};

ConVar g_cvUrl;
ConVar g_cvAdvert;
ConVar g_cvSite;
ConVar g_cvTags;
ConVar g_cvDownloadUrl;
Handle g_hAdvert[MAXPLAYERS + 1];
char g_sProblem[192];

public void OnPluginStart()
{
    LoadTranslations("eternal_sync.phrases");

    g_cvUrl    = CreateConVar("eternal_sync_url", "", "Address of the folder with eternal-sync.json. Empty uses sv_downloadurl.");
    g_cvAdvert = CreateConVar("eternal_sync_advert", "45", "Seconds after joining to tell a player about Eternal Sync. 0 turns it off.", _, true, 0.0, true, 600.0);
    g_cvSite   = CreateConVar("eternal_sync_site", "https://www.redeeternal.com.br/launcher/", "Page shown to players who type !sync.");
    AutoExecConfig(true, "eternal_sync");

    g_cvTags        = FindConVar("sv_tags");
    g_cvDownloadUrl = FindConVar("sv_downloadurl");
    g_cvTags.AddChangeHook(OnAddressChanged);
    g_cvDownloadUrl.AddChangeHook(OnAddressChanged);
    g_cvUrl.AddChangeHook(OnAddressChanged);

    RegConsoleCmd("sm_sync", Cmd_Sync, "What Eternal Sync is and where to get it.");
    RegAdminCmd("sm_sync_status", Cmd_Status, ADMFLAG_CONFIG, "Shows what this server announces to the launcher.");
}

public void OnConfigsExecuted()
{
    UpdateTag();
}

public void OnPluginEnd()
{
    char tags[512];
    CopyOtherTags(tags, sizeof(tags));
    SetTags(tags);
}

void OnAddressChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    RequestFrame(UpdateTag);
}

// The game and the mode configs rewrite sv_tags, so the tag goes back in whenever it's gone.
void UpdateTag()
{
    char others[512], wanted[128], current[512];
    CopyOtherTags(others, sizeof(others));
    g_cvTags.GetString(current, sizeof(current));

    bool valid = BuildTag(wanted, sizeof(wanted));
    if (!valid)
        LogProblem();
    if (valid ? HasTag(current, wanted) && CountTags(current) == CountTags(others) + 1 : StrEqual(current, others))
        return;

    char tags[640];
    if (!valid)
        strcopy(tags, sizeof(tags), others);
    else if (others[0] == '\0')
        strcopy(tags, sizeof(tags), wanted);
    else
        Format(tags, sizeof(tags), "%s,%s", wanted, others);
    if (strlen(tags) > MAX_TAGS)
        LogMessage("sv_tags has %d characters and Steam only keeps %d: take some tags out so \"%s\" isn't cut.", strlen(tags), MAX_TAGS, wanted);
    SetTags(tags);
}

bool IsAlnum(char c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

bool ValidAddress(const char[] addr)
{
    int len = strlen(addr);
    if (len == 0 || len > 120)
        return false;
    int slash = FindCharInString(addr, '/');
    int hostLen = slash == -1 ? len : slash;
    if (hostLen < 4 || FindCharInString(addr, ':') != -1)
        return false;

    int dot = -1, labelStart = 0;
    for (int i = 0; i <= hostLen; i++)
    {
        if (i == hostLen || addr[i] == '.')
        {
            int labelLen = i - labelStart;
            if (labelLen < 1 || labelLen > 63 || !IsAlnum(addr[labelStart]) || !IsAlnum(addr[i - 1]))
                return false;
            if (i < hostLen)
                dot = i;
            labelStart = i + 1;
        }
        else if (!IsAlnum(addr[i]) && addr[i] != '-')
        {
            return false;
        }
    }
    // TLD must start with a letter and have at least 2 chars (rejects raw IPv4 addresses).
    if (dot == -1 || hostLen - dot - 1 < 2)
        return false;
    char tld0 = addr[dot + 1];
    if (!((tld0 >= 'a' && tld0 <= 'z') || (tld0 >= 'A' && tld0 <= 'Z')))
        return false;

    if (slash != -1)
    {
        int segStart = slash + 1;
        for (int i = segStart; i <= len; i++)
        {
            if (i == len || addr[i] == '/')
            {
                if (i == segStart || addr[segStart] == '.')
                    return false;
                segStart = i + 1;
            }
            else if (!IsAlnum(addr[i]) && addr[i] != '.' && addr[i] != '_' && addr[i] != '~' && addr[i] != '-')
            {
                return false;
            }
        }
    }
    return true;
}

bool BuildTag(char[] tag, int maxlen)
{
    char url[256];
    g_cvUrl.GetString(url, sizeof(url));
    TrimString(url);
    if (url[0] == '\0')
        g_cvDownloadUrl.GetString(url, sizeof(url));
    TrimString(url);

    if (url[0] == '\0')
    {
        g_sProblem = "sv_downloadurl is empty";
        return false;
    }
    if (strncmp(url, "https://", 8, false) != 0)
    {
        Format(g_sProblem, sizeof(g_sProblem), "%s doesn't start with https://", url);
        return false;
    }
    int end = strlen(url);
    while (end > 8 && url[end - 1] == '/')
        url[--end] = '\0';
    if (!ValidAddress(url[8]))
    {
        Format(g_sProblem, sizeof(g_sProblem), "%s isn't a domain address the launcher can use (no IP or port)", url);
        return false;
    }
    if (Format(tag, maxlen, "%s%s", TAG_PREFIX, url[8]) > 90)
    {
        Format(g_sProblem, sizeof(g_sProblem), "%s is too long for a server tag: use a shorter address", url);
        return false;
    }
    g_sProblem[0] = '\0';
    return true;
}

void LogProblem()
{
    static char logged[192];
    if (StrEqual(logged, g_sProblem))
        return;
    strcopy(logged, sizeof(logged), g_sProblem);
    LogError("Eternal Sync is off: %s.", g_sProblem);
}

void CopyOtherTags(char[] tags, int maxlen)
{
    char current[512], parts[64][128];
    g_cvTags.GetString(current, sizeof(current));
    int count = ExplodeString(current, ",", parts, sizeof(parts), sizeof(parts[]));
    tags[0] = '\0';
    for (int i = 0; i < count; i++)
    {
        TrimString(parts[i]);
        if (parts[i][0] == '\0' || strncmp(parts[i], TAG_PREFIX, sizeof(TAG_PREFIX) - 1, false) == 0)
            continue;
        if (tags[0] != '\0')
            StrCat(tags, maxlen, ",");
        StrCat(tags, maxlen, parts[i]);
    }
}

bool HasTag(const char[] tags, const char[] tag)
{
    char parts[64][128];
    int count = ExplodeString(tags, ",", parts, sizeof(parts), sizeof(parts[]));
    for (int i = 0; i < count; i++)
    {
        if (StrEqual(parts[i], tag, false))
            return true;
    }
    return false;
}

int CountTags(const char[] tags)
{
    char parts[64][128];
    return tags[0] == '\0' ? 0 : ExplodeString(tags, ",", parts, sizeof(parts), sizeof(parts[]));
}

// Without the notify flag the change isn't announced in everyone's chat.
void SetTags(const char[] tags)
{
    int flags = g_cvTags.Flags;
    g_cvTags.Flags = flags & ~FCVAR_NOTIFY;
    g_cvTags.SetString(tags);
    g_cvTags.Flags = flags;
}

public void OnClientPutInServer(int client)
{
    // GetClientTime counts from the connection, so a map change doesn't show the message again.
    if (g_cvAdvert.IntValue > 0 && g_sProblem[0] == '\0' && !IsFakeClient(client) && GetClientTime(client) < 60.0)
        g_hAdvert[client] = CreateTimer(g_cvAdvert.FloatValue, Timer_Advert, GetClientUserId(client));
}

public void OnClientDisconnect(int client)
{
    delete g_hAdvert[client];
}

Action Timer_Advert(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0)
        return Plugin_Stop;
    g_hAdvert[client] = null;
    if (IsClientInGame(client))
        PrintToChat(client, "\x01\x07F2913D[Eternal Sync]\x01 %T", "Advert", client);
    return Plugin_Stop;
}

Action Cmd_Sync(int client, int args)
{
    char site[192];
    g_cvSite.GetString(site, sizeof(site));
    if (client == 0)
    {
        PrintToServer("[Eternal Sync] %s", site);
        return Plugin_Handled;
    }
    PrintToChat(client, "\x01\x07F2913D[Eternal Sync]\x01 %T", "About", client);
    PrintToChat(client, "\x01\x07F2913D[Eternal Sync]\x01 %T", "Get it", client, site);
    return Plugin_Handled;
}

Action Cmd_Status(int client, int args)
{
    char tags[512], tag[128];
    g_cvTags.GetString(tags, sizeof(tags));
    if (!BuildTag(tag, sizeof(tag)))
        ReplyToCommand(client, "[Eternal Sync] Off: %s.", g_sProblem);
    else
        ReplyToCommand(client, "[Eternal Sync] On. The launcher reads https://%s/eternal-sync.json", tag[sizeof(TAG_PREFIX) - 1]);
    ReplyToCommand(client, "[Eternal Sync] sv_tags (%d/%d): %s", strlen(tags), MAX_TAGS, tags);
    return Plugin_Handled;
}

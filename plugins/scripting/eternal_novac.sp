// The server runs -insecure, but the engine still kicks accounts Steam reports as VAC banned.
// StAC and eternal_sentinel look after cheaters here, so let those accounts in.
#include <sourcemod>
#include <dhooks>

#pragma semicolon 1
#pragma newdecls required

#define AUTH_OK         0
#define AUTH_VACBANNED  3
#define RESPONSE_OFFSET 8   // ValidateAuthTicketResponse_t: CSteamID m_SteamID, then the response

public Plugin myinfo =
{
    name        = "Eternal No VAC",
    author      = "RedeEternalBR",
    description = "Lets VAC banned accounts into this insecure server",
    version     = "1.0",
    url         = "https://github.com/holid4y/EternalSBR"
};

ConVar g_cvEnabled;

public void OnPluginStart()
{
    g_cvEnabled = CreateConVar("eternal_allow_vac_banned", "1", "Let VAC banned accounts join.", _, true, 0.0, true, 1.0);

    GameData conf = new GameData("eternal_novac.games");
    if (conf == null)
    {
        SetFailState("Missing gamedata eternal_novac.games.txt");
    }
    DynamicDetour detour = DynamicDetour.FromConf(conf, "CSteam3Server::OnValidateAuthTicketResponse");
    delete conf;
    if (detour == null || !detour.Enable(Hook_Pre, Detour_AuthResponse))
    {
        SetFailState("Could not hook CSteam3Server::OnValidateAuthTicketResponse");
    }
}

public MRESReturn Detour_AuthResponse(DHookParam params)
{
    if (!g_cvEnabled.BoolValue)
    {
        return MRES_Ignored;
    }
    Address response = view_as<Address>(params.Get(1)) + view_as<Address>(RESPONSE_OFFSET);
    if (LoadFromAddress(response, NumberType_Int32) == AUTH_VACBANNED)
    {
        StoreToAddress(response, AUTH_OK, NumberType_Int32);
        LogMessage("Let a VAC banned account in (insecure server).");
    }
    return MRES_Ignored;
}

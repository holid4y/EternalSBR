#include <sourcemod>
#include <sdktools>
#include <dhooks>

public Plugin myinfo = {
	name = "Atlas Navgen",
	author = "RedeEternalBR",
	description = "Prepares a map for nav_generate on the offline navgen server: opens every door and gate and seeds the generator everywhere bots must reach",
	version = "1.0"
};

// nav_generate floods walkable space from the first spawn point only, so areas behind doors that
// are closed at load (setup gates, spawn doors, one-way doors) never get a mesh. nav_mark_walkable
// would add seeds but needs a listen-server player, so the engine function is called directly.
// A full nav_generate first clears every seed and then calls AddWalkableSeeds (first spawn only);
// our seeds are appended right after that call, inside the same generation start.
// GetNextWalkableSeedNode ends sampling for good when the next seed lies on ground already sampled
// (it returns NULL, which SampleStep takes as "done"); a pre-hook skips such seeds first.

Handle g_AddSeed;
Handle g_GetNode;
int g_OffSeeds, g_OffCount, g_OffIdx;
Address g_Mesh;
int g_Seeds;

public void OnPluginStart()
{
	GameData gd = new GameData("atlas_navgen.games");
	if (gd == null) SetFailState("gamedata atlas_navgen.games missing");
	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CNavMesh::AddWalkableSeed");
	PrepSDKCall_AddParameter(SDKType_Vector, SDKPass_ByRef);
	PrepSDKCall_AddParameter(SDKType_Vector, SDKPass_ByRef);
	g_AddSeed = EndPrepSDKCall();
	g_Mesh = gd.GetAddress("TheNavMesh");
	StartPrepSDKCall(SDKCall_Static);
	PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CNavNode::GetNode");
	PrepSDKCall_AddParameter(SDKType_Vector, SDKPass_ByRef);
	PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
	g_GetNode = EndPrepSDKCall();
	g_OffSeeds = gd.GetOffset("m_walkableSeeds.m_pElements");
	g_OffCount = gd.GetOffset("m_walkableSeeds.m_Size");
	g_OffIdx = gd.GetOffset("m_seedIdx");
	DynamicDetour next = DynamicDetour.FromConf(gd, "CNavMesh::GetNextWalkableSeedNode");
	if (g_GetNode == null || next == null || !next.Enable(Hook_Pre, Detour_NextSeed)) SetFailState("could not hook GetNextWalkableSeedNode");
	DynamicDetour dt = DynamicDetour.FromConf(gd, "CNavMesh::AddWalkableSeeds");
	delete gd;
	if (dt == null || !dt.Enable(Hook_Post, Detour_AddWalkableSeeds)) SetFailState("could not detour CNavMesh::AddWalkableSeeds");
	if (g_AddSeed == null || g_Mesh == Address_Null) SetFailState("could not resolve CNavMesh::AddWalkableSeed / TheNavMesh");
	RegServerCmd("navgen_prepare", Cmd_Prepare, "open doors and gates, seed every objective, spawn and pickup");
	RegServerCmd("navgen_reseed", Cmd_Reseed, "seed again; run right after nav_generate, which clears seeds and keeps only the first spawn");
	RegServerCmd("navgen_seed", Cmd_Seed, "navgen_seed <x> <y> <z>: add one walkable seed (dropped to the floor)");
}

public MRESReturn Detour_AddWalkableSeeds(Address mesh)
{
	g_Mesh = mesh;
	SeedAll();
	PrintToServer("navgen: generation seeded from %d points", g_Seeds);
	return MRES_Ignored;
}

public MRESReturn Detour_NextSeed(Address mesh, DHookReturn ret)
{
	int idx = LoadFromAddress(mesh + view_as<Address>(g_OffIdx), NumberType_Int32);
	int count = LoadFromAddress(mesh + view_as<Address>(g_OffCount), NumberType_Int32);
	Address seeds = view_as<Address>(LoadFromAddress(mesh + view_as<Address>(g_OffSeeds), NumberType_Int32));
	float pos[3];
	int skipped = 0;
	while (idx < count)
	{
		Address spot = seeds + view_as<Address>(idx * 24);
		for (int i = 0; i < 3; i++) pos[i] = view_as<float>(LoadFromAddress(spot + view_as<Address>(i * 4), NumberType_Int32));
		if (SDKCall(g_GetNode, pos) == 0) break;
		idx++;
		skipped++;
	}
	if (skipped) StoreToAddress(mesh + view_as<Address>(g_OffIdx), idx, NumberType_Int32);
	return MRES_Ignored;
}

public bool HitWorld(int entity, int mask) { return entity == 0; }

// drop a point to the floor below it and seed there
bool Seed(const float at[3])
{
	float from[3], to[3], hit[3], normal[3];
	from = at;
	from[0] = RoundToNearest(at[0] / 25.0) * 25.0;   // GenerationStepSize grid, as nav_mark_walkable does
	from[1] = RoundToNearest(at[1] / 25.0) * 25.0;
	from[2] += 32.0;
	to = from; to[2] -= 432.0;
	TR_TraceRayFilter(from, to, MASK_PLAYERSOLID_BRUSHONLY, RayType_EndPoint, HitWorld);
	if (!TR_DidHit()) return false;
	TR_GetEndPosition(hit);
	TR_GetPlaneNormal(null, normal);
	if (normal[2] < 0.7) return false;   // not a floor a player can stand on
	SDKCall(g_AddSeed, g_Mesh, hit, normal);
	g_Seeds++;
	return true;
}

void SeedClass(const char[] cls, bool centerOfBounds = false)
{
	int e = -1;
	float p[3], mins[3], maxs[3];
	while ((e = FindEntityByClassname(e, cls)) != -1)
	{
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", p);
		if (centerOfBounds && HasEntProp(e, Prop_Send, "m_vecMins"))
		{
			GetEntPropVector(e, Prop_Send, "m_vecMins", mins);
			GetEntPropVector(e, Prop_Send, "m_vecMaxs", maxs);
			for (int i = 0; i < 3; i++) p[i] += (mins[i] + maxs[i]) * 0.5;
			p[2] = p[2] + (mins[2] - maxs[2]) * 0.5 + 16.0;   // near the bottom of the volume
		}
		Seed(p);
	}
}

void Fire(const char[] cls, const char[] input)
{
	int e = -1;
	while ((e = FindEntityByClassname(e, cls)) != -1)
		AcceptEntityInput(e, input);
}

Action Cmd_Prepare(int args)
{
	char mode[16];
	GetCmdArg(1, mode, sizeof(mode));
	if (StrEqual(mode, "noopen"))
	{
		// safe mode for maps whose moving doors crash generation traces: seeds only
		SeedAll();
		PrintToServer("navgen_prepare: %d seeds (doors untouched)", g_Seeds);
		return Plugin_Handled;
	}
	// everything a team can walk through at some point of the round must be open while generating
	Fire("func_door", "Open");
	Fire("func_door_rotating", "Open");
	Fire("prop_door_rotating", "Open");
	Fire("func_movelinear", "Open");
	Fire("func_respawnroomvisualizer", "Disable");
	Fire("func_forcefield", "Disable");
	// gates built from func_brush: only the ones named like a gate or door, other brushes are real walls
	int e = -1;
	char name[64];
	while ((e = FindEntityByClassname(e, "func_brush")) != -1)
	{
		GetEntPropString(e, Prop_Data, "m_iName", name, sizeof(name));
		if (StrContains(name, "gate", false) != -1 || StrContains(name, "door", false) != -1 || StrContains(name, "block", false) != -1)
			AcceptEntityInput(e, "Disable");
	}
	SeedAll();
	PrintToServer("navgen_prepare: %d seeds", g_Seeds);
	return Plugin_Handled;
}

Action Cmd_Reseed(int args)
{
	SeedAll();
	PrintToServer("navgen_reseed: %d seeds", g_Seeds);
	return Plugin_Handled;
}

void SeedAll()
{
	g_Seeds = 0;
	SeedClass("info_player_teamspawn");
	SeedClass("team_control_point");
	SeedClass("trigger_capture_area", true);
	SeedClass("item_teamflag");
	SeedClass("func_capturezone", true);
	SeedClass("path_track");
	SeedClass("item_healthkit_small");
	SeedClass("item_healthkit_medium");
	SeedClass("item_healthkit_full");
	SeedClass("item_ammopack_small");
	SeedClass("item_ammopack_medium");
	SeedClass("item_ammopack_full");
	SeedClass("func_regenerate", true);
}

Action Cmd_Seed(int args)
{
	if (args < 3) { PrintToServer("usage: navgen_seed <x> <y> <z>"); return Plugin_Handled; }
	float p[3];
	char a[16];
	for (int i = 0; i < 3; i++) { GetCmdArg(i + 1, a, sizeof(a)); p[i] = StringToFloat(a); }
	PrintToServer("navgen_seed: %s", Seed(p) ? "added" : "no floor below");
	return Plugin_Handled;
}

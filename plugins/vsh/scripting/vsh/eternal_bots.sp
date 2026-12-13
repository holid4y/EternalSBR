// RedeEternalBR: bots only fill the server. A bot boss uses its jump and dash on its own, and
// one that can't get out of its spawn (or anywhere else) is moved to where a RED player stood
// a few seconds ago, so it works on any map without per-map spots.

#define BOTS_TRAIL 4	// one sample per second

static float g_flBotNextCheck[MAXPLAYERS + 1];
static float g_flBotHoldUntil[MAXPLAYERS + 1];
static int g_iBotHold[MAXPLAYERS + 1];
static int g_iBotTarget[MAXPLAYERS + 1];
static float g_flBotStillSince[MAXPLAYERS + 1];
static float g_vecBotLastPos[MAXPLAYERS + 1][3];
static int g_iBotJumps[MAXPLAYERS + 1];

static float g_vecTrail[MAXPLAYERS + 1][BOTS_TRAIL][3];
static int g_iTrailCount[MAXPLAYERS + 1];
static float g_flTrailNext;

// eternal_sentinel's frogs and frozen cheaters (optional, the plugin may not be loaded)
native bool Eternal_IsPunished(int client);

bool Eternal_Punished(int iClient)
{
	return GetFeatureStatus(FeatureType_Native, "Eternal_IsPunished") == FeatureStatus_Available && Eternal_IsPunished(iClient);
}

void EternalBots_Reset(int iClient)
{
	g_flBotNextCheck[iClient] = 0.0;
	g_iBotHold[iClient] = 0;
	g_iBotJumps[iClient] = 0;
	g_flBotStillSince[iClient] = GetGameTime();
	g_iTrailCount[iClient] = 0;
	g_flTrailNext = 0.0;	// game time starts over on every map
}

int EternalBots_CountAliveAttackBots()
{
	int iCount = 0;
	for (int iClient = 1; iClient <= MaxClients; iClient++)
		if (SaxtonHale_IsValidAttack(iClient) && IsPlayerAlive(iClient) && IsFakeClient(iClient))
			iCount++;
	return iCount;
}

// Runs from everyone's OnPlayerRunCmd, throttled to once a second.
static void EternalBots_RecordTrail()
{
	float flNow = GetGameTime();
	if (flNow < g_flTrailNext)
		return;
	g_flTrailNext = flNow + 1.0;

	for (int iClient = 1; iClient <= MaxClients; iClient++)
	{
		if (!SaxtonHale_IsValidAttack(iClient) || !IsPlayerAlive(iClient) || !(GetEntityFlags(iClient) & FL_ONGROUND))
			continue;
		for (int i = BOTS_TRAIL - 1; i > 0; i--)
			g_vecTrail[iClient][i] = g_vecTrail[iClient][i - 1];
		GetClientAbsOrigin(iClient, g_vecTrail[iClient][0]);
		if (g_iTrailCount[iClient] < BOTS_TRAIL)
			g_iTrailCount[iClient]++;
	}
}

static int EternalBots_NearestEnemy(float vecPos[3], float &flDist)
{
	int iBest = 0;
	flDist = 0.0;
	float vecOther[3];
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!SaxtonHale_IsValidAttack(i) || !IsPlayerAlive(i) || (GetEntityFlags(i) & FL_NOTARGET))
			continue;
		GetClientAbsOrigin(i, vecOther);
		float d = GetVectorDistance(vecPos, vecOther);
		if (iBest == 0 || d < flDist)
		{
			iBest = i;
			flDist = d;
		}
	}
	return iBest;
}

// Moves the boss to the oldest spot a RED player stood on, so it lands behind them, not on them.
static bool EternalBots_Unstick(int iClient, int iTarget)
{
	int iFrom = iTarget;
	if (iFrom == 0 || g_iTrailCount[iFrom] < 2)
	{
		iFrom = 0;
		for (int i = 1; i <= MaxClients; i++)
			if (SaxtonHale_IsValidAttack(i) && IsPlayerAlive(i) && g_iTrailCount[i] >= 2)
				iFrom = i;
	}
	if (iFrom == 0)
		return false;

	float vecPos[3];
	vecPos = g_vecTrail[iFrom][g_iTrailCount[iFrom] - 1];
	vecPos[2] += 8.0;
	float vecZero[3];
	TeleportEntity(iClient, vecPos, NULL_VECTOR, vecZero);
	return true;
}

static void EternalBots_AimUpAt(int iClient, int iTarget, float angles[3])
{
	float vecPos[3], vecOther[3], vecDir[3], vecAng[3];
	GetClientAbsOrigin(iClient, vecPos);
	if (iTarget > 0 && IsClientInGame(iTarget))
	{
		GetClientAbsOrigin(iTarget, vecOther);
		SubtractVectors(vecOther, vecPos, vecDir);
		GetVectorAngles(vecDir, vecAng);
	}
	else
	{
		GetClientEyeAngles(iClient, vecAng);
	}
	// The jump scales the current horizontal speed: a boss standing still would only go straight
	// up, so it gets a push toward the target first.
	float vecFwd[3], vecVel[3];
	vecAng[0] = 0.0;
	vecAng[2] = 0.0;
	GetAngleVectors(vecAng, vecFwd, NULL_VECTOR, NULL_VECTOR);
	GetEntPropVector(iClient, Prop_Data, "m_vecVelocity", vecVel);
	vecVel[0] = vecFwd[0] * 350.0;
	vecVel[1] = vecFwd[1] * 350.0;
	vecAng[0] = -60.0;
	angles = vecAng;
	TeleportEntity(iClient, NULL_VECTOR, vecAng, vecVel);
}

// Returns true when buttons or angles were changed.
bool EternalBots_OnPlayerRunCmd(int iClient, int &buttons, float angles[3])
{
	EternalBots_RecordTrail();

	if (!IsFakeClient(iClient) || !IsPlayerAlive(iClient) || !g_bRoundStarted)
		return false;
	SaxtonHaleBase boss = SaxtonHaleBase(iClient);
	if (!boss.bValid || boss.bMinion)
		return false;

	float flNow = GetGameTime();
	if (g_iBotHold[iClient] != 0)
	{
		if (flNow < g_flBotHoldUntil[iClient])
		{
			buttons |= g_iBotHold[iClient];
			return true;
		}
		// letting go fires the ability: jumps and swaps want the boss looking up
		if (g_iBotHold[iClient] == IN_ATTACK2)
			EternalBots_AimUpAt(iClient, g_iBotTarget[iClient], angles);
		buttons &= ~g_iBotHold[iClient];
		g_iBotHold[iClient] = 0;
		return true;
	}

	if (flNow < g_flBotNextCheck[iClient])
		return false;
	g_flBotNextCheck[iClient] = flNow + 0.5;

	float vecPos[3];
	GetClientAbsOrigin(iClient, vecPos);
	if (GetVectorDistance(vecPos, g_vecBotLastPos[iClient]) > 80.0)
	{
		g_flBotStillSince[iClient] = flNow;
		g_iBotJumps[iClient] = 0;
	}
	g_vecBotLastPos[iClient] = vecPos;

	float flDist;
	int iTarget = EternalBots_NearestEnemy(vecPos, flDist);
	if (iTarget == 0)
		return false;
	g_iBotTarget[iClient] = iTarget;

	float vecOther[3];
	GetClientAbsOrigin(iTarget, vecOther);
	float flHeight = vecOther[2] - vecPos[2];
	float flStill = flNow - g_flBotStillSince[iClient];

	bool bJump = boss.HasClass("BraveJump");
	bool bSwap = boss.HasClass("TeleportSwap");

	// still stuck after a few jumps, or never had one: last resort
	if ((flStill > 4.0 && g_iBotJumps[iClient] >= 3) || (flStill > 8.0 && !bJump && !bSwap))
	{
		if (EternalBots_Unstick(iClient, iTarget))
		{
			g_flBotStillSince[iClient] = flNow;
			g_iBotJumps[iClient] = 0;
			g_flBotNextCheck[iClient] = flNow + 2.0;
		}
		return false;
	}

	if (!(GetEntityFlags(iClient) & FL_ONGROUND))
		return false;

	if ((bJump || bSwap) && (flStill > 2.0 || flHeight > 180.0 || flDist > 1500.0))
	{
		g_iBotHold[iClient] = IN_ATTACK2;
		g_flBotHoldUntil[iClient] = flNow + 1.6;
		g_flBotNextCheck[iClient] = flNow + 4.0;
		g_iBotJumps[iClient]++;
		buttons |= IN_ATTACK2;
		return true;
	}

	if ((boss.HasClass("DashJump") || boss.HasClass("Lunge")) && 200.0 < flDist < 750.0 && FloatAbs(flHeight) < 150.0)
	{
		g_iBotHold[iClient] = IN_RELOAD;
		g_flBotHoldUntil[iClient] = flNow + 0.1;
		g_flBotNextCheck[iClient] = flNow + 2.0;
		buttons |= IN_RELOAD;
		return true;
	}
	return false;
}

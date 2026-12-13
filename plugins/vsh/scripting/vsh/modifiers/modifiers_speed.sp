public void ModifiersSpeed_Create(SaxtonHaleBase boss)
{
	boss.flSpeed *= 1.08;
	boss.flSpeedMult *= 3.0;
	boss.iMaxRageDamage = RoundToNearest(float(boss.iMaxRageDamage) * 1.2);
}

public void ModifiersSpeed_GetModifiersName(SaxtonHaleBase boss, char[] sName, int length)
{
	strcopy(sName, length, "Veloz");
}

public void ModifiersSpeed_GetModifiersInfo(SaxtonHaleBase boss, char[] sInfo, int length)
{
	StrCat(sInfo, length, "\nCor: verde");
	StrCat(sInfo, length, "\n ");
	StrCat(sInfo, length, "\n- Anda mais rápido");
	StrCat(sInfo, length, "\n- 20%% menos ganho de fúria");
}

public void ModifiersSpeed_GetRenderColor(SaxtonHaleBase boss, int iColor[4])
{
	iColor[0] = 176;
	iColor[1] = 255;
	iColor[2] = 144;
	iColor[3] = 255;
}

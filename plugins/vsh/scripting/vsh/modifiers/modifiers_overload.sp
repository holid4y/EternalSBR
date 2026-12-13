public void ModifiersOverload_Create(SaxtonHaleBase boss)
{
	//Basically 165% required for super rage
	boss.iMaxRageDamage = RoundToNearest(float(boss.iMaxRageDamage) * 1.65);
	boss.flMaxRagePercentage = 1.0;	//Hard set 100% cap
}

public void ModifiersOverload_GetModifiersName(SaxtonHaleBase boss, char[] sName, int length)
{
	strcopy(sName, length, "Sobrecarga");
}

public void ModifiersOverload_GetModifiersInfo(SaxtonHaleBase boss, char[] sInfo, int length)
{
	StrCat(sInfo, length, "\nCor: laranja");
	StrCat(sInfo, length, "\n ");
	StrCat(sInfo, length, "\n- A fúria normal vira superfúria");
	StrCat(sInfo, length, "\n- 65%% menos ganho de fúria");
	StrCat(sInfo, length, "\n- A fúria não passa de 100%%");
}

public void ModifiersOverload_GetRenderColor(SaxtonHaleBase boss, int iColor[4])
{
	iColor[0] = 255;
	iColor[1] = 144;
	iColor[2] = 0;
	iColor[3] = 255;
}

#define SEE_BOSSES_INTRO_SND				"vsh_rewrite/seeman/intro.mp3"
#define SEEMAN_SEELDIER_THEME				"vsh_rewrite/seeman/theme.mp3"
#define SEEMAN_SEELDIER_THEME_TIME			178.0

public void SeeManSeeldier_Create(SaxtonHaleBase boss)
{
}

public void SeeManSeeldier_GetBossMultiList(SaxtonHaleBase boss, ArrayList aList)
{
	aList.PushString("SeeMan");
	aList.PushString("Seeldier");
}

public void SeeManSeeldier_GetBossMultiName(SaxtonHaleBase boss, char[] sName, int length)
{
	strcopy(sName, length, "Seeman e Seeldier");
}

public void SeeManSeeldier_GetBossMultiInfo(SaxtonHaleBase boss, char[] sInfo, int length)
{
	StrCat(sInfo, length, "\nCorpo a corpo causa 124 de dano");
	StrCat(sInfo, length, "\nVida: baixa");
	StrCat(sInfo, length, "\n ");
	StrCat(sInfo, length, "\nHabilidades");
	StrCat(sInfo, length, "\n- Super pulo");
	StrCat(sInfo, length, "\n ");
	StrCat(sInfo, length, "\nFúria");
	StrCat(sInfo, length, "\n- Seeman fica congelado com Übercarga por 3 segundos, com explosões pequenas em volta");
	StrCat(sInfo, length, "\n- Fúria 200%%: Seeman solta uma bomba que mata na hora no fim da fúria");
	StrCat(sInfo, length, "\n- Seeldier invoca 3 mini-Seeldiers");
	StrCat(sInfo, length, "\n- Fúria 200%%: Seeldier invoca 6 mini-Seeldiers");
}

public void SeeManSeeldier_GetSound(SaxtonHaleBase boss, char[] sSound, int length, SaxtonHaleSound iSoundType)
{
	if (iSoundType == VSHSound_RoundStart)
		strcopy(sSound, length, SEE_BOSSES_INTRO_SND);
}

public void SeeManSeeldier_GetMusicInfo(SaxtonHaleBase boss, char[] sSound, int length, float &time)
{
	if (StrEmpty(SEEMAN_SEELDIER_THEME))
		return;

	strcopy(sSound, length, SEEMAN_SEELDIER_THEME);
	time = SEEMAN_SEELDIER_THEME_TIME;
}

public void SeeManSeeldier_Precache(SaxtonHaleBase boss)
{
	PrepareSound(SEE_BOSSES_INTRO_SND);

	if (!StrEmpty(SEEMAN_SEELDIER_THEME))
		PrepareMusic(SEEMAN_SEELDIER_THEME);
}


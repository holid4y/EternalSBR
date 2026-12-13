#pragma semicolon 1
#pragma newdecls required

void MenuBlacklist_DisplayMain(int iClient)
{
	int iMax = g_ConfigConvar.LookupInt("vsh_blacklist_amount");
	if (iMax <= 0)
	{
		PrintToChat(iClient, "%s%s O bloqueio de chefes está desligado no momento.", TEXT_TAG, TEXT_COLOR);
		return;
	}
	
	Menu hMenu = new Menu(MenuBlacklist_SelectMain);
	ArrayList aBlacklist = Blacklist_Get(iClient);
	
	char sTitle[512];
	
	if (iMax == 1)
		FormatEx(sTitle, sizeof(sTitle), "Chefes bloqueados\n \nBloqueie um chefe para não ser escolhido como ele.\n ");
	else
		FormatEx(sTitle, sizeof(sTitle), "Chefes bloqueados\n \nVocê pode bloquear até %d chefes para não ser escolhido como eles.\n ", iMax);
	
	int iLength = aBlacklist.Length;
	if (iLength)
	{
		StrCat(sTitle, sizeof(sTitle), "\nBloqueados agora:");
		for (int i = 0; i < iLength; i++)
		{
			char sType[64], sName[64];
			aBlacklist.GetString(i, sType, sizeof(sType));
			SaxtonHale_CallFunction(sType, "GetBossName", sName, sizeof(sName));
			
			Format(sTitle, sizeof(sTitle), "%s\n- %s", sTitle, sName);
		}
		
		StrCat(sTitle, sizeof(sTitle), "\n ");
	}
	
	hMenu.SetTitle(sTitle);
	hMenu.AddItem("back", "<- Voltar");
	hMenu.AddItem("list", "Escolha quais chefes bloquear");
	hMenu.AddItem("clear", "Limpar bloqueios");
	hMenu.Display(iClient, MENU_TIME_FOREVER);
}

public int MenuBlacklist_SelectMain(Menu hMenu, MenuAction action, int iClient, int iSelect)
{
	if (action != MenuAction_Select) return 0;
	
	char sSelect[32];
	hMenu.GetItem(iSelect, sSelect, sizeof(sSelect));
	
	if (StrEqual(sSelect, "back"))
	{
		Menu_DisplayMain(iClient);
	}
	else if (StrEqual(sSelect, "list"))
	{
		// Just offload this shit to the vshboss menu man
		PrintToChat(iClient, "%s%s Você pode bloquear chefes na página de cada um.", TEXT_TAG, TEXT_COLOR);
		MenuBoss_DisplayList(iClient, VSHClassType_Boss, MenuBoss_CallbackInfo);
	}
	else if (StrEqual(sSelect, "clear"))
	{
		MenuBlacklist_DisplayClear(iClient);
	}
	
	return 0;
}

void MenuBlacklist_DisplayClear(int iClient)
{
	Menu hMenu = new Menu(MenuBlacklist_SelectClear);
	
	hMenu.SetTitle("Chefes bloqueados\n \nTem certeza que quer limpar a lista?\n ");
	hMenu.AddItem("yes", "Sim");
	hMenu.AddItem("no", "Não");
	
	hMenu.Display(iClient, MENU_TIME_FOREVER);
}

public int MenuBlacklist_SelectClear(Menu hMenu, MenuAction action, int iClient, int iSelect)
{
	if (action != MenuAction_Select) return 0;
	
	char sSelect[32];
	hMenu.GetItem(iSelect, sSelect, sizeof(sSelect));
	
	if (StrEqual(sSelect, "yes"))
	{
		Blacklist_Clear(iClient);
		PrintToChat(iClient, "%s%s Sua lista de bloqueio foi limpa.", TEXT_TAG, TEXT_COLOR);
	}
	
	MenuBlacklist_DisplayMain(iClient);
	return 0;
}
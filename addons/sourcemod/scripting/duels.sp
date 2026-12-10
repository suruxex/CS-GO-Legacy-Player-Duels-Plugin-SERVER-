#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <cstrike>
#include <csgo_colors>

#define PLUGIN_VERSION "1.0.2"

#define SOUND_CHALLENGE "duel_hl1/blip1.mp3"
#define SOUND_START     "duel_hl1/gman_choose1.mp3"
#define SOUND_POINT     "duel_hl1/fvox_bell.mp3"
#define SOUND_END       "duel_hl1/fvox_bell.mp3"

enum DuelWeaponMode
{
	DuelWeapon_All = 0,
	DuelWeapon_Pistol,
	DuelWeapon_Knife
};

public Plugin myinfo =
{
	name = "Player Duels (!duel)",
	author = "PODVAL 2.0",
	description = "1v1 duel challenge system with weapon choice, server-wide menu/chat scoreboard, and HL1 sounds",
	version = PLUGIN_VERSION
};

ConVar g_cvDuelWins;
ConVar g_cvDuelCooldown;
ConVar g_cvPanelTime;

int g_iDuelOpponent[MAXPLAYERS + 1];
int g_iDuelScore[MAXPLAYERS + 1];
DuelWeaponMode g_eDuelWeapon[MAXPLAYERS + 1];

// Pending challenge: client (target) invited by g_iPendingFrom[client]
int g_iPendingFrom[MAXPLAYERS + 1];
int g_iPendingTarget[MAXPLAYERS + 1];
DuelWeaponMode g_ePendingWeapon[MAXPLAYERS + 1];
Handle g_hPendingTimer[MAXPLAYERS + 1];

// UI flow: who challenger picked in opponent menu
int g_iMenuSelectedTarget[MAXPLAYERS + 1];
int g_iLastChallengeTime[MAXPLAYERS + 1];
int g_iLastWarnTime[MAXPLAYERS + 1];

public void OnPluginStart()
{
	g_cvDuelWins = CreateConVar("sm_duel_wins", "5", "Количество убийств для победы в дуэли", FCVAR_NOTIFY, true, 1.0, true, 30.0);
	g_cvDuelCooldown = CreateConVar("sm_duel_cooldown", "10", "Пауза в секундах между вызовами на дуэль", FCVAR_NONE, true, 0.0, true, 120.0);
	g_cvPanelTime = CreateConVar("sm_duel_panel_time", "5", "Время показа меню со счётом дуэли всему серверу (сек, 0 = выкл)", FCVAR_NONE, true, 0.0, true, 20.0);

	AutoExecConfig(true, "duels");

	RegConsoleCmd("sm_duel", Cmd_Duel, "Открыть меню дуэлей");

	HookEvent("player_death", Event_PlayerDeath, EventHookMode_Post);
	HookEvent("player_team", Event_PlayerTeam, EventHookMode_Post);
	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);

	for (int i = 1; i <= MaxClients; i++)
	{
		ResetClientState(i);
		if (IsClientInGame(i))
		{
			SDKHook(i, SDKHook_OnTakeDamage, OnTakeDamage);
		}
	}
}

public void OnMapStart()
{
	PrecacheCSGOSound(SOUND_CHALLENGE);
	PrecacheCSGOSound(SOUND_START);
	PrecacheCSGOSound(SOUND_END);
}

public void OnClientPutInServer(int client)
{
	ResetClientState(client);
	SDKHook(client, SDKHook_OnTakeDamage, OnTakeDamage);
}

public void OnClientDisconnect(int client)
{
	SDKUnhook(client, SDKHook_OnTakeDamage, OnTakeDamage);

	// Cancel pending invite sent to or from this client
	CancelPendingFor(client, true);

	// Finish active duel if player disconnects
	int opp = g_iDuelOpponent[client];
	if (IsValidHuman(opp) && g_iDuelOpponent[opp] == client)
	{
		int scoreWin = g_iDuelScore[opp];
		int scoreLose = g_iDuelScore[client];
		DuelWeaponMode mode = g_eDuelWeapon[opp];

		CGOPrintToChatAll("{GREEN}[DUEL] {LIGHTBLUE}%N {DEFAULT}вышел с сервера! Техническая победа {GREEN}%N {DEFAULT}({GREEN}%d{DEFAULT}:{RED}%d{DEFAULT}).", client, opp, scoreWin, scoreLose);
		ShowScorePanelAll(opp, client, scoreWin, scoreLose, mode, true, false);
		PlayCSGOSoundAll(SOUND_END);

		ClearDuelPair(client, opp);
	}

	ResetClientState(client);
}

void ResetClientState(int client)
{
	g_iDuelOpponent[client] = 0;
	g_iDuelScore[client] = 0;
	g_eDuelWeapon[client] = DuelWeapon_All;

	g_iPendingFrom[client] = 0;
	g_iPendingTarget[client] = 0;
	g_ePendingWeapon[client] = DuelWeapon_All;
	if (g_hPendingTimer[client] != null)
	{
		delete g_hPendingTimer[client];
		g_hPendingTimer[client] = null;
	}

	g_iMenuSelectedTarget[client] = 0;
	g_iLastChallengeTime[client] = 0;
	g_iLastWarnTime[client] = 0;
}

void ClearDuelPair(int a, int b)
{
	if (1 <= a <= MaxClients)
	{
		g_iDuelOpponent[a] = 0;
		g_iDuelScore[a] = 0;
		g_eDuelWeapon[a] = DuelWeapon_All;
	}
	if (1 <= b <= MaxClients)
	{
		g_iDuelOpponent[b] = 0;
		g_iDuelScore[b] = 0;
		g_eDuelWeapon[b] = DuelWeapon_All;
	}
}

void CancelPendingFor(int client, bool silent)
{
	// Outgoing challenge from client
	int target = g_iPendingTarget[client];
	if (1 <= target <= MaxClients && g_iPendingFrom[target] == client)
	{
		if (g_hPendingTimer[target] != null)
		{
			delete g_hPendingTimer[target];
			g_hPendingTimer[target] = null;
		}
		g_iPendingFrom[target] = 0;
		g_iPendingTarget[client] = 0;
		if (!silent && IsClientInGame(target))
		{
			CGOPrintToChat(target, "{GREEN}[DUEL] {DEFAULT}Вызов на дуэль отменён.");
		}
	}

	// Incoming challenge to client
	int sender = g_iPendingFrom[client];
	if (1 <= sender <= MaxClients && g_iPendingTarget[sender] == client)
	{
		if (g_hPendingTimer[client] != null)
		{
			delete g_hPendingTimer[client];
			g_hPendingTimer[client] = null;
		}
		g_iPendingFrom[client] = 0;
		g_iPendingTarget[sender] = 0;
		if (!silent && IsClientInGame(sender))
		{
			CGOPrintToChat(sender, "{GREEN}[DUEL] {DEFAULT}Вызов на дуэль для {LIGHTBLUE}%N {DEFAULT}отменён.", client);
		}
	}
}

public Action Cmd_Duel(int client, int args)
{
	if (!IsValidHuman(client))
	{
		return Plugin_Handled;
	}

	if (g_iDuelOpponent[client] != 0)
	{
		OpenActiveDuelMenu(client);
		return Plugin_Handled;
	}

	OpenOpponentSelectMenu(client);
	return Plugin_Handled;
}

void OpenActiveDuelMenu(int client)
{
	int opp = g_iDuelOpponent[client];
	if (!IsValidHuman(opp))
	{
		ClearDuelPair(client, opp);
		OpenOpponentSelectMenu(client);
		return;
	}

	char modeName[32];
	GetWeaponModeName(g_eDuelWeapon[client], modeName, sizeof(modeName));

	Menu menu = new Menu(Handler_ActiveDuelMenu);
	menu.SetTitle("═══ ВАША ДУЭЛЬ ═══\nОппонент: %N\nОружие: %s\nСчёт: %d : %d (до %d побед)",
		opp, modeName, g_iDuelScore[client], g_iDuelScore[opp], g_cvDuelWins.IntValue);

	menu.AddItem("show", "Показать счёт всему серверу");
	menu.AddItem("surrender", "Сдаться (завершить дуэль)");
	menu.ExitButton = true;
	menu.Display(client, MENU_TIME_FOREVER);
}

public int Handler_ActiveDuelMenu(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsValidHuman(param1) || g_iDuelOpponent[param1] == 0)
		{
			return 0;
		}

		char info[32];
		menu.GetItem(param2, info, sizeof(info));
		int opp = g_iDuelOpponent[param1];

		if (StrEqual(info, "show"))
		{
			ShowScorePanelAll(param1, opp, g_iDuelScore[param1], g_iDuelScore[opp], g_eDuelWeapon[param1], false, true);
			CGOPrintToChatAll("{GREEN}[DUEL] {DEFAULT}Текущий счёт: {LIGHTBLUE}%N {GREEN}%d {DEFAULT}: {RED}%d {LIGHTBLUE}%N",
				param1, g_iDuelScore[param1], g_iDuelScore[opp], opp);
		}
		else if (StrEqual(info, "surrender"))
		{
			int scoreWin = g_iDuelScore[opp];
			int scoreLose = g_iDuelScore[param1];
			DuelWeaponMode mode = g_eDuelWeapon[param1];

			CGOPrintToChatAll("{GREEN}[DUEL] {RED}%N {DEFAULT}сдался! Победитель дуэли: {LIGHTBLUE}%N {DEFAULT}({GREEN}%d{DEFAULT}:{RED}%d{DEFAULT})!",
				param1, opp, scoreWin, scoreLose);
			ShowScorePanelAll(opp, param1, scoreWin, scoreLose, mode, true, true);
			PlayCSGOSoundAll(SOUND_END);
			ClearDuelPair(param1, opp);
		}
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

void OpenOpponentSelectMenu(int client)
{
	int myTeam = GetClientTeam(client);
	if (myTeam < CS_TEAM_T)
	{
		CGOPrintToChat(client, "{GREEN}[DUEL] {DEFAULT}Зайдите за команду {LIGHTBLUE}CT {DEFAULT}или {RED}T{DEFAULT}, чтобы вызвать игрока на дуэль.");
		return;
	}

	if (g_iPendingTarget[client] != 0)
	{
		CGOPrintToChat(client, "{GREEN}[DUEL] {DEFAULT}Дождитесь ответа на предыдущий вызов.");
		return;
	}

	Menu menu = new Menu(Handler_OpponentSelect);
	menu.SetTitle("═══ ВЫБОР ОППОНЕНТА ═══\nДо %d побед | Выберите игрока:", g_cvDuelWins.IntValue);

	if (HasAnyActiveDuel())
	{
		menu.AddItem("active_scores", "📊 Текущие дуэли на сервере");
	}

	int eligibleCount = 0;
	char uidStr[16], label[96], teamTag[16];

	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == client || !IsValidHuman(i))
		{
			continue;
		}

		int t = GetClientTeam(i);
		if (t < CS_TEAM_T)
		{
			continue;
		}

		GetTeamTag(t, teamTag, sizeof(teamTag));
		IntToString(GetClientUserId(i), uidStr, sizeof(uidStr));

		if (t == myTeam)
		{
			Format(label, sizeof(label), "%s %N [Ваша команда]", teamTag, i);
			menu.AddItem(uidStr, label, ITEMDRAW_DISABLED);
		}
		else if (g_iDuelOpponent[i] != 0)
		{
			Format(label, sizeof(label), "%s %N [Уже в дуэли]", teamTag, i);
			menu.AddItem(uidStr, label, ITEMDRAW_DISABLED);
		}
		else if (g_iPendingFrom[i] != 0 || g_iPendingTarget[i] != 0)
		{
			Format(label, sizeof(label), "%s %N [Ожидает ответа]", teamTag, i);
			menu.AddItem(uidStr, label, ITEMDRAW_DISABLED);
		}
		else
		{
			Format(label, sizeof(label), "%s %N", teamTag, i);
			menu.AddItem(uidStr, label);
			eligibleCount++;
		}
	}

	if (eligibleCount == 0 && !HasAnyActiveDuel())
	{
		delete menu;
		CGOPrintToChat(client, "{GREEN}[DUEL] {DEFAULT}Нет доступных противников (игроки должны быть в противоположной команде).");
		return;
	}

	menu.ExitButton = true;
	menu.Display(client, MENU_TIME_FOREVER);
}

public int Handler_OpponentSelect(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsValidHuman(param1))
		{
			return 0;
		}

		char info[32];
		menu.GetItem(param2, info, sizeof(info));

		if (StrEqual(info, "active_scores"))
		{
			ShowAllActiveDuelsToClient(param1);
			return 0;
		}

		int target = GetClientOfUserId(StringToInt(info));
		if (!IsValidHuman(target) || GetClientTeam(target) == GetClientTeam(param1) || GetClientTeam(target) < CS_TEAM_T)
		{
			CGOPrintToChat(param1, "{GREEN}[DUEL] {DEFAULT}Выбранный игрок больше недоступен для дуэли.");
			OpenOpponentSelectMenu(param1);
			return 0;
		}

		if (g_iDuelOpponent[target] != 0 || g_iPendingFrom[target] != 0)
		{
			CGOPrintToChat(param1, "{GREEN}[DUEL] {DEFAULT}Игрок {LIGHTBLUE}%N {DEFAULT}сейчас занят другой дуэлью.", target);
			OpenOpponentSelectMenu(param1);
			return 0;
		}

		g_iMenuSelectedTarget[param1] = GetClientUserId(target);
		OpenWeaponSelectMenu(param1, target);
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

void OpenWeaponSelectMenu(int client, int target)
{
	Menu menu = new Menu(Handler_WeaponSelect);
	menu.SetTitle("Дуэль против %N\nВыберите тип оружия:", target);
	menu.AddItem("0", "Все (любое оружие)");
	menu.AddItem("1", "Только пистолеты");
	menu.AddItem("2", "Только ножи");
	menu.ExitBackButton = true;
	menu.ExitButton = true;
	menu.Display(client, MENU_TIME_FOREVER);
}

public int Handler_WeaponSelect(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsValidHuman(param1))
		{
			return 0;
		}

		int target = GetClientOfUserId(g_iMenuSelectedTarget[param1]);
		if (!IsValidHuman(target) || GetClientTeam(target) == GetClientTeam(param1) || GetClientTeam(target) < CS_TEAM_T)
		{
			CGOPrintToChat(param1, "{GREEN}[DUEL] {DEFAULT}Игрок больше недоступен.");
			return 0;
		}

		if (g_iDuelOpponent[param1] != 0 || g_iDuelOpponent[target] != 0 || g_iPendingFrom[target] != 0 || g_iPendingTarget[param1] != 0)
		{
			CGOPrintToChat(param1, "{GREEN}[DUEL] {DEFAULT}Один из игроков уже участвует или ожидает вызова.");
			return 0;
		}

		int now = GetTime();
		int cd = g_cvDuelCooldown.IntValue;
		if (cd > 0 && now - g_iLastChallengeTime[param1] < cd)
		{
			CGOPrintToChat(param1, "{GREEN}[DUEL] {DEFAULT}Подождите {RED}%d{DEFAULT} сек. перед следующим вызовом.", cd - (now - g_iLastChallengeTime[param1]));
			return 0;
		}

		char info[8];
		menu.GetItem(param2, info, sizeof(info));
		DuelWeaponMode mode = view_as<DuelWeaponMode>(StringToInt(info));

		SendChallenge(param1, target, mode);
	}
	else if (action == MenuAction_Cancel && param2 == MenuCancel_ExitBack)
	{
		if (IsValidHuman(param1))
		{
			OpenOpponentSelectMenu(param1);
		}
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

void SendChallenge(int challenger, int target, DuelWeaponMode mode)
{
	g_iLastChallengeTime[challenger] = GetTime();
	g_iPendingFrom[target] = challenger;
	g_iPendingTarget[challenger] = target;
	g_ePendingWeapon[target] = mode;

	if (g_hPendingTimer[target] != null)
	{
		delete g_hPendingTimer[target];
	}
	g_hPendingTimer[target] = CreateTimer(20.0, Timer_ChallengeTimeout, GetClientUserId(target), TIMER_FLAG_NO_MAPCHANGE);

	char modeName[32];
	GetWeaponModeName(mode, modeName, sizeof(modeName));

	CGOPrintToChatAll("{GREEN}[DUEL] {LIGHTBLUE}%N {DEFAULT}вызвал {RED}%N {DEFAULT}на дуэль ({LIME}%s{DEFAULT})!", challenger, target, modeName);
	PlayCSGOSoundClient(target, SOUND_CHALLENGE);
	PlayCSGOSoundClient(challenger, SOUND_CHALLENGE);

	Menu menu = new Menu(Handler_AcceptDuel);
	menu.SetTitle("═══ ВЫЗОВ НА ДУЭЛЬ ═══\nОт игрока: %N\nОружие: %s\nФормат: до %d побед",
		challenger, modeName, g_cvDuelWins.IntValue);
	menu.AddItem("accept", "Принять дуэль");
	menu.AddItem("decline", "Отказаться");
	menu.ExitButton = false;
	menu.Display(target, 20);
}

public Action Timer_ChallengeTimeout(Handle timer, int targetUserId)
{
	int target = GetClientOfUserId(targetUserId);
	if (1 <= target <= MaxClients)
	{
		g_hPendingTimer[target] = null;
		int sender = g_iPendingFrom[target];
		if (sender != 0)
		{
			g_iPendingFrom[target] = 0;
			if (1 <= sender <= MaxClients && g_iPendingTarget[sender] == target)
			{
				g_iPendingTarget[sender] = 0;
				if (IsClientInGame(sender))
				{
					CGOPrintToChat(sender, "{GREEN}[DUEL] {LIGHTBLUE}%N {DEFAULT}не ответил на вызов на дуэль.", target);
				}
			}
			if (IsClientInGame(target))
			{
				CGOPrintToChat(target, "{GREEN}[DUEL] {DEFAULT}Время на принятие дуэли истекло.");
			}
		}
	}
	return Plugin_Stop;
}

public int Handler_AcceptDuel(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsValidHuman(param1))
		{
			return 0;
		}

		int sender = g_iPendingFrom[param1];
		DuelWeaponMode mode = g_ePendingWeapon[param1];

		if (g_hPendingTimer[param1] != null)
		{
			delete g_hPendingTimer[param1];
			g_hPendingTimer[param1] = null;
		}
		g_iPendingFrom[param1] = 0;
		if (1 <= sender <= MaxClients && g_iPendingTarget[sender] == param1)
		{
			g_iPendingTarget[sender] = 0;
		}

		if (!IsValidHuman(sender) || GetClientTeam(sender) == GetClientTeam(param1) || GetClientTeam(sender) < CS_TEAM_T || GetClientTeam(param1) < CS_TEAM_T)
		{
			CGOPrintToChat(param1, "{GREEN}[DUEL] {DEFAULT}Невозможно начать дуэль: игрок вышел или сменил команду.");
			return 0;
		}

		char info[16];
		menu.GetItem(param2, info, sizeof(info));

		if (StrEqual(info, "accept"))
		{
			StartDuel(sender, param1, mode);
		}
		else
		{
			CGOPrintToChatAll("{GREEN}[DUEL] {RED}%N {DEFAULT}отказался от дуэли с {LIGHTBLUE}%N{DEFAULT}.", param1, sender);
		}
	}
	else if (action == MenuAction_Cancel && param2 != MenuCancel_Interrupted)
	{
		if (1 <= param1 <= MaxClients && g_iPendingFrom[param1] != 0)
		{
			CancelPendingFor(param1, false);
		}
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

void StartDuel(int p1, int p2, DuelWeaponMode mode)
{
	g_iDuelOpponent[p1] = p2;
	g_iDuelOpponent[p2] = p1;
	g_iDuelScore[p1] = 0;
	g_iDuelScore[p2] = 0;
	g_eDuelWeapon[p1] = mode;
	g_eDuelWeapon[p2] = mode;

	char modeName[32];
	GetWeaponModeName(mode, modeName, sizeof(modeName));

	CGOPrintToChatAll("{GREEN}[DUEL] {DEFAULT}Дуэль началась! {LIGHTBLUE}%N {DEFAULT}vs {RED}%N {DEFAULT}| Режим: {LIME}%s {DEFAULT}| До {GREEN}%d{DEFAULT} побед!",
		p1, p2, modeName, g_cvDuelWins.IntValue);

	ShowScorePanelAll(p1, p2, 0, 0, mode, false, true);
	PlayCSGOSoundAll(SOUND_START);
	CheckPure1v1Enforcement(p1, p2);
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	// Check if server only has a 1v1 duel pair alive
	for (int i = 1; i <= MaxClients; i++)
	{
		int opp = g_iDuelOpponent[i];
		if (opp > i && IsValidHuman(i) && IsValidHuman(opp))
		{
			CheckPure1v1Enforcement(i, opp);
		}
	}
}

public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	int newTeam = event.GetInt("team");
	if (!IsValidHuman(client))
	{
		return;
	}

	int opp = g_iDuelOpponent[client];
	if (opp != 0 && IsValidHuman(opp))
	{
		if (newTeam < CS_TEAM_T || newTeam == GetClientTeam(opp))
		{
			CGOPrintToChatAll("{GREEN}[DUEL] {DEFAULT}Дуэль между {LIGHTBLUE}%N {DEFAULT}и {RED}%N {DEFAULT}завершена из-за смены команды ({GREEN}%d{DEFAULT}:{RED}%d{DEFAULT}).",
				client, opp, g_iDuelScore[client], g_iDuelScore[opp]);
			ClearDuelPair(client, opp);
		}
	}
}

public Action OnTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[3], float damagePosition[3])
{
	if (attacker <= 0 || attacker > MaxClients || victim <= 0 || victim > MaxClients || attacker == victim)
	{
		return Plugin_Continue;
	}

	if (g_iDuelOpponent[attacker] != victim || g_iDuelOpponent[victim] != attacker)
	{
		return Plugin_Continue;
	}

	DuelWeaponMode mode = g_eDuelWeapon[attacker];
	if (mode == DuelWeapon_All)
	{
		return Plugin_Continue;
	}

	char cls[64];
	GetDamageWeaponClassname(attacker, inflictor, weapon, cls, sizeof(cls));

	bool allowed = false;
	if (mode == DuelWeapon_Knife)
	{
		if (IsKnifeClass(cls) && !(damagetype & (DMG_BLAST | DMG_BURN)))
		{
			allowed = true;
		}
	}
	else if (mode == DuelWeapon_Pistol)
	{
		if (IsPistolClass(cls) && !(damagetype & (DMG_BLAST | DMG_BURN)))
		{
			allowed = true;
		}
	}

	if (!allowed)
	{
		int now = GetTime();
		if (now - g_iLastWarnTime[attacker] >= 2)
		{
			g_iLastWarnTime[attacker] = now;
			char modeName[32];
			GetWeaponModeName(mode, modeName, sizeof(modeName));
			CGOPrintToChat(attacker, "{GREEN}[DUEL] {DEFAULT}В дуэли с {RED}%N {DEFAULT}разрешено только: {LIME}%s{DEFAULT}!", victim, modeName);
		}
		damage = 0.0;
		return Plugin_Handled;
	}

	return Plugin_Continue;
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	int attacker = GetClientOfUserId(event.GetInt("attacker"));

	if (IsValidHuman(victim) && IsValidHuman(attacker) && attacker != victim)
	{
		if (g_iDuelOpponent[attacker] == victim && g_iDuelOpponent[victim] == attacker)
		{
			g_iDuelScore[attacker]++;

			int winTarget = g_cvDuelWins.IntValue;
			int scoreAtt = g_iDuelScore[attacker];
			int scoreVic = g_iDuelScore[victim];
			DuelWeaponMode mode = g_eDuelWeapon[attacker];

			char modeName[32];
			GetWeaponModeName(mode, modeName, sizeof(modeName));

			if (scoreAtt >= winTarget)
			{
				CGOPrintToChatAll("{GREEN}[DUEL] ★ Победитель дуэли: {LIGHTBLUE}%N{DEFAULT}! Итоговый счёт против {RED}%N{DEFAULT}: {GREEN}%d {DEFAULT}: {RED}%d {DEFAULT}(%s)",
					attacker, victim, scoreAtt, scoreVic, modeName);
				ShowScorePanelAll(attacker, victim, scoreAtt, scoreVic, mode, true, true);
				PlayCSGOSoundAll(SOUND_END);
				ClearDuelPair(attacker, victim);
			}
			else
			{
				CGOPrintToChatAll("{GREEN}[DUEL] {LIGHTBLUE}%N {DEFAULT}выиграл раунд у {RED}%N{DEFAULT}! Счёт: {GREEN}%d {DEFAULT}: {RED}%d {DEFAULT}(до %d, %s)",
					attacker, victim, scoreAtt, scoreVic, winTarget, modeName);
				ShowScorePanelAll(attacker, victim, scoreAtt, scoreVic, mode, false, true);
				PlayCSGOSoundAll(SOUND_POINT);
			}
		}
	}

	// Next frame check if round became a pure 1v1 between any active duel pair
	RequestFrame(Frame_CheckAll1v1);
}

public void Frame_CheckAll1v1()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		int opp = g_iDuelOpponent[i];
		if (opp > i && IsValidHuman(i) && IsValidHuman(opp))
		{
			CheckPure1v1Enforcement(i, opp);
		}
	}
}

void CheckPure1v1Enforcement(int p1, int p2)
{
	if (g_eDuelWeapon[p1] == DuelWeapon_All)
	{
		return;
	}

	if (!IsPlayerAlive(p1) || !IsPlayerAlive(p2))
	{
		return;
	}

	// Only switch/ensure weapons automatically when NO other players/bots are alive in T or CT
	int aliveT = 0, aliveCT = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsPlayerAlive(i))
		{
			int t = GetClientTeam(i);
			if (t == CS_TEAM_T) aliveT++;
			else if (t == CS_TEAM_CT) aliveCT++;
		}
	}

	if (aliveT != 1 || aliveCT != 1)
	{
		return;
	}

	int pair[2];
	pair[0] = p1;
	pair[1] = p2;
	DuelWeaponMode mode = g_eDuelWeapon[p1];

	for (int k = 0; k < 2; k++)
	{
		int c = pair[k];
		if (mode == DuelWeapon_Knife)
		{
			int knife = GetPlayerWeaponSlot(c, CS_SLOT_KNIFE);
			if (knife != -1 && IsValidEntity(knife))
			{
				SetEntPropEnt(c, Prop_Send, "m_hActiveWeapon", knife);
			}
		}
		else if (mode == DuelWeapon_Pistol)
		{
			int pistol = GetPlayerWeaponSlot(c, CS_SLOT_SECONDARY);
			if (pistol == -1)
			{
				pistol = GivePlayerItem(c, (GetClientTeam(c) == CS_TEAM_CT) ? "weapon_hkp2000" : "weapon_glock");
			}
			if (pistol != -1 && IsValidEntity(pistol))
			{
				SetEntPropEnt(c, Prop_Send, "m_hActiveWeapon", pistol);
			}
		}
	}
}

void ShowScorePanelAll(int p1, int p2, int s1, int s2, DuelWeaponMode mode, bool isFinished, bool sendPanel)
{
	int panelSec = g_cvPanelTime.IntValue;
	if (!sendPanel || panelSec <= 0)
	{
		return;
	}

	char modeName[32];
	GetWeaponModeName(mode, modeName, sizeof(modeName));

	Panel panel = new Panel();
	if (isFinished)
	{
		panel.SetTitle("═══ ИТОГИ ДУЭЛИ ═══");
	}
	else
	{
		panel.SetTitle("═══ СЧЁТ ДУЭЛИ ═══");
	}

	char line[128];
	Format(line, sizeof(line), "Оружие: %s", modeName);
	panel.DrawText(line);
	panel.DrawText(" ");

	if (isFinished)
	{
		Format(line, sizeof(line), "Победитель: %N!", p1);
		panel.DrawText(line);
		Format(line, sizeof(line), "Финальный счёт: %N [%d : %d] %N", p1, s1, s2, p2);
		panel.DrawText(line);
	}
	else
	{
		Format(line, sizeof(line), "%N : %d", p1, s1);
		panel.DrawText(line);
		Format(line, sizeof(line), "%N : %d", p2, s2);
		panel.DrawText(line);
		Format(line, sizeof(line), "(Игра до %d побед)", g_cvDuelWins.IntValue);
		panel.DrawText(line);
	}

	panel.DrawText(" ");
	panel.CurrentKey = 10;
	panel.DrawItem("Закрыть");

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsValidHuman(i) && GetClientMenu(i) == MenuSource_None)
		{
			panel.Send(i, Handler_ScorePanel, panelSec);
		}
	}

	delete panel;
}

void ShowAllActiveDuelsToClient(int client)
{
	Panel panel = new Panel();
	panel.SetTitle("═══ АКТИВНЫЕ ДУЭЛИ ═══");

	char line[128], modeName[32];
	int count = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		int opp = g_iDuelOpponent[i];
		if (opp > i && IsValidHuman(i) && IsValidHuman(opp))
		{
			count++;
			GetWeaponModeName(g_eDuelWeapon[i], modeName, sizeof(modeName));
			Format(line, sizeof(line), "%d) %N [%d : %d] %N (%s)", count, i, g_iDuelScore[i], g_iDuelScore[opp], opp, modeName);
			panel.DrawText(line);
		}
	}

	if (count == 0)
	{
		panel.DrawText("Сейчас активных дуэлей нет.");
	}

	panel.DrawText(" ");
	panel.CurrentKey = 10;
	panel.DrawItem("Закрыть");
	panel.Send(client, Handler_ScorePanel, 10);
	delete panel;
}

public int Handler_ScorePanel(Menu menu, MenuAction action, int param1, int param2)
{
	return 0;
}

bool HasAnyActiveDuel()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		int opp = g_iDuelOpponent[i];
		if (opp > i && IsValidHuman(i) && IsValidHuman(opp))
		{
			return true;
		}
	}
	return false;
}

void GetWeaponModeName(DuelWeaponMode mode, char[] buf, int maxlen)
{
	switch (mode)
	{
		case DuelWeapon_All:    strcopy(buf, maxlen, "Все (любое оружие)");
		case DuelWeapon_Pistol: strcopy(buf, maxlen, "Только пистолеты");
		case DuelWeapon_Knife:  strcopy(buf, maxlen, "Только ножи");
		default:                strcopy(buf, maxlen, "Все");
	}
}

void GetTeamTag(int team, char[] buf, int maxlen)
{
	if (team == CS_TEAM_CT) strcopy(buf, maxlen, "[CT]");
	else if (team == CS_TEAM_T) strcopy(buf, maxlen, "[T]");
	else strcopy(buf, maxlen, "[SPEC]");
}

void GetDamageWeaponClassname(int attacker, int inflictor, int weapon, char[] cls, int maxlen)
{
	cls[0] = '\0';
	if (weapon != -1 && IsValidEntity(weapon))
	{
		GetEntityClassname(weapon, cls, maxlen);
		return;
	}
	if (inflictor > MaxClients && IsValidEntity(inflictor))
	{
		GetEntityClassname(inflictor, cls, maxlen);
		return;
	}
	if (inflictor == attacker)
	{
		int active = GetEntPropEnt(attacker, Prop_Send, "m_hActiveWeapon");
		if (active != -1 && IsValidEntity(active))
		{
			GetEntityClassname(active, cls, maxlen);
		}
	}
}

bool IsKnifeClass(const char[] cls)
{
	return (strncmp(cls, "weapon_knife", 12) == 0 || StrEqual(cls, "weapon_bayonet"));
}

bool IsPistolClass(const char[] cls)
{
	return (StrEqual(cls, "weapon_glock") ||
			StrEqual(cls, "weapon_hkp2000") ||
			StrEqual(cls, "weapon_usp_silencer") ||
			StrEqual(cls, "weapon_elite") ||
			StrEqual(cls, "weapon_p250") ||
			StrEqual(cls, "weapon_tec9") ||
			StrEqual(cls, "weapon_fiveseven") ||
			StrEqual(cls, "weapon_cz75a") ||
			StrEqual(cls, "weapon_deagle") ||
			StrEqual(cls, "weapon_revolver"));
}

void PrecacheCSGOSound(const char[] relPath)
{
	char dlPath[PLATFORM_MAX_PATH];
	Format(dlPath, sizeof(dlPath), "sound/%s", relPath);
	if (FileExists(dlPath))
	{
		AddFileToDownloadsTable(dlPath);
	}

	char fakePath[PLATFORM_MAX_PATH];
	Format(fakePath, sizeof(fakePath), "*%s", relPath);
	int table = FindStringTable("soundprecache");
	if (table != INVALID_STRING_TABLE && FindStringIndex(table, fakePath) == INVALID_STRING_INDEX)
	{
		bool save = LockStringTables(false);
		AddToStringTable(table, fakePath);
		LockStringTables(save);
	}
}

void PlayCSGOSoundAll(const char[] relPath)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsValidHuman(i))
		{
			PlayCSGOSoundClient(i, relPath);
		}
	}
}

void PlayCSGOSoundClient(int client, const char[] relPath)
{
	if (!IsValidHuman(client))
	{
		return;
	}
	char fakePath[PLATFORM_MAX_PATH];
	Format(fakePath, sizeof(fakePath), "*%s", relPath);
	EmitSoundToClient(client, fakePath, SOUND_FROM_PLAYER, SNDCHAN_AUTO, SNDLEVEL_NONE, SND_NOFLAGS, 0.9);
}

bool IsValidHuman(int client)
{
	return (1 <= client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client) && !IsClientSourceTV(client));
}

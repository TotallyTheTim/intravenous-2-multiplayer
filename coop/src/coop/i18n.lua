-- Player-facing text in the game's own language (Options > Language). Only Russian so far; anything missing
-- falls back to English. Keys are the English text; `%s`/`%d` templates take their values as extra arguments.
-- The debug overlay and log lines stay English. Banners and toasts are stored in English (the harness reads
-- them) and translated where they're drawn.

local RU = {
	-- Multiplayer panel
	["Multiplayer"] = "Мультиплеер",
	["No friends in Intravenous 2 right now"] = "Сейчас нет друзей в Intravenous 2",
	["Refresh"] = "Обновить",
	["Infinite"] = "Бесконечно",
	["Dead = dead"] = "Насмерть",
	["  (host)"] = "  (хост)",
	["  (you)"] = "  (вы)",
	["Waiting for an answer%-3s  %d s%s"] = "Ждём ответа%-3s  %d с%s",
	[", attempt %d"] = ", попытка %d",
	["the host"] = "",
	["In game - friends who join now come straight to you."] =
		"В игре - друзья, которые подключатся сейчас, сразу попадут к вам.",
	["In game with %s."] = "Вы в игре. Хост: %s.",
	["Connected! Waiting for %s to load a level."] = "Подключено! Ждём, пока хост %s загрузит уровень.",
	["Couldn't connect: %s"] = "Не удалось подключиться: %s",
	["Attempting to connect to %s"] = "Подключение к %s",
	["Cancel"] = "Отмена",
	["Chat (co-op)"] = "Чат (кооп)",
	["Ping (co-op)"] = "Метка (кооп)",
	["enemy"] = "враг",
	["civilian"] = "гражданский",
	["body"] = "тело",
	["door"] = "дверь",
	["Max players"] = "Игроков",
	["Friendly fire"] = "Друж. огонь",
	["Outlines"] = "Контуры",
	["Indicator"] = "Указатель",
	["Lives"] = "Жизни",
	["Back"] = "Назад",
	["You"] = "Вы",
	["Player"] = "Игрок",
	["Name"] = "Имя",
	["Random"] = "Наугад",
	["Colour"] = "Цвет",
	["auto"] = "авто",
	["Auto"] = "Авто",
	["Lightness"] = "Яркость",
	["Chroma"] = "Цветность",
	["Hue"] = "Оттенок",
	["Auto gives you your player slot's colour: cyan, orange, green or pink."] =
		"'Авто' даёт цвет вашего номера игрока: голубой, оранжевый, зелёный или розовый.",
	["open slot"] = "свободно",
	["%d open slots"] = "свободно мест: %d",
	-- Mod differences (coop/mods.lua)
	["Mods differ for %d player(s)"] = "Другие моды у игроков: %d",
	["Workshop item %s"] = "Предмет Мастерской %s",
	["%s has different mods - see the player list"] = "У %s другие моды - см. список игроков",
	["Mod differences"] = "Различия в модах",
	["Joiners whose mods differ from yours. Map packs aren't compared."] =
		"Игроки, у которых моды не совпадают с вашими. Наборы карт не сравниваются.",
	["They have, you don't:"] = "Есть у них, нет у вас:",
	["You have, they don't:"] = "Есть у вас, нет у них:",
	["Send to chat"] = "В чат",
	["Open in browser"] = "Открыть",
	["local mod"] = "локальный мод",
	["Your mods differ from the host's - see the host in the player list"] = "Ваши моды отличаются от модов хоста - см. хоста в списке игроков",
	["The host's mods against yours. Map packs aren't compared."] = "Моды хоста и ваши. Наборы карт не сравниваются.",
	["The host has, you don't:"] = "Есть у хоста, нет у вас:",
	["You have, the host doesn't:"] = "Есть у вас, нет у хоста:",
	["Restart without your mods the host doesn't have, then join again. Only for this launch: your mod settings stay as they are. Mods that load before co-op can't be skipped."] =
		"Перезапуск без ваших модов, которых нет у хоста, и снова вход. Только на этот запуск: настройки модов не меняются. Моды, которые загружаются раньше co-op, пропустить нельзя.",
	["Restart to match the host"] = "Перезапуск под моды хоста",
	["Host rules"] = "Правила хоста",
	["on"] = "вкл",
	["off"] = "выкл",
	["Copy invite code"] = "Скопировать код",
	["Invite code copied - send it to a friend, they paste it under Find game"] =
		"Код скопирован - отправьте его другу, он вставит его в \"Найти игру\"",
	["Host (local test)"] = "Хост (локальный тест)",
	["Join localhost"] = "Подключиться к localhost",
	["Leave session"] = "Покинуть сессию",
	["Play"] = "Играть",
	["Steam isn't running, so online play is unavailable. Start Steam and restart the game."] =
		"Steam не запущен, поэтому онлайн-игра недоступна. Запустите Steam и перезапустите игру.",

	-- Connection (toasts, the panel's "Couldn't connect" line, refusals from the host)
	["Disconnected: %s"] = "Отключено: %s",
	["rejected"] = "отказано",
	["host gone"] = "хост недоступен",
	["joining a friend from Steam"] = "подключение к другу через Steam",
	["no answer from %s - is the host in Multiplayer > Host game with the same mod version?"] =
		"нет ответа от %s - хост открыл 'Мультиплеер' > 'Создать игру' и у него та же версия мода?",
	["Can't join: %s"] = "Не удалось подключиться: %s",
	["version mismatch: host %s, you %s"] = "разные версии мода: у хоста %s, у вас %s",
	["session full (%d players)"] = "сессия заполнена (игроков: %d)",
	["%s joined"] = "%s присоединился",
	["%s left the game"] = "%s покинул игру",
	-- Shop purchases unlocked for the team (gear.lua)
	["%s unlocked %s (%s) for %s (%s)"] = "%s открыл %s (%s) для %s (%s)",
	["%s unlocked %s (%s)"] = "%s открыл %s (%s)",
	["ammo"] = "патроны",
	["%s joined the game"] = "%s присоединился к игре",
	["The host left the game"] = "Хост вышел из игры",

	-- In a level
	["Loading the world failed"] = "Не удалось загрузить мир",
	["Waiting for others to load in"] = "Ждём, пока загрузятся остальные",
	["A teammate is taking long - continuing without waiting"] = "Товарищ загружается слишком долго - продолжаем без него",
	["%s picked up a key"] = "%s подобрал ключ",
	["%s is out of lives"] = "У %s закончились жизни",
	["Revived %s"] = "%s снова в строю",
	["Revive interrupted"] = "Поднятие прервано",
	["%s bled out"] = "%s погибает от потери крови",
	["Revive %s"] = "Поднять %s",
	["your teammate"] = "ваш товарищ",
	["a teammate"] = "товарищ",
	["Friend"] = "Друг",
	["Everyone is down - waiting for the host to press R"] = "Все умерли - ждём, пока хост нажмёт R",
	["Loaded - waiting for the host to continue"] = "Загружено - ждём, пока хост продолжит",
	["The host is choosing"] = "Хост делает выбор",
	["Waiting for teammates to finish the cutscene"] = "Ждём, пока товарищи досмотрят катсцену",
	["Waiting for %s to reach you"] = "Ждём, пока %s подойдёт к вам",
	["Reach %s to start the cutscene"] = "Подойдите к %s, чтобы началась катсцена",
	["Waiting for a teammate to load in"] = "Ждём, пока загрузится товарищ",
	["Host finished the level - waiting for the next one"] = "Хост завершил уровень - ждём следующий",
	["Waiting for the host to continue"] = "Ждём, пока хост продолжит",
	["Connected - waiting for the host to load a level"] = "Подключено - ждём, пока хост загрузит уровень",
	["Host paused"] = "Хост поставил игру на паузу",

	-- HUD
	["BLEEDING OUT - %d%%"] = "КРОВОТЕЧЕНИЕ - %d%%",
	["DEAD - back next level"] = "МЕРТВ до след. уровня",
	["Spectating %s"] = "Наблюдение: %s",
	["[%s] next player"] = "[%s] следующий игрок",
	["No lives left"] = "Жизней не осталось",
	-- Russian plurals have three forms; "remaining: n" needs only one.
	["1 life remaining"] = "Осталась 1 жизнь",
	["%d lives remaining"] = "Осталось жизней: %d",
	-- 0.5.26: waiting screen, session and in-level messages
	["Waiting for %s: %s"] = "Ждём %s: %s",
	["ready"] = "готов",
	["loading"] = "загружается",
	["on the loading screen"] = "на экране загрузки",
	["picking a loadout"] = "выбирает снаряжение",
	["in a conversation"] = "в диалоге",
	["watching the cutscene"] = "смотрит катсцену",
	["Only the host can move the team to the next level"] = "Только хост может перейти на следующий уровень",
	["Only the host can finish the level - get the host to the exit"] = "Закончить уровень может только хост - ведите хоста к выходу",
	["%s reached the exit"] = "%s добрался до выхода",
	["The host"] = "Хост",
	["Only the host can restart"] = "Перезапустить может только хост",
	["%s couldn't join: %s"] = "%s не смог присоединиться: %s",
	["A player"] = "Игрок",
	["No word from the host for %d s (loading, or the connection dropped)"] = "Хост молчит уже %d с (загрузка или обрыв связи)",
	["OUT - back after a restart or the next level"] = "ВЫБЫЛ - вернётесь после перезапуска или на следующем уровне",
	["BLEEDING OUT - %d s"] = "ИСТЕКАЕТЕ КРОВЬЮ - %d с",
	["%s is reviving you"] = "%s поднимает вас",
	["A teammate can revive you - hold on"] = "Товарищ может вас поднять - держитесь",
	["(paused)"] = "(пауза)",
	["%d lives"] = "жизней: %d",
	["%s is out"] = "%s выбыл",
	["%s is down"] = "%s ранен",
	["You are out of lives"] = "У вас закончились жизни",
	["You bled out"] = "Вы истекли кровью",
	["Revive interrupted - stay close to them"] = "Подъём прерван - оставайтесь рядом",
	["%s revived you"] = "%s поднял вас",
	["You picked up a key - everyone has it"] = "Вы подобрали ключ - он есть у всех",
	["A teammate"] = "Товарищ",
	["%s shot you"] = "%s попал в вас",

	-- 0.5.26: Multiplayer window in steps, join approval, kick, invites, pause-menu Players window
	["Name and colour"] = "Имя и цвет",
	["Edit"] = "Изменить",
	["Start"] = "Начать",
	["Close"] = "Закрыть",
	["Players"] = "Игроки",
	["Players and join requests"] = "Игроки и запросы на вход",
	["Accept"] = "Принять",
	["Deny"] = "Отклонить",
	["%d ms"] = "%d мс",
	["New code"] = "Новый код",
	["New invite code copied - the old one no longer works"] = "Новый код скопирован - старый больше не действует",
	["Invite sent to %s"] = "Приглашение отправлено: %s",
	["No Steam friends found."] = "Друзья в Steam не найдены.",
	["%s wants to join - open the pause menu"] = "%s хочет присоединиться - откройте меню паузы",
	["%s wants to join - open Multiplayer"] = "%s хочет присоединиться - откройте Мультиплеер",
	["Waiting for the host to let you in..."] = "Ждём, пока хост вас впустит...",
	["Waiting for the host to let you in"] = "Ждём, пока хост вас впустит",
	["%d s left"] = "осталось %d с",
	["The host didn't let you in"] = "Хост вас не впустил",
	["Kicked by the host"] = "Хост исключил вас из игры",
	["The host didn't answer your join request"] = "Хост не ответил на ваш запрос на вход",
	["too many players waiting to join"] = "слишком много игроков ждут входа",
	["timeout"] = "нет ответа",
	["denied"] = "хост отказал во входе",
	["kicked"] = "исключён хостом",

	-- From the sync agent
	["Waiting for the host to choose the time of entry"] = "Ждём, пока хост выберет время входа",
	["Syncing with host..."] = "Синхронизация с хостом...",
	["Syncing %s..."] = "Синхронизация: %s...",
	["%s is still loading - going on without waiting"] = "%s ещё загружается - продолжаем без ожидания",
	["Press F8 again to close the debug view"] = "Нажмите F8 ещё раз, чтобы закрыть отладку",
	["OUT"] = "ВЫБЫЛ",
	["%s wants to join"] = "%s хочет присоединиться",
	["Pause menu > Players"] = "Меню паузы > Игроки",

	-- ==== NETWORK AGENT STRINGS: the main session adds the network layer's new strings here ====
	-- Server browser (coop/menu_find.lua, coop/net/lobby.lua)
	["Host for friends"] = "Игра для друзей",
	["Public games"] = "Публичные игры",
	["Public games need Steam."] = "Для публичных игр нужен Steam.",
	["Search failed: %s"] = "Поиск не удался: %s",
	["Searching..."] = "Поиск...",
	["Host"] = "Хост",
	["approval"] = "по одобрению",
	["Full"] = "Мест нет",
	["Join"] = "Войти",
	["Joining %s..."] = "Подключение к %s...",
	["Couldn't join that game: %s"] = "Не удалось войти в эту игру: %s",
	["Steam unavailable"] = "Steam недоступен",
	["Steam search failed"] = "поиск в Steam не удался",
	["no answer from Steam"] = "Steam не ответил",
	["lobby gone"] = "игра уже закрыта",
	["not allowed"] = "вход запрещён",
	["full"] = "мест нет",
	["error"] = "ошибка",
	["banned"] = "вы заблокированы",
	["limited account"] = "ограниченный аккаунт Steam",
	["blocked"] = "заблокировано",
	["Menu"] = "Меню",

	-- 0.5.67: lobby state, slot status, join sources (coop/net/session.lua, coop/menu_lobby.lua, coop/menu_find.lua)
	["Campaign"] = "Кампания",
	["in menu"] = "в меню",
	["in level"] = "на уровне",
	["host"] = "хост",
	["connecting"] = "подключается",
	["Host picks the game"] = "Игру выбирает хост",
	["Mode"] = "Режим",
	["Map"] = "Карта",
	["Normal health"] = "Обычное здоровье",
	["Double health"] = "Двойное здоровье",
	["Triple health"] = "Тройное здоровье",
	["fog of war"] = "туман войны",
	["ricochet party"] = "рикошеты",
	["player outlines"] = "контуры игроков",
	["Auto-accept friends: %s"] = "Друзья входят без одобрения: %s",
	["Anyone can join: %s"] = "Вход для всех: %s",
	-- Multiplayer redesign (menu_lobby.lua)
	["Co-op - 1-%d"] = "Кооператив - 1-%d",
	["PVP - 2-%d"] = "PVP - 2-%d",
	["PVP"] = "PVP",
	["Play the story together. Continue your last save or start a new game; everyone joins you in the level."] = "Проходите сюжет вместе. Продолжите последнее сохранение или начните новую игру - все попадут на уровень с вами.",
	["Normal"] = "Обычное",
	["Double"] = "Двойное",
	["Triple"] = "Тройное",
	["Wait - someone is still loading"] = "Подождите - кто-то ещё загружается",
	["PVP isn't installed"] = "PVP не установлен",
	["Not everyone has this map"] = "Эта карта есть не у всех",
	["Up next: %s on %s"] = "Далее: %s, карта %s",
	["You're not in a session."] = "Вы не в сессии.",
	["Find game"] = "Найти игру",
	["Hosting - public game. Pick a mode and a map, then press Play. Anyone can find it under Find game."] = "Вы хост - публичная игра. Выберите режим и карту и нажмите \"Играть\". Её видно всем в \"Найти игру\".",
	["Hosting - friends only. Pick a mode and a map, then press Play. Friends can join from Steam or with your code."] = "Вы хост - только для друзей. Выберите режим и карту и нажмите \"Играть\". Друзья подключатся через Steam или по вашему коду.",
	["Connected to %s's lobby. The host picks the mode and map; the match starts when they press Play."] = "Вы в лобби %s. Режим и карту выбирает хост; матч начнётся, когда он нажмёт \"Играть\".",
	["Friends only"] = "Только друзья",
	["Make public"] = "Сделать публичной",
	["Mode (host picks)"] = "Режим (выбирает хост)",
	["%s: %s"] = "%s: %s",
	["Health"] = "Здоровье",
	["Fog of War"] = "Туман войны",
	["Ricochet party"] = "Рикошеты",
	["Player outlines"] = "Контуры игроков",
	["Teams: %d"] = "Команды: %d",
	["Teams: off"] = "Команды: выкл",
	["Teams"] = "Команды",
	["Team damage"] = "Урон по своим",
	["Shuffle teams"] = "Перемешать команды",
	["Now - updates live"] = "Сейчас - обновляется вживую",
	["Up next - updates live"] = "Далее - обновляется вживую",
	["All maps"] = "Все карты",
	["See all maps"] = "Все карты",
	["Modifiers"] = "Модификаторы",
	["Continue"] = "Продолжить",
	["New game"] = "Новая игра",
	["Load mission"] = "Загрузить миссию",
	["Savefiles"] = "Сохранения",
	["Your friends load in with you."] = "Друзья загрузятся вместе с вами.",
	["Rules"] = "Правила",
	["%s on %s"] = "%s, карта %s",
	["%s - %d/%d in lobby"] = "%s - %d/%d в лобби",
	["Can't start: %s"] = "Нельзя начать: %s",
	["Lobby %d/%d"] = "Лобби %d/%d",
	["Friends"] = "Друзья",
	["In lobby - %s %d/%d"] = "В лобби - %s %d/%d",
	["In match - %s %d/%d"] = "В матче - %s %d/%d",
	["Hosting"] = "Создал игру",
	["In Intravenous 2"] = "В Intravenous 2",
	["In your lobby"] = "В вашем лобби",
	["You're in this game"] = "Вы в этой игре",
	["Invite"] = "Пригласить",
	-- Multiplayer redesign (menu_find.lua)
	["Paste an invite code..."] = "Вставьте код приглашения...",
	["Join with code"] = "Войти по коду",
	["Invited"] = "Приглашён",
	["Host a game to invite"] = "Нужно быть хостом",
	["Couldn't send the invite"] = "Не удалось отправить приглашение",
	["version %s - other versions greyed out"] = "версия %s - другие версии серым",
	["No public games right now"] = "Сейчас нет публичных игр",
	["Open"] = "Открыто",
	["Approval"] = "По одобрению",
	["Leave your lobby (%d players) and join %s?"] = "Покинуть своё лобби (игроков: %d) и войти к %s?",
	["Leave this game and join %s?"] = "Покинуть эту игру и войти к %s?",
	["Leave and join"] = "Покинуть и войти",
	["No invite code there - ask the host for theirs (Copy invite code)"] = "Кода приглашения нет - попросите его у хоста (Скопировать код приглашения)",
	["That's your own invite code"] = "Это ваш собственный код приглашения",
	["the game"] = "игре",
	["Joining %s"] = "Подключение к %s",
	["Joining a game"] = "Подключение к игре",
	["Waiting for the host to let you in... %s"] = "Ждём, пока хост вас впустит... %s",
	["They get a pop-up with your name. Steam friends usually get in at once."] = "Хост видит окно с вашим именем. Друзья в Steam обычно входят сразу.",
	["Connecting"] = "Подключение",
	["%d s"] = "%d с",
	-- Multiplayer redesign (menu_request.lua)
	["Join requests"] = "Запросы на вход",
	["Steam friend"] = "Друг в Steam",
	["Invite code"] = "Код приглашения",
	["Direct connection"] = "Прямое подключение",
	["Not a Steam friend"] = "Не друг в Steam",
	["Steam"] = "Steam",
	["%s left"] = "осталось %s",
	["Accept all"] = "Принять всех",
	["%s wants to join - open the pause menu to answer"] = "%s хочет присоединиться - откройте меню паузы, чтобы ответить",
	["No one is waiting to join"] = "Никто не ждёт входа",
	["Open the pause menu to answer join requests"] = "Откройте меню паузы, чтобы ответить на запросы",
	-- Lobby extras (menu_lobby.lua): countdown, chat, map search, last match, kick/ban
	["Starting %s in %d..."] = "Запуск: %s через %d...",
	["%s cancelled"] = "%s отменил запуск",
	["Host changed the settings"] = "Хост изменил настройки",
	["Search maps..."] = "Поиск карт...",
	["No map matches"] = "Карт не найдено",
	["Mode (locked in game)"] = "Режим (не меняется в игре)",
	["Chat"] = "Чат",
	["Chat - Enter sends"] = "Чат - Enter отправляет",
	["Kick"] = "Выгнать",
	["Ban"] = "Бан",
	["You were banned from this lobby"] = "Вас забанили в этом лобби",
	["Last: %s - %s"] = "Прошлый матч: %s - %s",
	["Last: %s"] = "Прошлый матч: %s",
	["%s won"] = "победил %s",
	["%s won %d-%d"] = "победил %s, %d-%d",
	["%s led %d-%d"] = "вёл %s, %d-%d",
	["tied %d-%d"] = "ничья %d-%d",
	-- Session (net/session.lua): reconnect, Make host, session ends; main menu (menu_mp.lua)
	["Leave the session to play solo"] = "Выйдите из сессии, чтобы играть одному",
	["In lobby"] = "В лобби",
	["In match"] = "В матче",
	["Reconnecting"] = "Переподключение",
	["Changing host"] = "Смена хоста",
	["Joining"] = "Подключение",
	["The host left the session"] = "Хост завершил сессию",
	["Connection to the host lost"] = "Связь с хостом потеряна",
	["Couldn't reach the new host"] = "Не удалось связаться с новым хостом",
	["Connection to %s lost - reconnecting"] = "Связь с %s потеряна - переподключаемся",
	["%s is back"] = "%s вернулся",
	["%s lost connection - slot held for %d s"] = "%s потерял связь - место держим %d с",
	["You're the host now"] = "Теперь вы хост",
	["%s is the host now - following"] = "%s теперь хост - переходим к нему",
	["Couldn't reach %s - you're the host again"] = "Не удалось связаться с %s - вы снова хост",
	["Couldn't host: %s"] = "Не удалось создать игру: %s",
	["Only the host can hand the session over"] = "Передать сессию может только хост",
	["Not in the session"] = "Не в сессии",
	["Only in a Steam session"] = "Только в сессии Steam",
	["Only in the lobby, not during a level"] = "Только в лобби, не во время уровня",
}

-- Lobby round 2 (coop/menu_lobby.lua, coop/menu_ended.lua; Agent C's block).
for en, ru in pairs({
	["just now"] = "только что",
	["%d min ago"] = "%d мин назад",
	["%d h ago"] = "%d ч назад",
	["%d days ago"] = "%d дн. назад",
	["%sx"] = "x%s",
	["saved %s"] = "сохранено %s",
	["%s, round %d"] = "%s, раунд %d",
	["typing"] = "пишет",
	["editing"] = "настраивает",
	["reconnecting"] = "переподключается",
	["muted"] = "без звука",
	["Co-op campaign"] = "Кооп-кампания",
	["Co-op"] = "Кооп",
	["Co-op campaigns"] = "Кооп-кампании",
	["Host game"] = "Создать игру",
	["Join game"] = "Найти игру",
	["DLC"] = "DLC",
	["missing"] = "нет",
	["%s doesn't have %s"] = "У %s нет %s",
	["built-in"] = "встроенная",
	["workshop"] = "мастерская",
	["local"] = "локальная",
	["by %s"] = "автор: %s",
	["In game - %s. Friends who join now come straight to you."] =
		"В игре - %s. Друзья, которые подключатся сейчас, сразу попадут к вам.",
	["In game with %s - %s."] = "Вы в игре. Хост: %s - %s.",
	["Match over - everyone is back in the lobby. Rematch, change the map, or pick another mode."] =
		"Матч окончен - все снова в лобби. Реванш, другая карта или другой режим.",
	["Match over - everyone is back in the lobby. The host picks what's next."] =
		"Матч окончен - все снова в лобби. Хост выбирает, что дальше.",
	["Hosting - public game. Press Play when everyone is in. Anyone can find it under Find game."] =
		"Вы хост - открытая игра. Нажмите «Играть», когда все соберутся. Её видно в «Найти игру».",
	["Hosting - friends only. Press Play when everyone is in. Friends can join from Steam or with your code."] =
		"Вы хост - только друзья. Нажмите «Играть», когда все соберутся. Друзья заходят через Steam или по коду.",
	["%d players"] = "Игроков: %d",
	["Wins"] = "Победы",
	["First to %d"] = "До %d побед",
	["Match over"] = "Матч окончен",
	["%s won %s"] = "победил %s, %s",
	["Rounds"] = "Раунды",
	["Kills"] = "Убийства",
	["Deaths"] = "Смерти",
	["Accuracy"] = "Точность",
	["Everyone is back in the lobby. Pick a new mode or map on the left, or run it back."] =
		"Все снова в лобби. Выберите режим или карту слева - или сыграйте ещё раз.",
	["Everyone is back in the lobby. The host picks what's next."] = "Все снова в лобби. Хост выбирает, что дальше.",
	["Rematch"] = "Реванш",
	["Random map"] = "Случайная карта",
	["Back to setup"] = "К настройкам",
	["Same map, same rules"] = "Та же карта, те же правила",
	["Now playing"] = "Сейчас идёт",
	["round %d"] = "раунд %d",
	["Up next"] = "Далее",
	["Next match - map"] = "След. матч - карта",
	["Next match - health"] = "След. матч - здоровье",
	["Next match - wins"] = "След. матч - победы",
	["Next match - modifiers"] = "След. матч - модификаторы",
	["Changes queue up and apply when this match ends. Players see them under Up next."] =
		"Изменения вступят в силу после этого матча. Игроки видят их в разделе «Далее».",
	["End match now"] = "Закончить матч",
	["Sure? End it"] = "Точно? Закончить",
	["Back to lobby after this round"] = "В лобби после раунда",
	["Esc returns to the game"] = "Esc - назад в игру",
	["Sure?"] = "Точно?",
	["Invite via Steam overlay"] = "Пригласить через оверлей Steam",
	["joined %s"] = "зашёл %s",
	["Missing: %s. Those maps are greyed in your list while they are here."] =
		"Нет карт: %s. Пока игрок здесь, они серые в вашем списке.",
	["Mods: %d of theirs you don't have, %d of yours they don't."] =
		"Моды: у вас нет %d из его, у него нет %d из ваших.",
	["Mods differ"] = "Моды отличаются",
	["Show the mod list"] = "Показать список модов",
	["Edit name and colour"] = "Имя и цвет",
	["Make host"] = "Сделать хостом",
	["Mute"] = "Заглушить",
	["Unmute"] = "Включить звук",
	["Steam profile"] = "Профиль Steam",
	["Enjoying the mod?"] = "Нравится мод?",
	["Give a thumbs up to the Co-op mod"] = "Поставить лайк моду Co-op",
	["Give a thumbs up to the PVP mod"] = "Поставить лайк моду PVP",
	["Not now"] = "Не сейчас",
	["Check out the PVP mod"] = "Посмотреть мод PVP",
	["Search friends..."] = "Поиск друзей...",
	["No friend matches"] = "Нет совпадений",
	["Ban from this lobby"] = "Забанить в этом лобби",
	["Connection to %s lost - retrying... %s"] = "Связь с %s потеряна - переподключение... %s",
	["Connection to %s lost - retrying for 60 s"] = "Связь с %s потеряна - пробуем 60 с",
	["Your slot is held for 60 seconds. If the host is still there you go straight back to the level."] =
		"Ваше место держат 60 секунд. Если хост ещё в игре, вы сразу вернётесь на уровень.",
	["%s left - the session ended."] = "%s вышел - сессия окончена.",
	["Lost the connection to %s - the session ended."] = "Связь с %s потеряна - сессия окончена.",
	["The session ended."] = "Сессия окончена.",
	["Host for friends with the same settings"] = "Создать игру для друзей с теми же настройками",
	["Changing host to %s..."] = "Новый хост: %s - переходим...",
	["Everyone follows the new host, the lobby settings come along. If it doesn't work out, you're back in a lobby of your own."] =
		"Все переходят к новому хосту вместе с настройками лобби. Если не выйдет, вы окажетесь в своём лобби.",
}) do
	RU[en] = RU[en] or ru
end

local function isRussian()
	return translation ~= nil and translation.currentLanguage == "ru"
end

function COOP.T(text, ...)
	text = tostring(text)

	local t = isRussian() and RU[text] or text

	if select("#", ...) > 0 then
		return t:format(...)
	end

	return t
end

-- Only text the font really can't draw gets the game's Roboto at about the same height (see pointer.barFont).
-- Pixellari has Cyrillic (and the game gives it Roboto Bold as a per-letter fallback): it used to swap for any
-- non-ASCII byte, so Russian, accents and even an em dash left the game font. Now only e.g. LÖVE's default font
-- (no Cyrillic) or a bare Pixellari (pointer's mini bars) with CJK / emoji swaps.
local wideByHeight = {}

function COOP.wideFont(font, text)
	if not text:find("[\128-\255]") then
		return font
	end

	local ok, has = pcall(font.hasGlyphs, font, text)

	if ok and has then
		return font
	end

	local h = math.floor(font:getHeight() * 0.85)

	if wideByHeight[h] == nil then
		local ok, f = pcall(COOP.native.G.love.graphics.newFont, "fonts/RobotoCondensed-Regular.ttf", h)

		wideByHeight[h] = ok and f or false
	end

	-- Roboto can't draw it either (CJK, emoji): keep the game font, a swap would only change the look.
	local wide = wideByHeight[h]
	local okW, hasW = pcall(function()
		return wide and wide:hasGlyphs(text)
	end)

	return okW and hasW and wide or font
end

-- Every key that has a template has the same placeholders in its translation.
local function marks(s)
	local m = {}

	for p in (s:gsub("%%%%", "")):gmatch("%%[-%d]*%a") do
		m[#m + 1] = p
	end

	return table.concat(m, " ")
end

for en, ru in pairs(RU) do
	assert(marks(en) == marks(ru), "i18n placeholders differ: " .. en)
end

-- Player-facing text in the game's own language (Options > Language). Only Russian so far; anything missing
-- falls back to English. Keys are the English text; `%s`/`%d` templates take their values as extra arguments.
-- The debug overlay and log lines stay English. Banners and toasts are stored in English (the harness reads
-- them) and translated where they're drawn.

local RU = {
	-- Multiplayer panel
	["Multiplayer"] = "Мультиплеер",
	["Join %s"] = "Играть с %s",
	["No friends in Intravenous 2 right now"] = "Сейчас нет друзей в Intravenous 2",
	["Refresh"] = "Обновить",
	["Join friend"] = "Присоединиться к другу",
	["Infinite"] = "Бесконечно",
	["Dead = dead"] = "Насмерть",
	["  (host)"] = "  (хост)",
	["  (you)"] = "  (вы)",
	["Waiting for an answer%-3s  %d s%s"] = "Ждём ответа%-3s  %d с%s",
	[", attempt %d"] = ", попытка %d",
	["the host"] = "",
	["Hosting - waiting for friends. Invite them below, or they pick you under Join friend."] =
		"Вы хост - ждём друзей. Пригласите их кнопкой ниже, или они выберут вас в \"Присоединиться к другу\".",
	["In game - friends who join now come straight to you."] =
		"В игре - друзья, которые подключатся сейчас, сразу попадут к вам.",
	["Your friends are in! Press Start and load a save or start a level - everyone joins you there."] =
		"Друзья подключились! Нажмите \"Начать\" и загрузите сохранение или начните уровень - все попадут туда вместе с вами.",
	["In game with %s."] = "Вы в игре. Хост: %s.",
	["Connected! Waiting for %s to load a level."] = "Подключено! Ждём, пока хост %s загрузит уровень.",
	["Couldn't connect: %s"] = "Не удалось подключиться: %s",
	["Play the campaign together with up to %d friends. Host a game, or join a friend's."] =
		"Проходите кампанию вместе с друзьями (до %d). Создайте игру или присоединитесь к другу.",
	["Attempting to connect to %s"] = "Подключение к %s",
	["Cancel"] = "Отмена",
	["Host settings"] = "Настройки хоста",
	["Chat (co-op)"] = "Чат (кооп)",
	["Ping (co-op)"] = "Метка (кооп)",
	["enemy"] = "враг",
	["civilian"] = "гражданский",
	["body"] = "тело",
	["door"] = "дверь",
	["Max players"] = "Игроков",
	["Friendly fire"] = "Друж. огонь",
	["On"] = "Вкл",
	["Off"] = "Выкл",
	["Outlines"] = "Контуры",
	["Lives"] = "Жизни",
	["Lives: how often each player can be revived per level. Joiners get your settings right away."] =
		"Жизни: сколько раз за уровень можно поднять каждого игрока. Подключившиеся сразу получают ваши настройки.",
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
	["Lobby  %d/%d"] = "Лобби  %d/%d",
	["open slot"] = "свободно",
	["%d open slots"] = "свободно мест: %d",
	-- Mod differences (coop/mods.lua)
	["Mods differ for %d player(s)"] = "Другие моды у игроков: %d",
	["Show mods"] = "Моды",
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
	["Host rules"] = "Правила хоста",
	["Friendly fire %s   Outlines %s   Lives %s"] = "Друж. огонь: %s  Контуры: %s  Жизни: %s",
	["on"] = "вкл",
	["off"] = "выкл",
	["Invite friends (Steam overlay)"] = "Пригласить друзей (оверлей Steam)",
	["Copy invite code"] = "Скопировать код приглашения",
	["Join with copied code"] = "Войти по скопированному коду",
	["Invite code copied - send it to a friend, they pick Join with copied code"] =
		"Код скопирован - отправьте другу, он нажмёт \"Войти по скопированному коду\"",
	["No invite code copied - ask the host for theirs (Copy invite code)"] =
		"В буфере нет кода - попросите хоста скопировать код приглашения",
	["Host (local test)"] = "Хост (локальный тест)",
	["Join localhost"] = "Подключиться к localhost",
	["Leave session"] = "Покинуть сессию",
	["Play"] = "Играть",
	["Host game"] = "Создать игру",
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
	["Join %s (hosting)"] = "Присоединиться: %s (хостит)",
	["Join %s (not hosting)"] = "%s (не хостит)",

	-- 0.5.26: Multiplayer window in steps, join approval, kick, invites, pause-menu Players window
	["Join game"] = "Присоединиться к игре",
	["Browse games"] = "Список игр",
	["Name and colour"] = "Имя и цвет",
	["Edit"] = "Изменить",
	["Start"] = "Начать",
	["Close"] = "Закрыть",
	["Players"] = "Игроки",
	["Players and join requests"] = "Игроки и запросы на вход",
	["Waiting to join"] = "ЖДУТ ВХОДА",
	["Accept"] = "Принять",
	["Deny"] = "Отклонить",
	["Kick?"] = "Выгнать?",
	["%d ms"] = "%d мс",
	["New code"] = "Новый код",
	["New invite code copied - the old one no longer works"] = "Новый код скопирован - старый больше не действует",
	["Invite friend"] = "Пригласить друга",
	["  (playing)"] = "  (в игре)",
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
	-- Server browser (coop/menu_browser.lua, coop/net/lobby.lua)
	["Host for friends"] = "Игра для друзей",
	["Host public game"] = "Публичная игра",
	["Public games"] = "Публичные игры",
	["Public games need Steam."] = "Для публичных игр нужен Steam.",
	["Search failed: %s"] = "Поиск не удался: %s",
	["Searching..."] = "Поиск...",
	["No public games (version %s)"] = "Нет публичных игр (версия %s)",
	["Host"] = "Хост",
	["Level"] = "Уровень",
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
}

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

-- The pixel fonts and LÖVE's default font may lack Cyrillic: non-ASCII text gets the game's Roboto at about the
-- same height (see pointer.barFont).
local wideByHeight = {}

function COOP.wideFont(font, text)
	if not text:find("[^%w%s%p]") then
		return font
	end

	local h = math.floor(font:getHeight() * 0.85)

	if wideByHeight[h] == nil then
		local ok, f = pcall(COOP.native.G.love.graphics.newFont, "fonts/RobotoCondensed-Regular.ttf", h)

		wideByHeight[h] = ok and f or false
	end

	return wideByHeight[h] or font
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

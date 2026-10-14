-- Player-facing text in the game's own language (Options > Language). Only Russian so far; anything missing
-- falls back to English. Keys are the English text; `%s`/`%d` templates take their values as extra arguments.
-- The debug overlay and log lines stay English. Banners and toasts are stored in English (the harness reads
-- them) and translated where they're drawn.

local RU = {
	-- Multiplayer panel
	["Multiplayer"] = "Мультиплеер",
	["Join %s"] = "Присоединиться: %s",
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
	["Your friends are in! Close this window and load a save or start a level - everyone joins you there."] =
		"Друзья подключились! Закройте это окно и загрузите сохранение или начните уровень - все попадут туда вместе с вами.",
	["In game with %s."] = "Вы в игре. Хост: %s.",
	["Connected! Waiting for %s to load a level. You can change your name and colour meanwhile."] =
		"Подключено! Ждём, пока хост %s загрузит уровень. Пока можно поменять имя и цвет.",
	["Couldn't connect: %s"] = "Не удалось подключиться: %s",
	["Play the campaign together with up to 3 friends. Pick a name and colour, then host a game or join a friend."] =
		"Проходите кампанию вместе с тремя друзьями. Выберите имя и цвет, затем создайте игру или присоединитесь к другу.",
	["Attempting to connect to %s"] = "Подключение к хосту %s",
	["Cancel"] = "Отмена",
	["Host settings"] = "Настройки хоста",
	["Max players"] = "Игроков",
	["Friendly fire"] = "Урон по своим",
	["On"] = "Вкл",
	["Off"] = "Выкл",
	["Outlines"] = "Контуры",
	["Lives"] = "Жизни",
	["Lives: how often each player can be revived per level. Joiners get your settings right away."] =
		"Жизни: сколько раз за уровень можно поднять каждого игрока. Подключившиеся сразу получают ваши настройки.",
	["Back"] = "Назад",
	["You"] = "ВЫ",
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
		"Авто даёт цвет вашего номера игрока: голубой, оранжевый, зелёный или розовый.",
	["Lobby  %d/%d"] = "ЛОББИ  %d/%d",
	["open slot"] = "свободно",
	["Host rules"] = "ПРАВИЛА ХОСТА",
	["Friendly fire %s   Outlines %s   Lives %s"] = "Урон по своим: %s   Контуры: %s   Жизни: %s",
	["on"] = "вкл",
	["off"] = "выкл",
	["Invite friends (Steam overlay)"] = "Пригласить друзей (оверлей Steam)",
	["Done - pick a save or level"] = "Готово - выберите сохранение или уровень",
	["Leave session"] = "Покинуть сессию",
	["Play"] = "ИГРА",
	["Host game"] = "Создать игру",
	["Steam isn't running, so online play is unavailable. Start Steam and restart the game."] =
		"Steam не запущен, поэтому онлайн-игра недоступна. Запустите Steam и перезапустите игру.",

	-- Connection (toasts, the panel's "Couldn't connect" line, refusals from the host)
	["Disconnected: %s"] = "Отключено: %s",
	["rejected"] = "отказано",
	["host gone"] = "хост недоступен",
	["joining a friend from Steam"] = "подключение к другу через Steam",
	["no answer from %s - is the host in Multiplayer > Host game with the same mod version?"] =
		"нет ответа от %s - хост открыл Мультиплеер > Создать игру и у него та же версия мода?",
	["Can't join: %s"] = "Не удалось подключиться: %s",
	["version mismatch: host %s, you %s"] = "разные версии мода: у хоста %s, у вас %s",
	["session full (%d players)"] = "сессия заполнена (игроков: %d)",
	["%s joined"] = "%s в игре",
	["%s left the game"] = "%s больше не в игре",
	["The host left the game"] = "Хост вышел из игры",

	-- In a level
	["Loading the world failed"] = "Не удалось загрузить мир",
	["Waiting for others to load in"] = "Ждём, пока загрузятся остальные",
	["A teammate is taking long - continuing without waiting"] = "Товарищ загружается слишком долго - продолжаем без него",
	["%s picked up a key"] = "%s: подобран ключ",
	["%s is out of lives"] = "%s: жизни закончились",
	["Revived %s"] = "%s снова в строю",
	["Revive interrupted"] = "Поднятие прервано",
	["%s bled out"] = "%s погибает от потери крови",
	["Revive %s"] = "Поднять: %s",
	["your teammate"] = "товарищ",
	["a teammate"] = "товарищ",
	["Friend"] = "Друг",
	["Everyone is down - waiting for the host to press R"] = "Все упали - ждём, пока хост нажмёт R",
	["Loaded - waiting for the host to continue"] = "Загружено - ждём, пока хост продолжит",
	["The host is choosing"] = "Хост делает выбор",
	["Waiting for teammates to finish the cutscene"] = "Ждём, пока товарищи досмотрят катсцену",
	["Waiting for a teammate to load in"] = "Ждём, пока загрузится товарищ",
	["Host finished the level - waiting for the next one"] = "Хост завершил уровень - ждём следующий",
	["Waiting for the host to continue"] = "Ждём, пока хост продолжит",
	["Connected - waiting for the host to load a level"] = "Подключено - ждём, пока хост загрузит уровень",
	["Host paused"] = "Хост поставил игру на паузу",

	-- HUD
	["BLEEDING OUT - %d%%"] = "КРОВОТЕЧЕНИЕ - %d%%",
	["DEAD - back next level"] = "ВНЕ ИГРЫ - до следующего уровня",
	["Spectating %s"] = "Наблюдение: %s",
	["[Left click] next player"] = "[ЛКМ] следующий игрок",
	["No lives left"] = "Жизней не осталось",
	-- Russian plurals have three forms; "remaining: n" needs only one.
	["1 life remaining"] = "Осталось жизней: 1",
	["%d lives remaining"] = "Осталось жизней: %d",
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

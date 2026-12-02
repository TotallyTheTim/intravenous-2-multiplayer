-- PVP on a campaign map: the mod. main.lua loads it after its one-copy check (and holds VERSION, which other
-- installed copies read from there).

local VERSION = PVP_VERSION
local native = mapEditor:getMapConfigFileData("boot.lua")
local G = native and native.G

local CHIP = 0.15 -- fraction kept when the victim's recent position says the shot missed
local BODY = 22 -- half a player's width (a player is 38 wide); the rewind check uses this radius
local LEAD_MAX = 0.6 -- seconds of position history the hit check may look back over
local HIT_SLACK = 48 -- how far the victim may have been from where the shooter saw them (puppet smoothing)
local SPAWNS = 32 -- editor objects player_spawn_1 .. player_spawn_32 (PVP_TILES makes 4 per player, cap 8) (more players than spots share them, pvp.assign)
local SHARE_OFFSET = 64 -- a second player on a spot stands this far off it
local BOARD_ROWS = 8 -- round board rows; more players fold into "+N more"
local STRIP_FOR = 12 -- seconds after a (re)load in which loose items are removed (later drops stay)
local PLACE_FOR = 8 -- seconds the intro is allowed to drag a player off their spot before we put them back
local SHOW = 1 -- seconds the off-screen line is visible
local LOOP = 6 -- then hidden for the rest of this many seconds
local START_MONEY = 1000 -- round 1 cash, already in hand. A cheap pistol is 500.
local STARTER = "mk4" -- the poopy .22 pistol, same as zombies
local STARTER_AMMO = "22LR"
local ARMOR_PRICE = { kevlar = 700, plate = 1450, plate_kevlar = 2300 } -- mid +250, top +500 vs 0.1.11
-- PVP prices. Campaign "unique" guns are only ever found, never sold, and guns the campaign hands out for
-- free have price 0: the loadout menu shows both as "Unavailable weapon". In a match every shop gun is
-- non-unique and costs PRICE[id], else its campaign price, else FALLBACK_PRICE. Primaries get +500 in
-- priceOf on top of that; glock18 is +250 here.
local PRICE = {
	-- Guns are priced from their stats (pvp.statPrice, gamemodes/showdown.lua); these are set by hand.
	mk4 = 0, -- the free starter
	molotov = 500, tazer = 300, throwing_knife = 300, disruptor = 500, flashbang = 100,
}
local FALLBACK_PRICE = 1000
-- Base-game guns, taken when this file loads: mods load before the game's DLCs (game.lua: loadMods, then
-- loadDLCS). DLC guns exist only for owners; another player's game can't even build them. Armor: only the
-- three base vests in ARMOR_PRICE (DLC or modded armor is hidden and can't be worn).
local BASE_GUN = {}
local BASE_MOD = {} -- attachments, same reason: a DLC attachment on a Gunfight gun can't exist on other screens

do
	local g = mapEditor:getMapConfigFileData("boot.lua")
	g = g and g.G

	for id in pairs(g and g.weapons and g.weapons.registeredByID or {}) do
		--@iv2 start
		BASE_GUN[id] = id ~= "rogue" or nil -- Roguelike's own gun: a hot reload finds it registered
		--@iv2 end
		--@iv3 start
		-- Roguelike's own guns ("rogue", "rogue_shotgun", ...): registered by now when this runs again (hot reload, a later
		-- load), and they rolled into Gunfight kits and Gun Game ladders.
		BASE_GUN[id] = not id:find("^rogue") or nil
		--@iv3 end
	end

	for id in pairs(g and g.weapons and g.weapons.registeredModsByID or {}) do
		BASE_MOD[id] = true
	end
end
local NEXT_ROUND = 10 -- seconds from a round's end to the next round
local CONTINUE_WINS, CHOICE_NEXT = 3, 3 -- Continue: wins added; seconds from the host's choice to the next round
-- Seconds the host waits after a round is decided before scoring it. A joiner's own death reaches the host a round
-- trip after the shot, so a trade looked like a win for whoever's death arrived second. Another death inside it: draw.
local DRAW_WINDOW = 0.5 -- a trade inside this long is a draw (0.3 -> 0.5, Tim 2026-11-21: draws a bit more often)
-- Removed when a round starts: anything to pick up (money, guns, mags, ammo, armor, healing, keys, intel).
-- Throwables (bottles, bricks) stay.
local ITEMS = {
	money_pickup = true, dropped_weapon = true, dropped_magazine = true, ammo_pickup = true, armor = true,
	bandage = true, pizza = true, beer = true, soda_can = true, keycard = true, keychain = true,
	objective_pickup = true, mod_blueprint = true,
}
-- Removed all round: level exits, story (cutscene/dialogue), NPC spawners and tutorial tips.
local TRIGGERS = {
	level_change = true, level_return = true, extraction_trigger = true, extraction_trigger_npc = true,
	cutscene_trigger = true, cutscene_activator = true, dialogue_trigger = true, npc_spawn = true,
	npc_spawn_trigger = true, tip_trigger = true,
}
-- Tazer mine and healing; tranq rifle, taser and multi-launcher don't work in multiplayer yet. Both EMPs
-- are out of PVP (Tim, 2026-10-29). The motion mine is back in.
local NO_BUY = {
	tazermine = true, painkillers = true, medkit = true,
	tranqrifle = true, tazer = true, multilauncher = true, disruptor = true, disruptor_bag = true,
	noisemaker = true, empty_mag = true,
}
-- Spawn spots: random points a goon can see, kept only if a player there can walk REACH units away.
local REACH = 400 -- ~10 m (a player is 38 wide)
local CELL = 40 -- flood-fill step for that walk check
local TRIES = 8 -- candidate points per goon (most are behind a wall: indoor maps)
local WINS = 5 -- first player to this many round wins resets money and the count
local DOOR = { door = true, door_garage = true, door_sliding = true, keycard_door = true }

local pvp = {
	version = VERSION,
	ledger = {}, -- "attackerNetId:victimNetId" -> damage actually applied
	hist = {}, -- this screen's player, { t, x, y }, last LEAD_MAX+ seconds
}

-- Player-facing PVP text. Lives in this mod only (not co-op's i18n). English keys; Russian when the
-- game language is ru. Menus that run before a match still use T; gameplay hooks stay match-gated.
local RU = {
	["PVP"] = "PVP",
	["Can't start:"] = "Нельзя начать:",
	["Round over"] = "Раунд окончен",
	["%s    dealt %d    taken %d    wins %d    $%d"] = "%s    нанесено %d    получено %d    побед %d    $%d",
	["%s WINS THE MATCH!"] = "%s ПОБЕЖДАЕТ В МАТЧЕ!",
	["Continue: first to %d"] = "Продолжить: до %d побед",
	["Restart"] = "Заново",
	["Rematch"] = "Реванш",
	["Next map"] = "Другая карта",
	["Waiting for the host's choice"] = "Ждём выбора хоста",
	["Player"] = "Игрок",
	["Rounds"] = "Раунды",
	["Kills"] = "Убийства",
	["Deaths"] = "Смерти",
	["Accuracy"] = "Точность",
	["Waiting for the host: continue or restart"] = "Ждём хоста: продолжить или заново",
	["%s wins the round"] = "%s побеждает в раунде",
	["Draw"] = "Ничья",
	["Next round in %d"] = "Следующий раунд через %d",
	["%s is still picking their loadout..."] = "%s ещё выбирает снаряжение...",
	["%s are still picking their loadout..."] = "%s ещё выбирают снаряжение...",
	[" and "] = " и ",
	["No campaign maps found"] = "Кампанийные карты не найдены",
	["No shared custom maps"] = "Нет общих пользовательских карт",
	["See custom maps"] = "Пользовательские карты",
	["View campaign maps"] = "Карты кампании",
	["Not everyone has this map"] = "Эта карта есть не у всех",
	["PVP needs the multiplayer mod."] = "PVP нужен мод мультиплеера.",
	["$%d    wins %d/%d"] = "$%d    побед %d/%d",
	["Maps"] = "Карты",
	["PVP options"] = "Настройки PVP",
	["Campaign maps"] = "Карты кампании",
	["Custom maps"] = "Пользовательские карты",
	["Fog of War: on"] = "Туман войны: вкл",
	["Fog of War: off"] = "Туман войны: выкл",
	["Ricochet party: on"] = "Рикошеты: вкл",
	["Ricochet party: off"] = "Рикошеты: выкл",
	["Health:"] = "Здоровье:",
	["Normal"] = "Обычное",
	["Double"] = "Двойное",
	["Triple"] = "Тройное",
	["Back"] = "Назад",
	["down"] = "ранен",
	["Mode:"] = "Режим:",
	["Showdown"] = "Схватка",
	["The flag is up!"] = "Флаг поднят!",
	["Flag in %d"] = "Флаг через %d",
	["%s is taking the flag"] = "%s захватывает флаг",
	["Earn cash, buy better gear each round."] = "Зарабатывай и покупай снаряжение каждый раунд.",
	["Stay inside the zone. First to %d wins."] = "Оставайся в зоне. Нужно побед: %d.",
	["Same random kit for everyone, new every 2 rounds."] = "Один случайный набор у всех, новый каждые 2 раунда.",
	["Last one standing or hold the flag. First to %d wins."] = "Выживи последним или удержи флаг. Нужно побед: %d.",
	["Gunfight"] = "Перестрелка",
	["GUNFIGHT"] = "ПЕРЕСТРЕЛКА",
	["Gun Game"] = "Гонка вооружений",
	["GUN GAME"] = "ГОНКА ВООРУЖЕНИЙ",
	["Every kill gives you the next gun. 19 guns, the knife, then the VP9."] = "Каждое убийство даёт следующее оружие. 19 стволов, нож, потом VP9.",
	["Respawns on. A knife or melee death sets you back one gun."] = "Возрождение включено. Смерть от ножа или в ближнем бою — на оружие назад.",
	["Respawning in %d"] = "Возрождение через %d",
	["SHOWDOWN"] = "СХВАТКА",
	["SELECTED"] = "ВЫБРАНО",
	["Player outlines: on"] = "Контуры игроков: вкл",
	["Player outlines: off"] = "Контуры игроков: выкл",
	["%d teams"] = "команд: %d",
	["no team damage"] = "без урона по своим",
	["Blue team"] = "Синие",
	["Orange team"] = "Оранжевые",
	["Green team"] = "Зелёные",
	["Purple team"] = "Фиолетовые",
	["Map: %s"] = "Карта: %s",
	["Random"] = "Случайная",
	["Random map"] = "Случайная карта",
	["No map everyone has"] = "Нет карты, которая есть у всех",
	["Normal health"] = "Обычное здоровье",
	["Double health"] = "Двойное здоровье",
	["Triple health"] = "Тройное здоровье",
	["1.5x health"] = "Здоровье x1,5",
	["2.5x health"] = "Здоровье x2,5",
	["first to %d"] = "побед для матча: %d",
	["Back to lobby"] = "В лобби",
	["fog of war"] = "туман войны",
	["ricochet party"] = "рикошеты",
	["player outlines"] = "контуры игроков",
	["%s    dealt %d    taken %d    wins %d"] = "%s    нанесено %d    получено %d    побед %d",
	["Wins %d/%d"] = "Победы %d/%d",
	["NEW LOADOUT"] = "НОВОЕ СНАРЯЖЕНИЕ",
	["LOADOUT"] = "СНАРЯЖЕНИЕ",
	["Primary"] = "Основное",
	["Secondary"] = "Дополнительное",
	["Equipment"] = "Экипировка",
	["Armor"] = "Броня",
	["DAMAGE TAKEN"] = "ПОЛУЧЕННЫЙ УРОН",
	["DAMAGE DONE"] = "НАНЕСЁННЫЙ УРОН",
	["LAST LIFE: DAMAGE TAKEN"] = "ПРОШЛАЯ ЖИЗНЬ: ПОЛУЧЕННЫЙ УРОН",
	["None"] = "Нет",
	["+%d more"] = "ещё %d",
	["Melee"] = "Ближний бой",
	["Fire"] = "Огонь",
	["Zone"] = "Зона",
	["Knockback"] = "Отбрасывание",
	["Kickback"] = "Отдача",
	["Your bullets knock players back twice as far."] = "Твои пули отбрасывают игроков вдвое дальше.",
	["Roguelike"] = "Рогалик",
	["ROGUELIKE"] = "РОГАЛИК",
	["Everyone has the Rogue. Pick a card each game,"] = "У всех «Роуг». Выбирай карту в начале игры",
	["and after every round you don't win. First to %d wins."] = "и после каждого раунда без победы. Нужно побед: %d.",
	["PICK A CARD"] = "ВЫБЕРИ КАРТУ",
	["New game: everyone starts with one card"] = "Новая игра: каждый берёт по карте",
	["You lost the round: take one card"] = "Раунд проигран: возьми карту",
	["Your cards: %s"] = "Твои карты: %s",
	["No cards yet"] = "Карт пока нет",
	["Click a card (or press 1, 2, 3, 4)"] = "Нажми на карту (или 1, 2, 3, 4)",
	["Click a card (or press 1, 2, 3, 4, 5)"] = "Нажми на карту (или 1, 2, 3, 4, 5)",
	["OWNED x%d"] = "ЕСТЬ x%d",
	["PICKED"] = "ВЫБРАНО",
	["Hover a card to see what it does"] = "Наведи на карту, чтобы узнать эффект",
	["Stacked x%d"] = "Сложено x%d",
	["BODY"] = "ТЕЛО",
	["Full Auto"] = "Автоогонь",
	["The Rogue gets a full-auto mode (fire mode key). +65% fire rate, +5 in the mag, 62% damage, 50% less accurate."] = "У «Роуга» появляется автоматический режим (клавиша режима огня). +65% скорострельности, +5 в магазине, 62% урона, точность на 50% ниже.",
	["Heavy Rounds"] = "Тяжёлые патроны",
	["+40% damage, -30% fire rate, -20% bullet speed."] = "+40% урона, -30% скорострельности, -20% скорости пули.",
	["Light Rounds"] = "Лёгкие патроны",
	["-25% damage, +40% bullet speed, +25% fire rate."] = "-25% урона, +40% скорости пули, +25% скорострельности.",
	["Last Stand"] = "Последний рубеж",
	["Below 30% health you take 50% less damage."] = "Ниже 30% здоровья получаешь на 50% меньше урона.",
	["NO SCOPE"] = "БЕЗ ПРИЦЕЛА",
	["Regeneration"] = "Регенерация",
	["Regen 1% of your max health a second (at most 3 health) when standing still and not taking damage for 1 second."] = "Восстанавливает 1% макс. здоровья в секунду (не больше 3), если стоишь на месте и 1 секунду не получал урона.",
	["Last Breath"] = "Последний вздох",
	["Thief Hands"] = "Ловкие руки",
	["Right click blocks."] = "Правая кнопка мыши: блок.",
	["Bullets you block go into your mag, and can overfill it. +0.25 s block cooldown."] = "Отбитые пули идут в магазин и могут его переполнить. +0,25 с к перезарядке блока.",
	["Blocking launches you forward. Ramming someone hits them for up to 30 by your speed. Ends in a second block. +0.25 s block cooldown."] = "Блок бросает тебя вперёд. Таран наносит до 30 урона в зависимости от скорости. В конце рывка второй блок. +0,25 с к перезарядке блока.",
	["Blocking teleports you 3 m forward, through walls. -30% block cooldown, +25% health."] = "Блок телепортирует тебя на 3 м вперёд, сквозь стены. -30% к перезарядке блока, +25% здоровья.",
	["Blocking pulls everyone near you in and slows them, then your other block cards play. +50% health, +0.25 s block cooldown."] = "Блок притягивает всех рядом и замедляет их, затем срабатывают остальные карты блока. +50% здоровья, +0,25 с к перезарядке блока.",
	["Blocking blasts everyone near you away and slows them. Slamming into a wall hurts. +50% health, +0.25 s block cooldown."] = "Блок отбрасывает всех рядом и замедляет их. Удар о стену ранит. +50% здоровья, +0,25 с к перезарядке блока.",
	["Frost Slam"] = "Ледяной удар",
	["Blocking slows everyone near you 50%, fading over 4 s. +30% health, +0.25 s block cooldown."] = "Блок замедляет всех рядом на 50%, спадает за 4 с. +30% здоровья, +0,25 с к перезарядке блока.",
	["Every block triggers another block 0.2 s later. +30% health, +0.25 s block cooldown."] = "Каждый блок вызывает ещё один через 0,2 с. +30% здоровья, +0,25 с к перезарядке блока.",
	["Leech"] = "Пиявка",
	["Blocking a bullet heals you 30% of its damage. +30% health, +0.25 s block cooldown."] = "Отбитая пуля лечит 30% её урона. +30% здоровья, +0,25 с к перезарядке блока.",
	["Empower"] = "Усиление",
	["Blocking makes the fastest bullet of your next shot do +50% damage and fly 50% faster. Where it first hits, your block cards go off. +0.25 s block cooldown."] = "Блок усиливает самую быструю пулю следующего выстрела: +50% урона и на 50% быстрее. Там, где она впервые попадёт, срабатывают карты блока. +0,25 с к перезарядке блока.",
	["Cold Bullets"] = "Ледяные пули",
	["Hits slow the target 0.5% per point of the bullet's damage (25% a plain bullet), adding up to 90% at most. Fades over 4 s. Reloading takes 0.25 s longer."] = "Попадания замедляют цель на 0,5% за единицу урона пули (25% у обычной), в сумме максимум до 90%. Спадает за 4 с. Перезарядка дольше на 0,25 с.",
	["Lunge"] = "Выпад",
	["Blink Strike"] = "Рывок-телепорт",
	["Implode"] = "Имплозия",
	["Explode"] = "Взрыв",
	["Echo"] = "Эхо",
	["Photosynthesis"] = "Фотосинтез",
	["In the light, heal up to 4% of your max health a second (at most 12 health) after 2 s without damage. Nothing in the dark."] = "На свету лечит до 4% макс. здоровья в секунду (не больше 12) после 2 с без урона. В темноте ничего.",
	["DRILL"] = "БУР",
	["Bullets slowly drill through walls. No ricochets."] = "Пули медленно пробивают стены. Без рикошетов.",
	["Bullets slowly drill through walls about 1.5 walls thick (each card adds as much). They know before going in: the sparks die down just before one breaks out, too thick and it stops inside. No ricochets. Quickshot drills faster and deeper."] = "Пули медленно пробивают стены толщиной около 1,5 стены (каждая карта добавляет столько же). Ещё до входа ясно: искры стихают прямо перед тем, как пуля выйдет; слишком толстая стена — пуля застрянет внутри. Без рикошетов. Быстрый выстрел сверлит быстрее и глубже.",
	["When you die, stay alive for 2 more seconds."] = "После смертельного удара живёшь ещё 2 секунды.",
	["Glitched Body"] = "Глючное тело",
	["Glitched Gun"] = "Глючный ствол",
	["Glitched Block"] = "Глючный блок",
	["Every round: 3 random rolls of health, speed and size (size no longer follows health), mostly good. Glitchy: your controls misbehave now and then."] = "Каждый раунд: 3 случайных броска здоровья, скорости и размера (размер больше не зависит от здоровья), в основном удачных. Глючит: управление иногда сбоит.",
	["Every round: 3 random rolls of mag size, fire rate, bullet speed, damage and reload time, mostly good. Glitchy: your controls misbehave now and then."] = "Каждый раунд: 3 случайных броска магазина, скорострельности, скорости пули, урона и времени перезарядки, в основном удачных. Глючит: управление иногда сбоит.",
	["Every round: random rolls of block window, block cooldown and a chance to block twice, mostly good. Glitchy: your controls misbehave now and then."] = "Каждый раунд: случайные броски окна блока, перезарядки блока и шанса на двойной блок, в основном удачных. Глючит: управление иногда сбоит.",
	["Like: %s"] = "Например: %s",
	["This round: %s"] = "В этом раунде: %s",
	["%d%% glitchy."] = "Глючность %d%%.",
	["health"] = "здоровья",
	["speed"] = "скорости",
	["size"] = "размера",
	["in the mag"] = "в магазине",
	["fire rate"] = "скорострельности",
	["bullet speed"] = "скорости пули",
	["damage"] = "урона",
	["reload time"] = "времени перезарядки",
	["block window"] = "окна блока",
	["block cooldown"] = "перезарядки блока",
	["chance to block twice"] = "шанс двойного блока",
	["RARE"] = "РЕДКАЯ",
	["LEGENDARY"] = "ЛЕГЕНДАРНАЯ",
	["%d-round burst"] = "Очередь по %d",
	["Swift"] = "Шустрый",
	["Move 20% faster."] = "Двигаешься на 20% быстрее.",
	["Homing"] = "Самонаведение",
	["Bullets curve toward anyone in a 30 degree cone ahead of them, you too. Bullets 50% slower."] = "Пули доворачивают к любому в конусе 30 градусов перед ними, и к тебе тоже. Пули на 50% медленнее.",
	["Smart Bounce"] = "Умный рикошет",
	["+1 ricochet. A bounce waits 0.4 s, then flies at the visible enemy nearest its path."] = "+1 рикошет. Отскок ждёт 0,4 с и летит в видимого врага ближе всего к пути.",
	["Shotgun"] = "Дробовик",
	["75% more bullets per shot (rounded up), 40% less damage each. Much less accurate."] = "На 75% больше пуль за выстрел (с округлением вверх), у каждой на 40% меньше урона. Гораздо менее точно.",
	["Barrage"] = "Шквал",
	["4x the bullets per shot, 72% less damage each. Less accurate."] = "В 4 раза больше пуль за выстрел, у каждой на 72% меньше урона. Менее точно.",
	["Burst"] = "Очередь",
	["Adds a burst mode: +2 rounds per burst, +1 in the mag. Bursts fire twice as fast."] = "Добавляет режим очереди: +2 патрона в очереди, +1 в магазине. Очередь стреляет вдвое быстрее.",
	["Marksman"] = "Стрелок",
	["Half the fire rate. Three times as accurate."] = "Вдвое ниже скорострельность. Втрое выше точность.",
	["Precision"] = "Точность",
	["50% more accurate. +15% bullet speed."] = "Точность +50%. +15% скорости пули.",
	["Three times less accurate. Twice the damage."] = "Втрое меньше точность. Вдвое больше урона.",
	["+35% health. Reloading takes 25% longer."] = "+35% здоровья. Перезарядка на 25% дольше.",
	["GUN"] = "ОРУЖИЕ",
	["FIGHT"] = "БОЙ",
	["CARDS"] = "КАРТЫ",
	["Huge"] = "Громила",
	["+120% health, reloading takes 25% longer. You grow with it, and 10% more on top. Too big for a doorway: you squeeze through, slower the tighter it is (10-70% speed)."] = "+120% здоровья, перезарядка на 25% дольше. Ты растёшь вместе с ним, и ещё на 10% сверху. Если не влезаешь в проём, протискиваешься: чем теснее, тем медленнее (10-70% скорости).",
	["Tactical Reload"] = "Тактическая перезарядка",
	["Take 60% less damage while reloading."] = "На 60% меньше урона во время перезарядки.",
	["Press R?"] = "Жми R?",
	["+5 bullets per magazine."] = "+5 патронов в магазине.",
	["Phoenix"] = "Феникс",
	["-50% health. Once per round you revive where you died, with a free block that also resets its cooldown."] = "-50% здоровья. Раз за раунд возрождаешься там, где умер, с бесплатным блоком, который также сбрасывает его перезарядку.",
	["Quickshot"] = "Быстрый выстрел",
	["+80% bullet speed."] = "+80% скорости пули.",
	["Ricochet"] = "Рикошет",
	["+3 ricochets. Bullets always bounce off walls, 30% slower and 25% less damage per bounce."] = "+3 рикошета. Пули всегда отскакивают от стен, каждый отскок на 30% медленнее и на 25% слабее.",
	["Sneaky"] = "Скрытный",
	["While prone you are see-through."] = "Лёжа ты полупрозрачен.",
	["Glass Cannon"] = "Стеклянная пушка",
	["+60% damage, -40% health."] = "+60% урона, -40% здоровья.",
	["Fast Hands"] = "Быстрые руки",
	["Reload 50% faster."] = "Перезарядка на 50% быстрее.",
	["Lifesteal"] = "Вампиризм",
	["Heal 30% of the damage you deal."] = "Лечит 30% нанесённого урона.",
	["Defender"] = "Защитник",
	["Get Over Here"] = "Иди сюда",
	["Your bullets pull players toward you instead of pushing them, +50% knockback. A second card flips it back to a push, +50% again."] = "Твои пули притягивают игроков к тебе, а не отталкивают, +50% к отбрасыванию. Вторая карта снова делает толчок, ещё +50%.",
	["Lights Out"] = "Отключка",
	["Going prone turns off 80% of the lights one by one, spreading out from you, until you stand up or die. Dying or Fake Corpse turns off 5 nearby lights for good."] = "Когда ложишься, 80% ламп гаснут одна за другой, начиная рядом с тобой, пока не встанешь или не умрёшь. Смерть или ложный труп гасят 5 ближайших ламп до конца раунда.",
	["Body Swap"] = "Обмен телами",
	["The first shot of every mag swaps you with whoever it hits, and still does its damage. Every bullet of that shot swaps. Miss and that's your swap gone."] = "Первый выстрел каждого магазина меняет тебя местами с тем, в кого попал, и всё равно наносит урон. Меняет каждая пуля этого выстрела. Промах: обмен потерян.",
	["Top Loader"] = "Поштучная зарядка",
	["Reload one bullet at a time, each one (mag size / 2) times faster than a full reload. Shooting stops it."] = "Заряжаешь по одной пуле, каждую в (размер магазина / 2) раз быстрее полной перезарядки. Выстрел прерывает.",
	["Zone Magnet"] = "Магнит зоны",
	["While the zone closes it drifts slowly toward you. Everyone with this card pulls on it."] = "Пока зона сжимается, она медленно смещается к тебе. Тянет каждый, у кого есть эта карта.",
	["Fake Corpse"] = "Ложный труп",
	["Dropping below 50% health leaves a corpse of you, jumps you away from it and drops you prone, nearly invisible and immune for 0.5 s. You fade back in over 5 s, or at once by standing up. Your health bar reads empty to others for 2 s. Once a round per card. Extra cards: +0.25 s immune, 30 units farther."] = "При падении ниже 50% здоровья оставляет твой труп, отбрасывает тебя от него и кладёт на землю: почти невидим и неуязвим 0,5 с. Проявляешься за 5 с или сразу, если встанешь. Для других твоя полоска здоровья пуста 2 с. Раз за раунд на карту. Доп. карты: +0,25 с неуязвимости, на 30 единиц дальше.",
	["Dolphin Dive"] = "Рыбка",
	--@iv2 start
	["IV 3 Prone"] = "IV 3: лёжа",
	["Shoot while lying prone, once you're fully down (not while getting down or up). While prone: half the accuracy, half the fire rate, reloads take twice as long."] = "Стреляй лёжа, когда уже полностью лёг (не пока ложишься или встаёшь). Лёжа: вдвое ниже точность, вдвое ниже скорострельность, перезарядка вдвое дольше.",
	--@iv2 end
	--@iv3 start
	["Prone shooting"] = "Стрельба лёжа",
	["Shoot while lying prone, once you're fully down (not while getting down or up)."] = "Стреляй лёжа, когда уже полностью лёг (не пока ложишься или встаёшь).",
	--@iv3 end
	["Going prone while sprinting dives you forward as far as a Lunge, without hitting anyone."] = "Если лечь на бегу, нырнёшь вперёд на расстояние выпада, никого не задевая.",
	["Spray and Pray"] = "Пали и молись",
	["Adds a full-auto mode. Twice the bullets, half the damage each, 50% more fire rate, 30% less accurate, 30% slower bullets."] = "Добавляет автоматический режим. Вдвое больше пуль, вдвое меньше урона каждой, +50% скорострельности, точность на 30% ниже, пули на 30% медленнее.",
	["Mole"] = "Крот",
	["While prone, push into a wall to crawl into it. Go anywhere up to 4 walls from open floor, out into whatever is on the other side (outlined while prone). A bit faster than crawling, you can't stand up inside. Each extra card doubles the speed."] = "Лёжа упрись в стену, чтобы заползти в неё. Ползи куда угодно не дальше 4 стен от открытого пола и выходи с другой стороны (контур виден лёжа). Чуть быстрее обычного ползания, встать внутри нельзя. Каждая новая карта удваивает скорость.",
	["Titan"] = "Титан",
	["+300% health. You lose 1% of your max health a second (at most 3 health)."] = "+300% здоровья. Теряешь 1% макс. здоровья в секунду (не больше 3).",
	["Bomb"] = "Бомба",
	["Block Reload"] = "Блок-перезарядка",
	["Blocking reloads your gun at once. +0.25 s block cooldown."] = "Блок мгновенно перезаряжает оружие. +0,25 с к перезарядке блока.",
	["Healing Field"] = "Лечебное поле",
	["Blocking leaves a field that heals anyone in it 50% of their max health (at most 150) after 10 s, enemies too. +30% health, +0.25 s block cooldown."] = "Блок оставляет поле, которое через 10 с лечит всех внутри на 50% макс. здоровья (не больше 150), включая врагов. +30% здоровья, +0,25 с к перезарядке блока.",
	["Radar Shot"] = "Радарный выстрел",
	["0.2 s after a block, a free shot at the closest enemy you can see within 6 m. With Burst cards a whole free burst at 70% damage, in any mode. +30% health, +0.25 s block cooldown."] = "Через 0,2 с после блока бесплатный выстрел по ближайшему видимому врагу в пределах 6 м. С картами очереди целая бесплатная очередь с 70% урона в любом режиме. +30% здоровья, +0,25 с к перезарядке блока.",
	["Timed Detonation"] = "Детонация",
	["Bullets leave a bomb on every wall they hit (a drill: going in) and where they end. Its damage and range follow the bullet's damage, you get hurt too. -40% damage, reloading takes 0.25 s longer."] = "Пули оставляют бомбу на каждой задетой стене (бур: при входе) и там, где падают. Её урон и радиус зависят от урона пули, задевает и тебя. -40% урона, перезарядка дольше на 0,25 с.",
	["Grow"] = "Рост",
	["Bullets deal more damage and get bigger the farther they fly (x1.25 at 5 m, x1.55 at 10 m, x2.4 at 20 m). Reloading takes 0.25 s longer."] = "Чем дальше летит пуля, тем больше она и её урон (x1,25 на 5 м, x1,55 на 10 м, x2,4 на 20 м). Перезарядка дольше на 0,25 с.",
	["Brawler"] = "Драчун",
	["3x health for 3 s after taking damage. Extra cards: +1.5x and +1.5 s."] = "x3 здоровья на 3 с после получения урона. Доп. карты: +1,5x и +1,5 с.",
	["-30% block cooldown. +30% health."] = "-30% к перезарядке блока. +30% здоровья.",
}

local function isRussian()
	local tr = (G and G.translation) or translation

	return tr ~= nil and tr.currentLanguage == "ru"
end

local function T(text, ...)
	text = tostring(text)

	local t = isRussian() and RU[text] or text

	if select("#", ...) > 0 then
		return t:format(...)
	end

	return t
end

-- True only while a PVP-menu match is live (or a joiner has the host's spawn assignment for that map).
function pvp.active()
	return pvp.match == true
end

-- Ray from (ox, oy) through (ax, ay), forward only. True when (px, py) is within `body` of that ray.
function pvp.rayHit(ox, oy, ax, ay, px, py, body)
	local dx, dy = ax - ox, ay - oy
	local len = math.sqrt(dx * dx + dy * dy)

	if len < 1 then
		return (px - ox) ^ 2 + (py - oy) ^ 2 <= body * body
	end

	dx, dy = dx / len, dy / len

	local t = (px - ox) * dx + (py - oy) * dy

	if t < 0 then
		return false
	end

	local cx, cy = ox + dx * t, oy + dy * t

	return (px - cx) ^ 2 + (py - cy) ^ 2 <= body * body
end

-- Indexes into spots. `sees(a, b)` means those two points can see each other.
-- `rnd()` in [0, 1) picks the first spot. When every remaining spot is visible to someone already
-- placed, the farthest one is used anyway so the match still starts.
function pvp.pick(spots, count, sees, rnd)
	local n = #spots

	if n == 0 or count <= 0 then
		return {}
	end

	count = math.min(count, n)
	rnd = rnd or math.random

	local used, chosen = {}, {}

	local function free()
		local list = {}

		for i = 1, n do
			if not used[i] then
				list[#list + 1] = i
			end
		end

		return list
	end

	local function hidden(i)
		for _, j in ipairs(chosen) do
			if sees(spots[i], spots[j]) then
				return false
			end
		end

		return true
	end

	-- One of the 3 farthest from the spots already taken: always the farthest gave the same set every round.
	local function farthest(pool)
		if #chosen == 0 then
			return pool[math.max(1, math.ceil(rnd() * #pool))]
		end

		local ranked = {}

		for _, i in ipairs(pool) do
			local d = math.huge

			for _, j in ipairs(chosen) do
				d = math.min(d, (spots[i].x - spots[j].x) ^ 2 + (spots[i].y - spots[j].y) ^ 2)
			end

			ranked[#ranked + 1] = { i = i, d = d }
		end

		table.sort(ranked, function(a, b)
			return a.d > b.d
		end)

		local top = math.min(3, #ranked)

		return ranked[math.max(1, math.ceil(rnd() * top))].i
	end

	local first = farthest(free())

	used[first] = true
	chosen[1] = first

	while #chosen < count do
		local pool = {}

		for _, i in ipairs(free()) do
			if hidden(i) then
				pool[#pool + 1] = i
			end
		end

		if #pool == 0 then
			pool = free()
		end

		local i = farthest(pool)

		used[i] = true
		chosen[#chosen + 1] = i
	end

	return chosen
end

assert(pvp.rayHit(0, 0, 100, 0, 50, 10, 22))
assert(not pvp.rayHit(0, 0, 100, 0, 50, 40, 22))
assert(not pvp.rayHit(0, 0, 100, 0, -10, 0, 22))
assert(math.abs(100 * CHIP - 15) < 1e-9)

do
	local spots = { { x = 0, y = 0 }, { x = 10, y = 0 }, { x = 0, y = 100 }, { x = 10, y = 100 } }
	local function sameRow(a, b)
		return math.abs(a.y - b.y) < 1
	end
	local got = pvp.pick(spots, 2, sameRow, function()
		return 0
	end)

	assert(#got == 2)
	assert(spots[got[1]].y ~= spots[got[2]].y)
	assert(#pvp.pick(spots, 2, function()
		return true
	end, function()
		return 0
	end) == 2)
end

local function coop()
	local c = G and G.COOP

	if c and c.net and c.net.session and c.players and c.players.api then
		return c
	end
end

local function now()
	return G.love.timer.getTime()
end

-- The co-op mod's screen layout (coop/layout.lua: zones that keep clear of the game's HUD); nil with a co-op too
-- old to have it, and then nothing of ours is drawn on screen.
local function layoutOf()
	local c = coop()

	return c and c.layout
end

local function each(list, fn)
	if not list then
		return
	end

	if #list > 0 then
		for i = 1, #list do
			fn(list[i])
		end
	else
		for _, o in pairs(list) do
			fn(o)
		end
	end
end

function pvp.sample(t)
	local best, bestD

	for _, s in ipairs(pvp.hist) do
		local d = math.abs(s.t - t)

		if not bestD or d < bestD then
			best, bestD = s, d
		end
	end

	if best then
		return best.x, best.y
	end
end

-- True when a wall sits between the two points, short of the body at the end.
function pvp.wallBetween(x1, y1, x2, y2)
	local c = coop()
	local p = c and c.players[1]

	if not (p and p.physics) or (c.net.own and c.net.own.loading and c.net.own.loading()) then
		return false
	end

	local dist = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)

	if dist < 1 then
		return false
	end

	local WALL = world.PHYS_CATEGORIES and world.PHYS_CATEGORIES.WALL
	local band = (bit or G.bit) and (bit or G.bit).band
	local best = 1

	p.physics:rayCast(x1, y1, x2, y2, function(fixture, x, y, xn, yn, fraction)
		if fixture:isSensor() then
			return 1
		end

		local ud = fixture:getUserData()
		local isWall = false

		if ud then
			isWall = ud.WALL and true or false
		elseif WALL and band then
			isWall = band(fixture:getFilterData(), WALL) ~= 0
		end

		if isWall and fraction < best then
			best = fraction

			return fraction
		end

		return 1
	end)

	return best * dist < dist - BODY
end

-- The victim's check. True = full damage. No shot geometry (an old co-op build): full damage.
function pvp.agree(msg)
	local ox, oy = tonumber(msg.ox), tonumber(msg.oy)

	if not ox or not oy then
		return true
	end

	local c = coop()
	local lead = math.min(LEAD_MAX, ((c and c.net.transport.rtt and c.net.transport.rtt()) or 0) / 2000 + 1 / 30)
	local x, y = pvp.sample(now() - lead)

	if not x then
		return true
	end

	-- Where the shooter saw this player when the bullet landed. Was this player near there at some moment the
	-- shooter could have been seeing (up to a round trip plus the puppet delay ago)? The old check drew a line
	-- through the shooter's mouse: bullet spread missed that line and ~2/3 of all damage was cut (2026-10-22).
	local hx, hy = tonumber(msg.hx), tonumber(msg.hy)

	if hx and hy then
		local back = math.min(LEAD_MAX, ((c and c.net.transport.rtt and c.net.transport.rtt()) or 0) / 1000 + 0.2)
		local t0 = now() - back
		local near

		for _, s in ipairs(pvp.hist) do
			if s.t >= t0 and (s.x - hx) ^ 2 + (s.y - hy) ^ 2 <= (HIT_SLACK + BODY) ^ 2 then
				near = s

				break
			end
		end

		-- Near where the shooter saw it: full damage. The shooter's bullet already hit this player's copy on its
		-- screen, walls included. A wall re-check here cut ~half of all hits to CHIP with the victim exactly where the
		-- shooter saw it (point blank too): the shooter saw a kill, the victim lived on and shot back ("ghost kill",
		-- 2026-10-26 playtest logs: 53 of 98 and 37 of 92 hits partial, nearly all "nearest 0").
		return near ~= nil
	end

	local ax, ay = tonumber(msg.ax), tonumber(msg.ay)
	local hit

	if ax and ay then
		hit = pvp.rayHit(ox, oy, ax, ay, x, y, BODY)
	else
		local rd = tonumber(msg.rd) or 48

		hit = (x - ox) ^ 2 + (y - oy) ^ 2 <= (rd + BODY) ^ 2
	end

	if not hit then
		return false
	end

	local ok, blocked = pcall(pvp.wallBetween, ox, oy, x, y)

	return not (ok and blocked)
end

function pvp.note(by, vic, amt)
	if not (by and vic and amt) then
		return
	end

	local k = tostring(by) .. ":" .. tostring(vic)

	pvp.ledger[k] = (pvp.ledger[k] or 0) + amt
end

-- Every hit this round that cost health, as the victim's screen applied it (pdmg): the damage report.
pvp.hits = {}

-- full: the hit's whole damage, past what the bar had left (overkill), for the damage number.
function pvp.addHit(by, vic, amt, w, full)
	amt = tonumber(amt)

	if vic and amt and amt > 0 and #pvp.hits < 2000 then
		pvp.hits[#pvp.hits + 1] = { by = by, vic = vic, amt = amt, w = w }
	end

	-- Once per hit on every screen (the victim's own, the rest through pdmg): the mode's hook (Roguelike's Lifesteal).
	if vic and amt and amt > 0 and pvp.modeDef().onHit then
		pvp.modeDef().onHit(by, vic, amt, w, tonumber(full))
	end
end

-- The weapon behind a hit, as an id (weapons.registeredByID) or "melee" / "fire" / "zone". The source object comes
-- first: a grenade, mine, knife or fire lands after the thrower switched to a gun, so the held gun named the wrong
-- weapon. A bullet passes its gun; shrapnel has none (pvp.bullet is the bullet being applied).
local SRC_WEAPON = {
	frag_grenade = "frag", shrapnel = "frag", flashbang_thrown = "flashbang", gas_grenade_thrown = "gas_grenade",
	gas_spreading = "gas_grenade", molotov_thrown = "molotov", motion_sensor_mine = "motion_sensor_mine",
	throwing_knife = "throwing_knife", tazer_mine = "tazermine", flare_projectile = "flare_gun",
}
pvp.fireWid = {} -- fire root key (co-op's coopFire: x * 100000 + y) -> weapon id that lit it

local function weaponId(o)
	if type(o) == "table" and o.getID and weapons and weapons.registeredByID then
		local ok, id = pcall(o.getID, o)

		return ok and type(id) == "string" and weapons.registeredByID[id] and id or nil
	end
end

function pvp.weaponOf(attacker, src, kind)
	if pvp.zoneHit then
		return "zone"
	end

	local DT = actor and actor.DAMAGE_TYPE or {}

	if type(src) == "table" then
		local cls = src.class

		if cls == "fire_spreading" then
			local root = src.rootSpread or src

			return root.pvpWid or pvp.fireWid[root.coopFire] or "fire"
		end

		if SRC_WEAPON[cls] then
			return SRC_WEAPON[cls]
		end

		local id = weaponId(src)

		if id then
			return id
		end
	end

	local b = pvp.bullet

	if type(b) == "table" and SRC_WEAPON[b.class] then
		-- A shard carries the weapon of the blast that threw it (pvp.blastWid): a mine's shards are shrapnel too.
		return b.pvpWid or SRC_WEAPON[b.class]
	end

	if kind == DT.FIRE then
		return "fire"
	end

	if kind == DT.MELEE and src == nil then
		return "melee"
	end

	return weaponId(type(attacker) == "table" and attacker.weapon) or (type(b) == "table" and weaponId(b.weapon)) or nil
end

local PSEUDO_WEAPON = { melee = "Melee", fire = "Fire", zone = "Zone", knockback = "Knockback", bomb = "Bomb" }

function pvp.weaponName(w)
	if PSEUDO_WEAPON[w] then
		return T(PSEUDO_WEAPON[w])
	end

	local wc = type(w) == "string" and weapons and weapons.registeredByID[w]

	if not wc then
		return nil
	end

	local ok, name = pcall(wc.getName, wc)

	return ok and type(name) == "string" and name or type(wc.name) == "string" and wc.name or w
end

-- Thrown knives (victim side, applied to the hit's damage). The game's knife skips armor: throwing_knife.onCollide
-- calls takeDamage with 30-90 by speed, while bullets and blasts go through playerActor.modulateArmorDamage. So it
-- never killed a 105 hp player and plate did nothing. PVP rule: the knife kills outright unless the vest can take
-- it, i.e. no armor, or armor with no more health left than the knife's damage (nearly broken). A vest that can
-- take it goes through the game's own armor math as a zero-penetration hit: kevlar lets 67% through, plate 50%,
-- plate+kevlar 46%, and the vest wears by the full damage (plate breaks on the 3rd knife, kevlar on the 5th).
local KNIFE_KILL = 1000

function pvp.knifeDamage(p, dmg)
	local a = p and p.armor

	if not a or (a.health or 0) <= dmg then
		return KNIFE_KILL
	end

	local ok, out = pcall(p.modulateArmorDamage, p, dmg, 0)

	return ok and tonumber(out) or dmg
end

assert(pvp.knifeDamage({}, 90) == KNIFE_KILL)
assert(pvp.knifeDamage({ armor = { health = 60 } }, 90) == KNIFE_KILL)
assert(pvp.knifeDamage({ armor = { health = 250 }, modulateArmorDamage = function(_, d) return d / 2 end }, 90) == 45)

local function mapId()
	local w = game.worldObject

	return w and w.getMapID and w:getMapID() or nil
end

local function classList(class)
	local cid = objects.getClassID and objects.getClassID(class)
	local w = game.worldObject

	return cid and w and w.getObjectsByClass and w:getObjectsByClass(cid) or nil
end

local function point(o)
	if not o then
		return nil
	end

	local x, y = o.x, o.y

	if o.getCenter then
		local ok, a, b = pcall(o.getCenter, o)

		if ok and a then
			x, y = a, b
		end
	end

	if x and y then
		return { x = x, y = y }
	end
end

local function near(list, x, y, r)
	for _, s in ipairs(list) do
		if (s.x - x) ^ 2 + (s.y - y) ^ 2 < r * r then
			return true
		end
	end
end

function pvp.editorSpots()
	local out = {}

	for i = 1, SPAWNS do
		each(classList("player_spawn_" .. i), function(o)
			local s = point(o)

			if s then
				s.n = i
				out[#out + 1] = s
			end
		end)
	end

	return out
end

function pvp.npcSpots()
	local skip = {}

	each(classList("player_spawn"), function(o)
		local s = point(o)

		if s then
			skip[#skip + 1] = s
		end
	end)

	local w = game.worldObject
	local out = {}

	-- Chairs and camera desks: a goon that hasn't sat down yet still stands right next to its seat.
	for _, o in ipairs(w and w.objects or {}) do
		if o.getSitAnimation or o.NPC_INTERACT then
			local s = point(o)

			if s then
				skip[#skip + 1] = s
			end
		end
	end

	for _, n in ipairs(w and w.getNPCs and w:getNPCs() or {}) do
		local s = point(n)
		-- A goon sitting at a desk (or the camera monitor) sits inside the furniture: a player put there is stuck.
		local st = tostring(n.state and n.state.id or "")
		local seated = st:find("sitting") or st:find("security_cameras")

		if s and not seated and not near(skip, s.x, s.y, 50) and not near(out, s.x, s.y, 20) then
			out[#out + 1] = s
		end
	end

	return out
end

-- Walls and furniture (desks, chairs, closets) have category bit 1; invisible walls are 64. Doors, lamps and
-- actors don't block: doors open.
local function solid(f)
	if f:isSensor() then
		return false
	end

	local ud = f:getUserData()

	if type(ud) == "table" and (ud.WALL or ud.class == "invisible_wall") then
		return true
	end

	local band = (bit or G.bit).band

	return band(f:getFilterData(), 1) ~= 0
end

local function rayBlocked(ph, x1, y1, x2, y2)
	if (x2 - x1) ^ 2 + (y2 - y1) ^ 2 < 1 then
		return false
	end

	local hit = false

	ph:rayCast(x1, y1, x2, y2, function(f)
		if solid(f) then
			hit = true

			return 0
		end

		return 1
	end)

	return hit
end

-- Room for a player's body at (x, y): no wall through it, not inside a piece of furniture.
local function roomAt(ph, x, y)
	local r = BODY

	if rayBlocked(ph, x - r, y, x + r, y) or rayBlocked(ph, x, y - r, x, y + r) then
		return false
	end

	local inside = false

	ph:queryBoundingBox(x - 1, y - 1, x + 1, y + 1, function(f)
		if solid(f) and f:testPoint(x, y) then
			inside = true

			return false
		end

		return true
	end)

	return not inside
end

-- Flood fill on a CELL grid from (x, y): true once a cell REACH away is reached. A desk corner or a closet
-- runs out of cells first.
function pvp.canLeave(ph, x, y)
	local seen = { [0] = { [0] = true } }
	local queue, head = { { 0, 0 } }, 1
	local steps = math.ceil(REACH / CELL)

	while queue[head] and head <= 1500 do
		local i, j = queue[head][1], queue[head][2]

		head = head + 1

		if i * i + j * j >= steps * steps then
			return true
		end

		for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
			local a, b = i + d[1], j + d[2]

			seen[a] = seen[a] or {}

			if not seen[a][b] then
				seen[a][b] = true

				local x1, y1 = x + i * CELL, y + j * CELL
				local x2, y2 = x + a * CELL, y + b * CELL

				if not rayBlocked(ph, x1, y1, x2, y2) and roomAt(ph, x2, y2) then
					queue[#queue + 1] = { a, b }
				end
			end
		end
	end

	return false
end

-- Host. Random points near each goon that the goon has a clear line to, with room to stand and a way out.
function pvp.walkSpots()
	local c = coop()
	local w = game.worldObject
	local ph = c and c.players[1] and c.players[1].physics

	if not (w and ph) then
		return {}
	end

	local seats, out = {}, {}

	for _, o in ipairs(w.objects or {}) do
		if o.getSitAnimation or o.NPC_INTERACT or o.class == "player_spawn" then
			local s = point(o)

			if s then
				seats[#seats + 1] = s
			end
		end
	end

	for _, n in ipairs(w.getNPCs and w:getNPCs() or {}) do
		local from = point(n)

		for _ = 1, from and TRIES or 0 do
			local a, d = math.random() * math.pi * 2, 48 + math.random() * 192
			local x, y = from.x + math.cos(a) * d, from.y + math.sin(a) * d

			if not near(seats, x, y, 50) and not near(out, x, y, 64) and not rayBlocked(ph, from.x, from.y, x, y)
				and roomAt(ph, x, y) and pvp.canLeave(ph, x, y) then
				out[#out + 1] = { x = x, y = y }
			end
		end
	end

	return out
end

-- The first round's spots, kept as plain points. Later rounds cannot ask the NPC list again:
-- those NPCs are already gone, and the empty list used to fall through to (0, 0).
function pvp.captureSpots()
	if pvp.pool and #pvp.pool > 0 then
		return pvp.pool
	end

	local spots = pvp.editorSpots()

	if #spots > 0 then
		spots.ordered = true
	else
		local ok, walk = pcall(pvp.walkSpots)

		spots = ok and #walk >= 2 and walk or pvp.npcSpots()

		if not ok then
			coop().log.info("pvp: walk spots failed " .. tostring(walk))
		end
	end

	if #spots > 0 then
		pvp.pool = spots
	end

	-- Flag candidates: walkable points around the goons (editor spawn spots alone are too few).
	if not pvp.flagPool then
		local ok, walk = pcall(pvp.walkSpots)

		pvp.flagPool = ok and #walk > 0 and walk or spots
	end

	return spots
end

-- Standing room at (x, y) with a clear line from `base` (the spot a second player shares) and a way out:
-- true/false, nil without a physics world (menu, self-test). A failed check counts as not free: an unchecked point
-- put teammates outside the map.
function pvp.spotFree(x, y, base)
	local c = coop()
	local ph = c and c.players[1] and c.players[1].physics

	if not ph then
		return nil
	end

	local ok, r = pcall(function()
		return roomAt(ph, x, y) and not rayBlocked(ph, base.x, base.y, x, y) and pvp.canLeave(ph, x, y)
	end)

	return ok and r and true or false
end

-- A second player's point at `base`: SHARE_OFFSET off it (then 2x, 3x) round 8 angles seeded by `round`, the first
-- with room to stand and a line from the spot (free), out of sight of the points other spots' players got (sees);
-- else the first free one; else the nearest free spot of the round's pool; else the spot itself. Never an unchecked
-- offset: that put teammates outside some maps.
local function shareSpot(base, round, others, free, sees)
	local best

	for d = 1, 3 do
		for j = 0, 7 do
			local a = round * 2.4 + j * math.pi / 4
			local p = { x = base.x + math.cos(a) * SHARE_OFFSET * d, y = base.y + math.sin(a) * SHARE_OFFSET * d }

			if free(p.x, p.y, base) ~= false then
				local hidden = true

				for _, o in ipairs(others) do
					if sees(p, o) then
						hidden = false

						break
					end
				end

				if hidden then
					return p
				end

				best = best or p
			end
		end
	end

	if best then
		return best
	end

	local near, nearD

	for _, q in ipairs(pvp.pool or {}) do
		local d = (q.x - base.x) ^ 2 + (q.y - base.y) ^ 2

		if d > 1 and d < 600 ^ 2 and (not nearD or d < nearD) and free(q.x, q.y, base) ~= false then
			near, nearD = q, d
		end
	end

	return near and { x = near.x, y = near.y } or { x = base.x, y = base.y }
end

-- Host only. One list sent to everyone, so each machine puts the same player on the same spot.
-- free / sees: pvp.spotFree and "no wall between" unless given (the self-test below).
function pvp.assign(spots, ids, free, sees)
	if not free and pvp.match and (pvp.tn or 0) >= 2 then
		return pvp.assignTeams(spots, ids)
	end

	local ordered = spots.ordered and #spots <= 4

	free = free or pvp.spotFree
	sees = sees or function(a, b)
		local ok, blocked = pcall(pvp.wallBetween, a.x, a.y, b.x, b.y)

		if not ok then
			return true
		end

		return not blocked
	end

	local idx = ordered and {} or pvp.pick(spots, #ids, sees, math.random)

	if ordered then
		for i = 1, math.min(#ids, #spots) do
			idx[i] = i
		end
	end

	-- Who goes where: the order that puts everyone farthest from their own spot last round (Tim: spawning in the
	-- same place two rounds in a row felt fixed). Up to 4 players every order is tried; more keep the drawn order.
	local last = pvp.lastSpawn or {}
	local order = {}

	for i = 1, #ids do
		order[i] = i
	end

	if #ids <= 4 then
		local best, bestScore

		local function score(perm)
			local sum = 0

			for i, n in ipairs(ids) do
				local s, l = spots[idx[perm[i]]], last[n]

				if s and l then
					sum = sum + math.min(math.sqrt((s.x - l.x) ^ 2 + (s.y - l.y) ^ 2), 2000)
				end
			end

			return sum + math.random() -- ties (first round) broken at random
		end

		local function permute(k)
			if k > #order then
				local sc = score(order)

				if not bestScore or sc > bestScore then
					best, bestScore = { unpack(order) }, sc
				end

				return
			end

			for i = k, #order do
				order[k], order[i] = order[i], order[k]
				permute(k + 1)
				order[k], order[i] = order[i], order[k]
			end
		end

		permute(1)
		order = best or order
	end

	local asg = {}
	local placed = {} -- shared points so far { x, y, b = spot index }: the next ones stay out of their sight

	pvp.lastSpawn = {}

	for i, n in ipairs(ids) do
		local b = idx[order[i]]
		local s = spots[b]

		-- More players than spots: double up on the drawn spots in turn, next to them (shareSpot).
		if not s and #idx > 0 then
			local k = order[i] - 1
			local others = {}

			b = idx[k % #idx + 1]

			-- Every other spot in use, and the shared points already placed at them.
			for _, j in ipairs(idx) do
				if j ~= b then
					others[#others + 1] = spots[j]
				end
			end

			for _, p in ipairs(placed) do
				if p.b ~= b then
					others[#others + 1] = p
				end
			end

			s = shareSpot(spots[b], math.floor(k / #idx), others, free, sees)
			placed[#placed + 1] = { x = s.x, y = s.y, b = b }
		elseif not s and spots[1] then
			local a = (i - 1) / math.max(1, #ids) * math.pi * 2

			s = { x = spots[1].x + math.cos(a) * 220, y = spots[1].y + math.sin(a) * 220 }
		end

		-- No spot at all: leave them on the map. Inventing (0, 0) put the next round outside the level
		-- once the NPCs those spots came from had been removed.
		if s and not (s.x == 0 and s.y == 0) then
			asg[#asg + 1] = { n = n, x = s.x, y = s.y }
			pvp.lastSpawn[n] = { x = s.x, y = s.y }
		end
	end

	return asg
end

-- Teams: one spot per team, drawn like a player's (team t plays "player" -t), and teammates round it the way players
-- sharing a spot stand, out of the other teams' sight where the map allows. free / sees: as pvp.assign (self-test).
function pvp.assignTeams(spots, ids, teamOf, free, sees)
	teamOf = teamOf or pvp.teamOf
	free = free or pvp.spotFree
	sees = sees or function(a, b)
		local ok, blocked = pcall(pvp.wallBetween, a.x, a.y, b.x, b.y)

		return not ok or not blocked
	end

	local byTeam, keys = {}, {}

	for _, n in ipairs(ids) do
		local t = teamOf(n) or 1

		if not byTeam[t] then
			byTeam[t] = {}
			keys[#keys + 1] = -t
		end

		table.insert(byTeam[t], n)
	end

	table.sort(keys)

	local bases = pvp.assign(spots, keys, free, sees)
	local asg = {}

	for _, b in ipairs(bases) do
		local enemies, mine = {}, {}

		for _, o in ipairs(bases) do
			if o ~= b then
				enemies[#enemies + 1] = o
			end
		end

		for i, n in ipairs(byTeam[-b.n] or {}) do
			local s = b

			if i > 1 then
				s = shareSpot(b, i - 2, enemies, function(x, y, base)
					for _, m in ipairs(mine) do
						if (m.x - x) ^ 2 + (m.y - y) ^ 2 < (SHARE_OFFSET * 0.75) ^ 2 then
							return false
						end
					end

					return free(x, y, base)
				end, sees)
			end

			mine[#mine + 1] = s
			asg[#asg + 1] = { n = n, x = s.x, y = s.y }
		end
	end

	return asg
end

-- Two editor spots, two players: the second round swaps them.
do
	local spots = { { x = 100, y = 100 }, { x = 1000, y = 100 }, ordered = true }
	local a = pvp.assign(spots, { 1, 2 })
	local b = pvp.assign(spots, { 1, 2 })

	assert(a[1].x ~= b[1].x and a[2].x ~= b[2].x)

	-- 8 players, 3 spots: everyone placed, nobody on the same point.
	local many = pvp.assign({ { x = 100, y = 100 }, { x = 1000, y = 100 }, { x = 100, y = 1000 }, ordered = true }, { 1, 2, 3, 4, 5, 6, 7, 8 })
	local seen = {}

	assert(#many == 8)

	for _, s in ipairs(many) do
		local key = math.floor(s.x) .. "," .. math.floor(s.y)

		assert(not seen[key])
		seen[key] = true
	end

	-- Shared points avoid walls: with everything west of a spot blocked, nobody lands west of their spot.
	local three = { { x = 100, y = 100 }, { x = 1000, y = 100 }, { x = 100, y = 1000 }, ordered = true }
	local walled = pvp.assign(three, { 1, 2, 3, 4, 5, 6, 7, 8 }, function(x, y, base)
		return x >= base.x
	end)

	for _, s in ipairs(walled) do
		local nearest = math.huge

		for _, b in ipairs(three) do
			nearest = math.min(nearest, math.abs(b.x - s.x) + math.abs(b.y - s.y))
		end

		assert(nearest <= 3 * SHARE_OFFSET * 1.5 and (s.x >= 100 - 0.01) and (s.x < 900 or s.x >= 1000 - 0.01))
	end

	-- And sight: points on the spots' row (y < 150) see each other, so the third player leaves the row.
	local row = pvp.assign({ { x = 100, y = 100 }, { x = 1000, y = 100 }, ordered = true }, { 1, 2, 3 }, function()
		return true
	end, function(a, b)
		return a.y < 150 and b.y < 150
	end)

	local off = 0

	for _, s in ipairs(row) do
		if s.y > 100.5 then
			off = off + 1
			assert(s.y >= 150, s.y)
		end
	end

	assert(#row == 3 and off == 1)

	-- Teams: 6 players on 2 teams, 4 spots. Each team on its own spot, teammates near it and apart from each other.
	local tspots = { { x = 100, y = 100 }, { x = 3000, y = 100 }, { x = 100, y = 3000 }, { x = 3000, y = 3000 }, ordered = true }
	local teamOf = function(n)
		return (n - 1) % 2 + 1
	end
	local tasg = pvp.assignTeams(tspots, { 1, 2, 3, 4, 5, 6 }, teamOf, function()
		return true
	end, function()
		return false
	end)
	local at = {}

	assert(#tasg == 6)

	for _, s in ipairs(tasg) do
		at[s.n] = s
	end

	for a = 1, 6 do
		for b = a + 1, 6 do
			local d = math.sqrt((at[a].x - at[b].x) ^ 2 + (at[a].y - at[b].y) ^ 2)

			if teamOf(a) == teamOf(b) then
				assert(d > 1 and d <= 3 * SHARE_OFFSET * 2 + 1, d)
			else
				assert(d > 1000, d)
			end
		end
	end

	pvp.lastSpawn = nil
end

local function rosterIds()
	local c = coop()
	local ids = {}

	if c.net.session.roster then
		for n in pairs(c.net.session.roster) do
			ids[#ids + 1] = n
		end
	end

	table.sort(ids)

	if #ids == 0 then
		ids[1] = c.net.session.myId()
	end

	return ids
end

-- items: also remove loose items (round start only: a gun a player drops mid-round stays).
-- keepDrops: not a dead player's gun and ammo box (co-op tags them coopDeath), even in the first STRIP_FOR s.
function pvp.strip(items, keepDrops)
	local c = coop()
	local w = game.worldObject

	if not w then
		return
	end

	local gone = {}

	for _, o in ipairs(w.objects or {}) do
		if DOOR[o.class] and o.setLocked then
			pcall(o.setLocked, o, false)

			-- keycard_door ignores `locked`: verifyKeycard refuses (and says "needs a keycard") whenever `key` is set
			-- and the player lacks it, and a bash only opens it once lockBroken. Both are plain fields, reset from
			-- the map data on the next load, so campaign doors are untouched. Every screen strips, so all agree.
			if o.class == "keycard_door" then
				o.key = nil
				o.lockBroken = true
			end
		elseif o.class == "security_camera" and o.breakCam and not o.broken then
			pcall(o.breakCam, o, c and c.players[1])
		elseif TRIGGERS[o.class] or (items and ITEMS[o.class] and not (keepDrops and o.coopDeath)) then
			gone[#gone + 1] = o
		end
	end

	-- Not while walking w.objects: remove() takes the object out of that list.
	for _, o in ipairs(gone) do
		if o.remove then
			pcall(o.remove, o)
		end
	end

	local npcs = w.getNPCs and w:getNPCs() or {}

	for i = #npcs, 1, -1 do
		local n = npcs[i]

		if n and n.remove and not (c and c.players.api.isCoopPlayer(n)) then
			pcall(n.remove, n)
		end
	end
end

function pvp.place()
	local c = coop()

	if not (c and pvp.asg) then
		return
	end

	for _, s in ipairs(pvp.asg) do
		local p = c.players.api.actorFor(s.n)

		if p and p.pvpSpot ~= s and p.setPos and not (s.x == 0 and s.y == 0) then
			local ok = pcall(function()
				if p.adjustSpawnPosition then
					p:setPos(p:adjustSpawnPosition(s.x, s.y))
				else
					p:setPos(s.x, s.y)
				end
			end)

			if ok then
				p.pvpSpot = s
			end
		end
	end
end

function pvp.pushRules()
	local c = coop()
	local s = c and c.settings

	if not s then
		return
	end

	if not pvp.saved then
		pvp.saved = { outlines = s.outlines, lives = s.lives, ff = s.ff }
	end

	-- Outlines show players through walls, so a match has them off unless the host turned them on (pvp.pol, the
	-- host's "Player outlines" option when the match started; joiners get it with prst/pspawn).
	local ol = pvp.pol and true or false

	s.outlines, s.lives, s.ff = ol, 0, true

	if c.net.session.isHost() then
		c.net.session.send({ t = "rules", ff = true, ol = ol, ptr = s.pointers, lives = 0, max = c.net.session.maxPlayers }, true)
	end
end

function pvp.restoreRules()
	local c = coop()
	local s = pvp.saved

	if not (s and c and c.settings) then
		return
	end

	c.settings.outlines, c.settings.lives, c.settings.ff = s.outlines, s.lives, s.ff
	pvp.saved = nil

	-- Joiners still had ol=false from pushRules until something else sent `rules` (friend saw no outlines
	-- for the rest of the session / later campaign levels).
	if c.net.session.isHost() then
		c.net.session.send({
			t = "rules",
			ff = s.ff,
			ol = s.outlines,
			ptr = c.settings.pointers,
			lives = s.lives,
			max = c.net.session.maxPlayers,
		}, true)
	end
end

-- A map made for PVP: ID or menu name starts with PVP_, any case.
function pvp.isPvpMap(id)
	local d = G.maps and G.maps:getData(id)
	local ok, name = pcall(function()
		return d and d:getMenuName()
	end)

	return id:lower():find("^pvp_") ~= nil or (ok and type(name) == "string" and name:lower():find("^pvp_") ~= nil)
end

-- PVP maps go first; the rest keep their order.
local function pvpFirst(list)
	local first, rest = {}, {}

	for _, id in ipairs(list) do
		local t = pvp.isPvpMap(id) and first or rest

		t[#t + 1] = id
	end

	for _, id in ipairs(rest) do
		first[#first + 1] = id
	end

	return first
end

function pvp.maps()
	local fs = G.love.filesystem
	local items = fs.getDirectoryItems and fs.getDirectoryItems("maps") or {}
	local list = {}

	for _, name in ipairs(items) do
		--@iv2 start
		local id = name:match("^(iv2_map.*)%.gdsmap$")
		--@iv2 end
		--@iv3 start
		-- IV2's campaign maps (the IV2 port's), and IV3's own (iv3_prologue_1 ...).
		local id = name:match("^(iv2_map.*)%.gdsmap$") or name:match("^(iv3_.*)%.gdsmap$")
		--@iv3 end

		if id and not id:find("intro") then
			list[#list + 1] = id
		end
	end

	--@iv2 start
	-- Mission order: by the number in the ID (iv2_map3 before iv2_map10), then the rest of the ID.
	--@iv2 end
	--@iv3 start
	-- IV2's maps first, in mission order (by the number in the ID: iv2_map3 before iv2_map10), then IV3's by ID.
	--@iv3 end
	local function key(id)
		local num, rest = id:match("^iv2_map(%d+)(.*)$")

		--@iv2 start
		return tonumber(num) or 999, rest or id
		--@iv2 end
		--@iv3 start
		return id:find("^iv3_") and 1 or 0, tonumber(num) or 999, rest or id
		--@iv3 end
	end

	table.sort(list, function(a, b)
		--@iv2 start
		local na, ra = key(a)
		local nb, rb = key(b)
		--@iv2 end
		--@iv3 start
		local ga, na, ra = key(a)
		local gb, nb, rb = key(b)

		if ga ~= gb then
			return ga < gb
		end
		--@iv3 end

		if na ~= nb then
			return na < nb
		end

		return ra < rb
	end)

	return pvpFirst(list)
end

-- Custom maps (maps.lua registerModMap/registerNew, game.getMaps): map-editor saves are maps/*.gdsmap in the save
-- folder, loaded by file name; mod and Workshop maps sit in maps.registeredModMaps, ID from the map's .lua, file
-- inside the mod's own folder (modDirectory, absolute). Campaign and DLC maps are registered without modLevel.
-- A joiner loads the host's map by ID from its own disk (co-op preload, and a snapshot re-reads the map file too),
-- so a custom map only counts when every player has the same file: ID plus size and MD5.
local CUSTOM_CAP = 256 -- custom maps a player sends, and the host accepts per player
local sigCache = {} -- path + size + modtime -> "size:md5", so each file is hashed once

local function fileSig(path, dir)
	local f, size, mod

	if dir then
		f = G.io and G.io.open((tostring(dir):gsub("[/\\]+$", "")) .. "/" .. path, "rb")

		if not f then
			return nil
		end

		size = f:seek("end")
	else
		local info = G.love.filesystem.getInfo(path)

		if not (info and info.type == "file") then
			return nil
		end

		size, mod = info.size, info.modtime
	end

	local key = tostring(dir) .. "|" .. path .. "|" .. tostring(size) .. "|" .. tostring(mod)

	if not sigCache[key] then
		local data

		if f then
			f:seek("set")
			data = f:read("*a")
		else
			data = G.love.filesystem.read(path)
		end

		local ok, hex = pcall(function()
			return G.love.data.encode("string", "hex", G.love.data.hash("md5", data))
		end)

		sigCache[key] = tostring(size) .. ":" .. (ok and hex or "?")
	end

	if f then
		f:close()
	end

	return sigCache[key]
end

-- This machine's custom maps: { id, key = "id|size:md5" }, one per ID.
function pvp.customMaps()
	local M = G.maps
	local fs = G.love.filesystem
	local out, seen = {}, {}

	local function add(id, path, dir)
		if type(id) ~= "string" or id == "" or #id > 100 or seen[id] then
			return
		end

		local ok, sig = pcall(fileSig, path, dir)

		if ok and sig then
			seen[id] = true
			out[#out + 1] = { id = id, key = id .. "|" .. sig }
		end
	end

	for _, d in ipairs(M and M.registeredModMaps or {}) do
		if type(d) == "table" and d.levelListed ~= false and type(d.realPath) == "string" then
			add(d.id, d.realPath, d.modDirectory)
		end
	end

	for _, name in ipairs(fs.getDirectoryItems and fs.getDirectoryItems("maps") or {}) do
		local id = name:match("^(.+)%.gdsmap$")
		local d = id and M and M:getData(id)

		-- *_SHEET: a tile sheet for a map that builds itself (PVP Tiles 2), edited in the map editor, not a map to play.
		if id and not id:find("_SHEET$") and not (d and not d.modLevel) then
			add(id, "maps/" .. name)
		end
	end

	return out
end

-- Host: custom map IDs every connected player has (same ID and file), PVP_ maps first, then by ID.
function pvp.sharedCustom()
	local me = coop().net.session.myId()
	local list = {}

	for _, m in ipairs(pvp.customMaps()) do
		local all = true

		for _, n in ipairs(rosterIds()) do
			if n ~= me and not ((pvp.peerMaps or {})[n] or {})[m.key] then
				all = false

				break
			end
		end

		if all then
			list[#list + 1] = m.id
		end
	end

	table.sort(list, function(a, b)
		return a:lower() < b:lower()
	end)

	return pvpFirst(list)
end

-- Co-op's menu.dialog makes every row a button. Here a row without a function is a plain text line, and an empty
-- row ({}) is a small gap.
function pvp.dialog(title, actions)
	local c = coop()

	-- Over the Multiplayer window when it's open (co-op 0.5.73+): the lobby stays behind the message.
	if c.menuUI and c.menuUI.overlay and c.lobbyUI and c.lobbyUI.isOpen() then
		c.menuUI.overlay(title, 340, function(ui)
			for _, a in ipairs(actions) do
				if not a[1] then
					ui.row(12)
				elseif type(a[1]) == "table" then
					local list = {}

					for _, r in ipairs(a[1]) do
						list[#list + 1] = { T(r[1]), r[2] }
					end

					ui.buttonRow(list)
				elseif a[2] then
					ui.button(T(a[1]), 10, ui.W - 20, a[2])
					ui.row()
				else
					ui.paragraph(T(a[1]))
				end
			end
		end)

		return
	end

	local old = c.menu.detach and c.menu.detach()

	if not c.menu.detach then
		c.menu.close()
	end

	local width = 320
	local okF, font = pcall(fonts.get, "pixellari22")

	for _, a in ipairs(okF and font and actions or {}) do
		if type(a[1]) == "table" then
			for _, r in ipairs(a[1]) do
				width = math.max(width, (math.ceil(_US(font:getWidth(T(r[1])))) + 20) * #a[1] + 10)
			end
		elseif a[1] then
			width = math.max(width, math.ceil(_US(font:getWidth(T(a[1])))) + 30)
		end
	end

	local frame = gui.create("Frame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setSize(width, 40 + 35 * #actions)
	frame:setFont("pixellari24")
	frame:setTitle(T(title))
	frame:addDepth(1000)

	local y, h = _S(35), 40

	for _, a in ipairs(actions) do
		if not a[1] then
			y, h = y + _S(12), h + 12
		elseif type(a[1]) == "table" then
			local n = #a[1]
			local bw = math.floor((width - 10 - 5 * (n - 1)) / n)

			for i, r in ipairs(a[1]) do
				local b = gui.create("CoopActionButton", frame)

				b:setPos(_S(5 + (i - 1) * (bw + 5)), y)
				b:setSize(bw, 30)
				b:setFont("pixellari22")
				b:setText(T(r[1]))
				b.coopAction = r[2]
			end
		elseif a[2] then
			local b = gui.create("CoopActionButton", frame)

			b:setPos(_S(5), y)
			b:setSize(frame.rawW - 10, 30)
			b:setFont("pixellari22")
			b:setText(T(a[1]))
			b.coopAction = a[2]
		else
			local l = gui.create("Label", frame)

			l:setFont("pixellari22")
			l:setPos(_S(10), y + _S(5))
			l:setText(T(a[1]))
		end

		if a[1] then
			y, h = y + _S(35), h + 35
		end
	end

	frame:setSize(width, h)
	frame:center()

	if c.menu.show then
		c.menu.show(frame, old) -- in the old window's place: no fade-in, no flicker (coop/menu.lua)
	else
		frameController:push(frame)
		c.menu.frame = frame
	end
end

-- Joiners without PVP (or another version) used to play plain co-op on the same map while the host played PVP.
-- Joiners answer "pask" with their version; the lobby asks when it opens.
function pvp.missing()
	local c = coop()
	local session = c.net.session
	local out = {}

	for _, n in ipairs(rosterIds()) do
		if n ~= session.myId() and (pvp.vers or {})[n] ~= VERSION then
			local v = (pvp.vers or {})[n]
			local name = session.playerName and session.playerName(n) or ("P" .. tostring(n))

			-- English templates: pvp.dialog runs T() on each row.
			out[#out + 1] = v and string.format("%s has PVP %s (you %s)", name, v, VERSION)
				or string.format("%s has no PVP mod", name)
		end
	end

	return out
end

function pvp.start(id)
	local c = coop()

	if not (c and c.net.session.isHost()) then
		return
	end

	local missing = pvp.missing()

	-- Someone may have joined since the list was drawn: a joiner without the file can't load the map.
	if #missing == 0 then
		local custom, shared = false, false

		for _, m in ipairs(pvp.customMaps()) do
			custom = custom or m.id == id
		end

		for _, s in ipairs(custom and pvp.sharedCustom() or {}) do
			shared = shared or s == id
		end

		if custom and not shared then
			missing = { "Not everyone has this map" }
		end

		if pvp.isDlcMap(id) and not pvp.dlcShared() then
			missing = { "Not everyone has the Intravenous DLC" }
		end
	end

	if #missing > 0 then
		local actions = { { "Can't start:" } }

		for _, line in ipairs(missing) do
			actions[#actions + 1] = { line }
		end

		pvp.dialog("PVP", actions)
		c.net.session.send({ t = "pask" }, true)

		return
	end

	if c.menu and c.menu.close then
		c.menu.close()
	end

	pvp.arm = true
	pvp.match = true
	pvp.phase = "wait"
	pvp.ready = {}
	pvp.waiting = nil
	pvp.roundWin = nil
	pvp.pool = nil
	pvp.flagPool, pvp.flagKeep = nil, nil
	pvp.flag, pvp.flagHold = nil, nil
	pvp.stripUntil = nil
	pvp.champion = nil
	pvp.ledger, pvp.hits = {}, {}
	pvp.board = nil
	pvp.asg = nil
	pvp.wipePurse()
	pvp.savePurse()
	pvp.fog = pvp.opts.fog
	pvp.ric = pvp.opts.ric
	pvp.hp = pvp.opts.hp
	pvp.pol = pvp.opts.pol
	pvp.mode = pvp.opts.mode
	pvp.wins = pvp.opts.wins
	pvp.tn, pvp.td = pvp.snapTeams(pvp.opts.teams), pvp.opts.tdmg ~= false
	-- What this match was started with: the lobby's "next match" note (pvp.nextDiffers) and pvp.rematch.
	pvp.startOpts = {}

	for k, v in pairs(pvp.opts) do
		pvp.startOpts[k] = v
	end

	pvp.lastPlayed = { map = id, opts = pvp.startOpts }
	pvp.statReset()
	pvp.gfRound = 1
	pvp.kit = pvp.modes[pvp.mode].rollKit and pvp.modes[pvp.mode].rollKit() or nil
	c.net.session.send({ t = "prst", fog = pvp.fog, ric = pvp.ric, hp = pvp.hp, pol = pvp.pol, mode = pvp.mode, kit = pvp.kit, wins = pvp.wins,
		tn = pvp.tn, td = pvp.td }, true)
	pvp.pushRules()

	local ls = G.loadingScreen

	if ls then
		ls.finished = false
	end

	c.log.info("pvp: loading " .. tostring(id))
	pvp.starting = true

	local ok, err = pcall(G.game.loadMap, id)

	pvp.starting = false

	if not ok then
		-- loadMap failed: clear match so campaign hooks stay vanilla.
		pvp.endMatch()
		error(err, 0)
	end
end

function pvp.onMap()
	local c = coop()

	if not c then
		return
	end

	local id = mapId()

	if pvp.asgMap and id and id ~= pvp.asgMap then
		pvp.asg, pvp.match, pvp.asgMap = nil, false, nil
	end

	if c.net.session.isHost() and pvp.arm then
		pvp.arm = false
		pvp.match = true
		pvp.ledger, pvp.hits = {}, {}
		pvp.board = nil

		local spots = pvp.captureSpots()

		pvp.asg = pvp.assign(spots, rosterIds())
		pvp.asgMap = id
		c.net.session.send({ t = "pspawn", map = id, spots = pvp.asg }, true)
		c.log.info(string.format("pvp: %d spots, %d players", #spots, #pvp.asg))
	end

	if not pvp.match and not (pvp.asgMap and id == pvp.asgMap) then
		return
	end

	pvp.match = true
	pvp.loadedAt = now()
	pvp.strip(true)
	pvp.place()
	pvp.stripUntil = now() + STRIP_FOR
	pvp.placeUntil = now() + PLACE_FOR
	pvp.pushRules()

	local me = c.players[1]

	if me then
		me.pvpArmed = nil
	end

	pvp.loadoutOpened = nil
	pvp.phase = "wait"
	pvp.ready = {}
	pvp.waiting = nil
	pvp.roundWin = nil
	pvp.countUntil = nil
	pvp.zone = nil
	pvp.released = nil
end

-- Host, a match ending: what it was and how it went, into the lobby as plain English fields (each screen formats
-- "Last: Gunfight on PVP Tiles - Mara won 5-3" in its own language, coop/menu_lobby.lua). Wins are this match's:
-- pvp.start wipes the purse. lastWin "" = nobody ahead (a tie, or no round won).
function pvp.publishLast()
	local c = coop()
	local session = c and c.net.session

	if not (pvp.match and session and session.setLobby and session.isHost()) then
		return
	end

	-- Nothing played (a load that failed, a match left before its first round or kill): the older result stays.
	if #(pvp.statRounds or {}) == 0 and not pvp.statAny then
		return
	end

	local md = pvp.modes[pvp.mode or ""]
	local map = pvp.asgMap or mapId()
	local best, a, b = nil, 0, 0

	pcall(pvp.sendResult, md, map)

	for _, n in ipairs(rosterIds()) do
		local w = tonumber(pvp.entry(n).wins) or 0

		if w > a then
			best, a, b = n, w, a
		elseif w > b then
			b = w
		end
	end

	session.setLobby({
		lastMode = md and md.label or tostring(pvp.mode),
		lastMap = map and pvp.mapName(map) or "",
		lastWin = best and a > b and (pvp.teamOf(best) and pvp.TEAMS[pvp.teamOf(best)].name or session.playerName(best)) or "",
		lastA = a,
		lastB = b,
		lastDone = pvp.champion ~= nil,
		lastScore = not (md and md.respawns), -- Gun Game is one kill, not rounds: no score
		resultId = (tonumber(session.lobby and session.lobby.resultId) or 0) + 1, -- pvp.lastResult changed: UIs refresh
	})
end

function pvp.endMatch()
	local md = pvp.modes[pvp.mode or ""]

	pcall(pvp.publishLast)

	if md and md.endMatch then
		md.endMatch()
	end

	-- The next load (campaign) drops the fog again; see initBaseSystems in install().
	pvp.fog, pvp.ric, pvp.hp, pvp.pol, pvp.wins, pvp.tn, pvp.td = nil, nil, nil, nil, nil, nil, nil
	pvp.mode, pvp.kit, pvp.kitSig, pvp.kitShown = nil, nil, nil, nil
	pvp.backToLobbyAfterRound, pvp.lobbyAt, pvp.startOpts, pvp.resultAt, pvp.boardResult = false, nil, nil, nil, nil

	if not (pvp.match or pvp.asg or pvp.arm) then
		pvp.unguardLoadDraw()

		return
	end

	pvp.match, pvp.arm, pvp.asg, pvp.asgMap = false, false, nil, nil
	pvp.clearBlockers()
	pvp.feed = {}
	pvp.phase, pvp.zone, pvp.countUntil, pvp.nextAt, pvp.waiting, pvp.roundWin = nil, nil, nil, nil, nil, nil
	pvp.winsBonus, pvp.matchChoice, pvp.matchRects = nil, nil, nil
	pvp.flag, pvp.flagHold, pvp.flagPool = nil, nil, nil
	pvp.stripUntil, pvp.placeUntil, pvp.loadoutOpened = nil, nil, nil
	pvp.unguardLoadDraw()
	pvp.restoreRules()

	for _, p in ipairs(coop() and coop().players.api.all() or {}) do
		if p.pvpNoCone then
			p.pvpNoCone = nil
			--@iv2 start
			coop().log.guard("pvp cone on", p.handleViewConeState, p)
			--@iv2 end
			--@iv3 start
			coop().log.guard("pvp cone on", p.handleViewConeState or p.enableViewCones, p)
			--@iv3 end
		end
	end
	local c = coop()

	if c then
		c.log.info("pvp: match over")
	end
end

-- Match stats for the match-over scoreboard (pvp.lastResult). Who counts what:
--   rounds: the host, as it scores them (pvp.endRound). Kills and deaths: the victim's screen decides a kill (pdmg),
--   so the host counts it where every screen hears it (pvp.addKill); no killer (zone, own grenade) = a death only.
--   Shots and hits: the shooter's own screen (a hit = a shot of this player's that hurt another player, once per shot
--   however many pellets land), joiners send theirs to the host as deltas ("pstat", at most once a second and at
--   every round end). Accuracy = hits / shots. Only the host's table is complete.
function pvp.statReset()
	pvp.stats, pvp.statRounds, pvp.statAny = {}, {}, nil
	pvp.statPend, pvp.statHitKeys, pvp.statSentAt, pvp.statCount = { s = 0, h = 0 }, {}, 0, 0
end

pvp.statReset()

function pvp.statOf(n)
	n = tonumber(n)

	if not n or n <= 0 then
		return nil
	end

	local e = pvp.stats[n]

	if not e then
		local c = coop()
		local s = c and c.net.session

		e = { rounds = 0, kills = 0, deaths = 0, shots = 0, hits = 0, name = s and s.playerName and s.playerName(n) or ("P" .. n) }
		pvp.stats[n] = e
	end

	return e
end

-- This screen's own shot (s) or hit (h): straight into the table on the host, queued for "pstat" on a joiner.
function pvp.statOwn(field)
	local c = coop()

	if not (c and pvp.match) then
		return
	end

	if c.net.session.isHost() then
		local e = pvp.statOf(c.net.session.myId())

		if e then
			e[field == "s" and "shots" or "hits"] = e[field == "s" and "shots" or "hits"] + 1
		end
	else
		pvp.statPend[field] = pvp.statPend[field] + 1
	end
end

-- A bullet of this player's hurt another player (co-op's "hit" going out): one hit per shot. Pellets of one shot
-- share the weapon's shot number (Rogue bullets: their shot seed).
function pvp.statOwnHit(b)
	local key = b.rlSeed or (b.shotNumber and tostring(b.weapon) .. ":" .. tostring(b.shotNumber)) or b

	if pvp.statHitKeys[key] then
		return
	end

	-- ponytail: cleared wholesale; a shot whose pellets straddle the clear can count twice (one in 500 shots).
	if pvp.statCount and pvp.statCount > 500 then
		pvp.statHitKeys, pvp.statCount = {}, 0
	end

	pvp.statHitKeys[key], pvp.statCount = true, (pvp.statCount or 0) + 1
	pvp.statOwn("h")
end

-- Joiner: queued shots and hits to the host. force: a round just ended (the match may end with it).
function pvp.statFlush(force)
	local c = coop()
	local p = pvp.statPend

	if not (c and pvp.match and not c.net.session.isHost()) or (p.s == 0 and p.h == 0) then
		return
	end

	if not force and now() - pvp.statSentAt < 1 then
		return
	end

	c.net.session.send({ t = "pstat", s = p.s, h = p.h }, true)
	pvp.statPend, pvp.statSentAt = { s = 0, h = 0 }, now()
end

function pvp.statKill(by, vic)
	local c = coop()

	if not (c and pvp.match and c.net.session.isHost()) then
		return
	end

	by, vic = tonumber(by), tonumber(vic)
	pvp.statAny = true

	local v = pvp.statOf(vic)

	if v then
		v.deaths = v.deaths + 1
	end

	local k = by ~= vic and pvp.statOf(by)

	if k then
		k.kills = k.kills + 1
	end
end

-- Host, a round scored (0 = draw).
function pvp.statRound(win)
	win = tonumber(win) or 0

	if #pvp.statRounds < 64 then
		pvp.statRounds[#pvp.statRounds + 1] = win
	end

	local e = pvp.statOf(win)

	if e then
		e.rounds = e.rounds + 1
	end
end

-- The result as this machine shows it: labels in its own language, the map's own name where it has the map.
function pvp.localResult(r)
	local out = {}

	for k, v in pairs(r) do
		out[k] = v
	end

	out.modeLabel = T(tostring(r.modeLabel or ""))
	out.mapLabel = type(r.map) == "string" and pvp.hasMap(r.map) and pvp.mapLabel(r.map, {}, true) or T(tostring(r.mapLabel or ""))

	return out
end

-- Host, the match is over (pvp.publishLast): pvp.lastResult on every machine ("pres"). English labels on the wire.
function pvp.sendResult(md, map)
	local c = coop()
	local session = c.net.session
	local seen, players = {}, {}

	for _, n in ipairs(rosterIds()) do
		pvp.statOf(n)
	end

	for n, e in pairs(pvp.stats) do
		if not seen[n] then
			seen[n] = true

			local name = session.roster and session.roster[n] and session.playerName(n) or e.name

			players[#players + 1] = { n = n, name = name, rounds = e.rounds, kills = e.kills, deaths = e.deaths,
				acc = e.shots > 0 and math.min(100, math.floor(e.hits / e.shots * 100 + 0.5)) or 0 }
		end
	end

	table.sort(players, function(a, b)
		if a.rounds ~= b.rounds then
			return a.rounds > b.rounds
		elseif a.kills ~= b.kills then
			return a.kills > b.kills
		elseif a.deaths ~= b.deaths then
			return a.deaths < b.deaths
		end

		return a.n < b.n
	end)

	local top, second = players[1], players[2]
	local a, b = top and top.rounds or 0, second and second.rounds or 0
	-- The champion when someone took the match; else whoever is ahead on rounds (none on a tie).
	local winner = tonumber(pvp.champion) or (top and a > b and top.n) or 0
	local wname = ""

	for _, p in ipairs(players) do
		if p.n == winner then
			wname = p.name
		end
	end

	local r = {
		mode = pvp.mode,
		modeLabel = md and md.label or tostring(pvp.mode),
		map = map,
		mapLabel = map and pvp.mapLabel(map, {}, true) or "",
		winner = winner,
		winnerName = wname,
		score = string.format("%d-%d", a, b),
		done = pvp.champion ~= nil,
		players = players,
		rounds = pvp.statRounds,
	}

	session.send({ t = "pres", r = r }, true)
	pvp.lastResult = pvp.localResult(r)
	pvp.boardResult = pvp.matchChoice and pvp.lastResult or nil -- the match-end scoreboard (pvp.drawResult)
end

-- In-level pause lobby: the running match, or nil.
function pvp.liveInfo()
	local c = coop()

	if not (c and pvp.match and pvp.mode) then
		return nil
	end

	local session = c.net.session
	local md = pvp.modes[pvp.mode]
	local map = pvp.asgMap or mapId()
	local ids = rosterIds()
	local scores = {}

	for _, n in ipairs(ids) do
		scores[#scores + 1] = { n = n, name = session.playerName(n), wins = tonumber(pvp.entry(n).wins) or 0 }
	end

	table.sort(scores, function(a, b)
		if a.wins ~= b.wins then
			return a.wins > b.wins
		end

		return a.n < b.n
	end)

	return {
		mode = pvp.mode,
		modeLabel = T(md and md.label or pvp.mode),
		map = map,
		mapLabel = map and pvp.mapLabel(map, {}, true) or "",
		round = ids[1] and tonumber(pvp.entry(ids[1]).round) or 1,
		winsNeeded = pvp.winsNeeded(),
		scores = scores,
	}
end

-- In a match: would the next one differ from it ("Changes queue up..." note)? The host compares its options with what
-- the match started with; a joiner compares the host's lobby with the match it is playing (a lobby map of "random"
-- doesn't count: the joiner can't tell whether this map was a random pick). Options never touch the running match:
-- pvp.start copies them into pvp.mode/fog/ric/hp/pol/wins, which the match reads (and prst/pspawn on joiners).
function pvp.nextDiffers()
	local c = coop()

	if not (c and pvp.match) then
		return false
	end

	if c.net.session.isHost() then
		for k, v in pairs(pvp.opts) do
			if pvp.startOpts and pvp.startOpts[k] ~= v then
				return true
			end
		end

		local lb = c.net.session.lobby or {}

		return lb.mode ~= nil and lb.mode ~= pvp.mode -- the campaign picked in the lobby
	end

	local lb = c.net.session.lobby or {}

	return (lb.mode ~= nil and lb.mode ~= pvp.mode)
		or (lb.hp ~= nil and pvp.snapHp(lb.hp) ~= (pvp.hp or 1))
		or (lb.wins ~= nil and pvp.snapWins(lb.wins) ~= (pvp.wins or WINS))
		or (lb.fog ~= nil and (lb.fog == true) ~= (pvp.fog == true))
		or (lb.ric ~= nil and (lb.ric == true) ~= (pvp.ric == true))
		or (lb.pol ~= nil and (lb.pol == true) ~= (pvp.pol == true))
		or (type(lb.map) == "string" and lb.map ~= "random" and lb.map ~= pvp.asgMap)
end

-- Host: end the match now. Co-op's quitToMainMenu takes everyone back to the main menu (lobby open); on the way
-- RETURNING_TO_MAIN_MENU runs pvp.endMatch, which publishes the result so far.
function pvp.endMatchNow()
	local c = coop()

	if not (c and c.net.session.isHost() and (pvp.match or pvp.arm)) then
		return false
	end

	c.log.info("pvp: host ended the match")
	pvp.lobbyAt = nil

	local ok, err = pcall(G.game.quitToMainMenu)

	if not ok then
		c.log.info("pvp: end match failed: " .. tostring(err))
	end

	return ok
end

-- Host: when the current round ends, show its winner for a moment, then end the match (pvp.endRound, pvp.tick).
pvp.backToLobbyAfterRound = false
pvp.LOBBY_AFTER = 4 -- seconds the round winner shows before everyone goes to the lobby

function pvp.setBackToLobbyAfterRound(on)
	local c = coop()

	if not (c and c.net.session.isHost() and pvp.match) then
		return false
	end

	pvp.backToLobbyAfterRound = on and true or false

	return true
end

-- Host, in the lobby: the last match's options again (saved and published, as if picked), then keep (map) or a new
-- random map different from the last when there is another.
function pvp.restoreLast()
	local last = pvp.lastPlayed

	if last and last.opts then
		for k, v in pairs(last.opts) do
			pvp.opts[k] = v
		end
	elseif pvp.lastResult and pvp.modes[pvp.lastResult.mode or ""] then
		-- Made host after that match: only the result came here.
		pvp.opts.mode = pvp.lastResult.mode
	else
		return nil
	end

	pvp.saveOptions()
	pvp.publishLobby(true)

	return last and last.map or pvp.lastResult and pvp.lastResult.map
end

-- Host. Rematch: the same map and rules again. In a match (its match-end choice): the Restart there, a new game on this
-- map without a load. In the lobby: the last match's options back (saved, published) and its map, the one it really
-- was also when it was "random".
function pvp.rematch()
	local c = coop()

	if not (c and c.net.session.isHost()) then
		return false
	end

	if pvp.match then
		if not pvp.matchChoice then
			return false
		end

		pvp.matchChoose("restart")

		return true
	end

	local map = pvp.restoreLast()

	if type(map) == "string" and pvp.hasMap(map) then
		pvp.start(map)
	else
		pvp.play()
	end

	return true
end

-- Host: a random map (another than the last when there is one), the same rules. In a match: this match's rules for
-- that one start (the host's queued lobby changes stay queued), this match ends first ("pend": the joiners too).
-- In the lobby: the last match's rules back, the lobby's map choice left as it was.
function pvp.rematchRandomMap()
	local c = coop()

	if not (c and c.net.session.isHost()) or (pvp.match and not pvp.matchChoice) then
		return false
	end

	local inMatch = pvp.match
	local last = inMatch and (pvp.asgMap or mapId()) or nil
	local keep

	if inMatch then
		keep = {}

		for k, v in pairs(pvp.opts) do
			keep[k] = v
		end

		for k, v in pairs(pvp.startOpts or {}) do
			pvp.opts[k] = v
		end
	else
		local was = pvp.opts.map

		last = pvp.restoreLast()
		pvp.opts.map = was
		pvp.saveOptions()
		pvp.publishLobby(true)
	end

	local id = pvp.pickRandomMap()

	for _ = 1, 6 do
		if id ~= last then
			break
		end

		id = pvp.pickRandomMap()
	end

	-- A version mismatch would stop pvp.start after this match had ended: check before.
	local missing = id and pvp.missing() or { "No map everyone has" }

	if #missing > 0 then
		local rows = { { "Can't start:" } }

		for _, line in ipairs(missing) do
			rows[#rows + 1] = { line }
		end

		for k, v in pairs(keep or {}) do
			pvp.opts[k] = v
		end

		pvp.dialog("PVP", rows)

		return false
	end

	if inMatch then
		pvp.endMatch() -- publishes this match's result
		pvp.statReset()
		c.net.session.send({ t = "pend" }, true)
	end

	local ok, err = pcall(pvp.start, id)

	-- pvp.start copied this match's rules; the lobby's own choices come back.
	for k, v in pairs(keep or {}) do
		pvp.opts[k] = v
	end

	if not ok then
		error(err, 0)
	end

	return true
end

-- Host: the match-end choice's Back to lobby (also any time in a match): everyone to the main menu, lobby open.
function pvp.backToLobby()
	return pvp.endMatchNow()
end

-- Co-op's alive() is "not dead". A player can sit at 0 health in the walking state when the
-- death queue never finishes them, and the round then waits forever.
local function up(p)
	return p and not p.dead and (p.health or 0) > 0
end

-- No wide-camera "spectate": it kept rebuilding light buffers (setScale) and broke the lighting.
-- Dead players use co-op's normal spectate (camera follows a living teammate / enemy).

local textCache = {}

local function textOf(str)
	local t = textCache[str]

	if t then
		return t
	end

	local font

	pcall(function()
		font = G.fonts.get("pixellari22")
	end)
	font = font or G.love.graphics.newFont(16)

	local c = coop()

	if c and c.wideFont then
		font = c.wideFont(font, str)
	end

	t = G.love.graphics.newText(font, str)
	textCache[str] = t

	return t
end

local function nameOf(n)
	local c = coop()
	local row = c and c.net.session.roster and c.net.session.roster[n]

	return row and row.name or ("P" .. tostring(n))
end

-- Who won: player n's team with teams on, else the player.
function pvp.sideName(n)
	local t = pvp.teamOf(n)

	return t and pvp.teamName(t) or nameOf(n)
end

-- Kill feed, top right: "Killer  WEAPON  Victim" in roster colours, newest at the bottom, FEED_FOR seconds each.
pvp.feed, pvp.FEED_FOR, pvp.FEED_MAX = {}, 6, 5

-- w: weapon id (pvp.weaponOf), named on this screen in its own language; wn: a name an older PVP sent instead.
function pvp.addKill(by, vic, w, wn)
	table.insert(pvp.feed, { by = by, vic = vic, w = w, wn = wn, t = now() })
	pvp.statKill(by, vic)

	if pvp.modeDef().onKill then
		pvp.modeDef().onKill(by, vic, w)
	end

	while #pvp.feed > pvp.FEED_MAX do
		table.remove(pvp.feed, 1)
	end
end

local function rgbOf(n)
	local c = coop()
	local hex = c and c.net.session.playerColor(n) or "#ffffff"
	local r, g, b = hex:match("#(%x%x)(%x%x)(%x%x)")

	return r and tonumber(r, 16) / 255 or 1, g and tonumber(g, 16) / 255 or 1, b and tonumber(b, 16) / 255 or 1
end

function pvp.drawFeed()
	local t0 = now()

	for i = #pvp.feed, 1, -1 do
		if t0 - pvp.feed[i].t > pvp.FEED_FOR then
			table.remove(pvp.feed, i)
		end
	end

	if #pvp.feed == 0 then
		return
	end

	-- Top right ("topright" zone), one label per kill, the toasts stack under them.
	local L = layoutOf()

	if not L then
		return
	end

	local k = L.small()
	local _, _, zoneW = L.rect("topright")
	local padX, padY = L.PAD_X, L.PAD_Y

	for _, e in ipairs(pvp.feed) do
		local a = math.min(1, (pvp.FEED_FOR - (t0 - e.t)) * 2)
		-- right to left: victim, weapon, killer
		local parts = {
			{ nameOf(e.vic), { rgbOf(e.vic) } },
			{ "  " .. tostring(pvp.weaponName(e.w) or e.wn or T("down")):upper() .. "  ", { 0.75, 0.75, 0.75 } },
		}

		if e.by and e.by ~= e.vic then
			parts[#parts + 1] = { nameOf(e.by), { rgbOf(e.by) } }
		end

		local wide, lh = 0, 0

		for _, p in ipairs(parts) do
			local t = L.textOf(p[1])

			wide, lh = wide + t:getWidth(), math.max(lh, t:getHeight())
		end

		-- A long line (long names plus "MOTION MINE") shrinks to the zone instead of running across the screen.
		local kk = math.min(k, (zoneW - padX * 2 * k) / math.max(1, wide))
		local pw, ph = wide * kk + padX * 2 * kk, lh * kk + padY * 2 * kk

		L.add("topright", ph, 10, function(x, y, w)
			local bx = x + w - pw
			local tx = bx + pw - padX * kk

			L.panel(bx, y, pw, ph, a, "stripe")

			for _, p in ipairs(parts) do
				tx = tx - L.textOf(p[1]):getWidth() * kk
				L.text(p[1], tx, y + padY * kk, kk, p[2], a)
			end
		end)
	end
end

-- The match-end scoreboard (pvp.lastResult as it came in): rank, player in their colour, rounds, kills, deaths,
-- accuracy, then the rounds strip (one square per round in its winner's colour, grey for a draw). Centre stack,
-- under the "WINS THE MATCH" line; the host's buttons go under it (pvp.boardBottom).
function pvp.drawResult(r)
	local L = layoutOf()

	if not (L and type(r.players) == "table") then
		return
	end

	local k = L.small()
	local _, _, zoneW = L.rect("centre")
	local head = { "#", T("Player"), T("Rounds"), T("Kills"), T("Deaths"), T("Accuracy") }
	local rows = { head }

	for i, p in ipairs(r.players) do
		if i > BOARD_ROWS then
			break
		end

		rows[#rows + 1] = { tostring(i), tostring(p.name), tostring(p.rounds), tostring(p.kills), tostring(p.deaths), p.acc .. "%", n = p.n }
	end

	-- Column widths in text units; the name column is left-aligned, the numbers right-aligned.
	local colW, lh, sp = {}, 0, 18

	for _, row in ipairs(rows) do
		for c, cell in ipairs(row) do
			local t = L.textOf(cell)

			colW[c], lh = math.max(colW[c] or 0, t:getWidth()), math.max(lh, t:getHeight())
		end
	end

	local w = sp * (#head - 1)

	for _, cw in ipairs(colW) do
		w = w + cw
	end

	local pad, gap = 8 * k, 3 * k

	k = math.min(k, (zoneW - pad * 2) / math.max(1, w))

	local sq = math.max(4, math.floor(lh * k * 0.6))
	local strip = #(r.rounds or {}) > 0
	local stripW = strip and (L.textOf(T("Rounds")):getWidth() + sp) * k + #r.rounds * (sq + 2 * k) or 0
	local pw = math.min(zoneW, math.max(w * k, stripW) + pad * 2)
	local ph = #rows * lh * k + (#rows - 1) * gap + pad * 2 + (strip and (lh * k + gap * 2) or 0)

	L.add("centre", ph, 50, function(x, y, zw)
		local bx = x + (zw - pw) / 2
		local ty = y + pad

		L.panel(bx, y, pw, ph, 1, "ticks")

		for i, row in ipairs(rows) do
			local cx = bx + pad
			local color = i == 1 and "accent" or row.n == r.winner and "gold" or "white"

			for c, cell in ipairs(row) do
				local tw = L.textOf(cell):getWidth() * k
				local cw = colW[c] * k

				L.text(cell, c == 2 and cx or cx + cw - tw, ty, k, (c == 2 and i > 1) and { rgbOf(row.n) } or color)
				cx = cx + cw + sp * k
			end

			ty = ty + lh * k + gap
		end

		if strip then
			local g = G.love.graphics

			ty = ty + gap

			local tw = L.text(T("Rounds"), bx + pad, ty, k, "accent")
			local sx = bx + pad + tw + sp * k
			local sy = ty + (lh * k - sq) / 2

			for _, win in ipairs(r.rounds) do
				if sx + sq > bx + pw - pad then
					break
				end

				if (tonumber(win) or 0) > 0 then
					local cr, cg, cb = rgbOf(win)

					g.setColorRaw(cr, cg, cb, 1)
				else
					g.setColorRaw(0.5, 0.5, 0.5, 1)
				end

				g.rectangle("fill", sx, sy, sq, sq)
				sx = sx + sq + 2 * k
			end

			g.setColorRaw(1, 1, 1, 1)
		end

		pvp.boardBottom = y + ph
	end)
end

function pvp.drawBoard()
	pvp.showing = false
	pvp.boardMerged = false -- set below when this board carries the winner and "Next round in" lines itself

	if not pvp.match or not game.worldObject then
		return
	end

	-- The match is won: the match scoreboard instead of this round's.
	if pvp.matchChoice and pvp.boardResult then
		pvp.showing = pvp.roundWin ~= nil
		pvp.drawResult(pvp.boardResult)

		return
	end

	local c = coop()
	local all = c.players.api.all()

	if #all < 2 then
		return
	end

	local living = pvp.livingCount()

	-- Last player standing ends it. Waiting for that player to die too left a 3-player
	-- round open after the other two were already out. A taken flag ends it with players still up.
	-- With respawns only a win shows it.
	if (living >= 2 or pvp.modeDef().respawns or pvp.oneTeam()) and not pvp.scored then
		return
	end

	pvp.showing = true

	local rows = {}

	for n, e in pairs(c.net.session.roster or {}) do
		local dealt, taken = 0, 0

		for key, amt in pairs(pvp.ledger) do
			local by, vic = key:match("^(%d+):(%d+)$")

			if tonumber(by) == n then
				dealt = dealt + amt
			end

			if tonumber(vic) == n then
				taken = taken + amt
			end
		end

		rows[#rows + 1] = { n = n, name = e.name or ("P" .. tostring(n)), dealt = dealt, taken = taken }
	end

	table.sort(rows, function(a, b)
		return a.n < b.n
	end)

	if #rows == 0 then
		return
	end

	local lines, more = {}, #rows - BOARD_ROWS

	-- One panel for the round's end (Tim 2026-12-01: three boxes stacked with clashing corner ticks): the result as
	-- its title, "Next round in N" under it, then the table. drawWinner / drawCount skip what this one shows.
	local title, titleColor, sub = pvp.winnerText and pvp.winnerText()
	local left = pvp.nextAt and math.ceil(pvp.nextAt - now())

	sub = left and left >= 1 and T("Next round in %d", left) or nil
	pvp.boardMerged = title ~= nil
	lines[#lines + 1] = title or T("Round over")

	-- Too many to list: the best BOARD_ROWS (wins, then damage dealt), the rest as "+N more".
	if more > 0 then
		table.sort(rows, function(a, b)
			local wa, wb = pvp.entry(a.n).wins or 0, pvp.entry(b.n).wins or 0

			if wa ~= wb then
				return wa > wb
			end

			return a.dealt > b.dealt or (a.dealt == b.dealt and a.n < b.n)
		end)
		for i = #rows, BOARD_ROWS + 1, -1 do
			rows[i] = nil
		end
	end

	-- One cell per column (Tim 2026-11-23: one text line per player didn't line up): names left, numbers right.
	local shop = pvp.shop()
	local cells = { { T("Player"), T("Dealt"), T("Taken"), T("Wins"), shop and "$" or nil } }

	for _, row in ipairs(rows) do
		local e = pvp.entry(row.n)

		cells[#cells + 1] = { row.name, tostring(math.floor(row.dealt + 0.5)), tostring(math.floor(row.taken + 0.5)),
			tostring(e.wins), shop and ("$" .. e.money) or nil, n = row.n }
	end

	if more > 0 then
		cells[#cells + 1] = { T("+%d more", more) }
	end

	-- Last row of the centre stack, under the winner line.
	local L = layoutOf()

	if not L then
		return
	end

	local k = L.small()
	local _, _, zoneW = L.rect("centre")
	local pad, gap, sp = 8 * k, 3 * k, 18
	local colW, lh = {}, 0

	for i, row in ipairs(cells) do
		for c, cell in ipairs(row) do
			local t = L.textOf(cell)

			if i == #cells and more > 0 then
				lh = math.max(lh, t:getHeight())
			else
				colW[c], lh = math.max(colW[c] or 0, t:getWidth()), math.max(lh, t:getHeight())
			end
		end
	end

	local w = math.max(L.textOf(lines[1]):getWidth(), 0)
	local tw = sp * (#colW - 1)

	for _, cw in ipairs(colW) do
		tw = tw + cw
	end

	w = math.max(w, tw)
	-- Wide rows (four names with money) shrink to the zone.
	k = math.min(k, (zoneW - pad * 2) / math.max(1, w))

	-- the title centred over the table, in the result's colour (one step bigger was twice the size at 1-2x scale)
	local tk = k
	local titleW = L.textOf(lines[1]):getWidth() * tk
	local subW = sub and L.textOf(sub):getWidth() * k or 0

	w = math.max(w, titleW / k, subW / k)
	k = math.min(k, (zoneW - pad * 2) / math.max(1, w))

	local nl = 1 + #cells
	local th = L.textOf(lines[1]):getHeight() * tk
	local pw = w * k + pad * 2
	local ph = th + gap + (sub and lh * k + gap * 2 or gap) + #cells * lh * k + (#cells - 1) * gap + pad * 2

	L.add("centre", ph, 50, function(x, y, zw)
		local bx = x + (zw - pw) / 2
		local ty = y + pad

		L.panel(bx, y, pw, ph, 1, "ticks")
		L.text(lines[1], bx + (pw - titleW) / 2, ty, tk, titleColor or "accent")
		ty = ty + th + gap

		if sub then
			L.text(sub, bx + (pw - subW) / 2, ty, k, "accent")
			ty = ty + lh * k + gap
		end

		ty = ty + gap

		for i, row in ipairs(cells) do
			local cx = bx + pad

			for c, cell in ipairs(row) do
				local cw, cwid = (colW[c] or 0) * k, L.textOf(cell):getWidth() * k

				L.text(cell, c == 1 and cx or cx + cw - cwid, ty, k, i == 1 and "dim" or "white")
				cx = cx + cw + sp * k
			end

			ty = ty + lh * k + gap
		end
	end)
end

local CARD_W = 420 -- the right-edge cards (kit, damage report), before scaling

-- The round's result line and its colour, or nil while there's none.
function pvp.winnerText()
	if not pvp.roundWin then
		return nil
	end

	local big = pvp.champion ~= nil and (pvp.entry(pvp.champion).wins or 0) >= pvp.winsNeeded()

	if big then
		return T("%s WINS THE MATCH!", pvp.sideName(pvp.champion)), "gold"
	elseif pvp.roundWin > 0 then
		return T("%s wins the round", pvp.sideName(pvp.roundWin)), "white"
	end

	return T("Draw"), "white"
end

-- Round result in the middle of the screen (the board's one line was easy to miss).
function pvp.drawWinner()
	if not (pvp.showing and pvp.roundWin) or pvp.boardMerged then
		return
	end

	-- The match win is the big moment (large, gold); a round win happens every round (smaller, white).
	-- Only while the champion really has the wins: Rematch starts everyone at 0 again but left pvp.champion set, so
	-- round 1 of the next match said "WINS THE MATCH" (Tim 2026-11-22).
	local text
	local big = pvp.champion ~= nil and (pvp.entry(pvp.champion).wins or 0) >= pvp.winsNeeded()

	if big then
		text = T("%s WINS THE MATCH!", pvp.sideName(pvp.champion))
	elseif pvp.roundWin > 0 then
		text = T("%s wins the round", pvp.sideName(pvp.roundWin))
	else
		text = T("Draw")
	end

	-- Centre stack, above the round board; the card sits in its own zone on the right now.
	local L = layoutOf()

	if not L then
		return
	end

	local k = L.k() + (big and 1 or 0)
	local _, _, zoneW = L.rect("centre")

	L.add("centre", L.labelHeight(text, k, zoneW), 40, function(x, y, w)
		L.label(text, x, y, w, k, big and "gold" or "white", "centre", 1, "ticks")
	end)
end

function pvp.drawCount()
	local text

	if pvp.phase == "count" and pvp.countUntil then
		local left = math.ceil(pvp.countUntil - now())

		text = left >= 1 and tostring(left)
	elseif pvp.nextAt then
		local left = math.ceil(pvp.nextAt - now())

		text = not pvp.boardMerged and left >= 1 and T("Next round in %d", left)
	elseif pvp.matchChoice and not coop().net.session.isHost() then
		text = T("Waiting for the host's choice")
	elseif pvp.phase == "kits" and pvp.waiting and #pvp.waiting > 0 and (pvp.ready or {})[coop().net.session.myId()] then
		local names = {}

		for _, n in ipairs(pvp.waiting) do
			names[#names + 1] = nameOf(n)
		end

		local who = #names == 1 and names[1]
			or (table.concat(names, ", ", 1, #names - 1) .. T(" and ") .. names[#names])

		text = #names == 1 and T("%s is still picking their loadout...", who)
			or T("%s are still picking their loadout...", who)
	end

	if not text then
		return
	end

	local L = layoutOf()

	if not L then
		return
	end

	local k = L.k()
	local _, _, zoneW = L.rect("centre")

	L.add("centre", L.labelHeight(text, k, zoneW), 30, function(x, y, w)
		L.label(text, x, y, w, k, "accent", "centre", 1, "ticks")
	end)
end

-- A card on the right edge, COD style: a title, then rows { label, name, sub, art, icon, right }. label is the small
-- grey line, art a picture above the name ({ img, quad, w, h }), icon the same shape but one line high at the right
-- end of the name line, sub a dim line under it, right a right-aligned value.
-- The loadout preview uses it; a "damage taken" report can reuse it later (name = attacker, art = gun,
-- right = "100 // 1").
local ART_H = 80

-- A quad by name from the game's atlases, as card art.
local function quadArt(name)
	local q = name and G.quadLoader:getQuadStructure(name)

	return q and { img = q.texture, quad = q.quad, w = q.w, h = q.h }
end

-- The gun as the loadout menu shows it, with the attachments it has now. Without any, its idle sprite: the same cyan
-- base the render draws on. The game's render (iconBufferData, weapon.lua
-- _prepareWeaponIcon) was only built when the gun was added, before giveKit put the mods on, or queued for a later
-- frame (iconBuilder): the card showed the bare gun or last round's build. Rebuilt here, in a draw, whenever the
-- gun's mod list differs from the last build, then cut to the pixels it uses (the buffer has empty margins, which
-- made a rifle come out smaller than a pistol). Plain icon when no attachment shows on the render.
local function gunArt(w)
	local ids = {}

	for _, m in ipairs(w.mods or {}) do
		ids[#ids + 1] = m.getID and m:getID() or tostring(m)
	end

	local sig = table.concat(ids, ",")

	if w.pvpArtSig ~= sig then
		local g = G.love.graphics

		w.pvpArtSig, w.pvpArt = sig, nil
		g.push("all")

		local ok = pcall(w._prepareWeaponIcon, w)

		g.pop()

		local d = w.iconBufferData

		if ok and d and d.buffer and d.active then
			local qx, qy, qw, qh = d.active:getViewport()
			local okD, data = pcall(d.buffer.newImageData, d.buffer, 1, 1, qx, qy, qw, qh)
			local x0, y0, x1, y1 = qw, qh, -1, -1

			for y = 0, okD and qh - 1 or -1 do
				for x = 0, qw - 1 do
					local _, _, _, a = data:getPixel(x, y)

					if a > 0 then
						x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
					end
				end
			end

			if okD then
				data:release()
			end

			if x1 < x0 then
				x0, y0, x1, y1 = 0, 0, qw - 1, qh - 1
			end

			local bw, bh = d.buffer:getDimensions()

			w.pvpArt = { img = d.buffer, quad = g.newQuad(qx + x0, qy + y0, x1 - x0 + 1, y1 - y0 + 1, bw, bh),
				w = x1 - x0 + 1, h = y1 - y0 + 1 }
		end
	end

	-- The game frees the buffer when the gun is removed (weapon.remove -> releaseWeaponIcon).
	if w.pvpArt and w.iconBufferData and w.iconBufferData.buffer == w.pvpArt.img then
		return w.pvpArt
	end

	return quadArt(w.uiIconIdle) or quadArt(w.uiIcon)
end

-- Text wider than room is squeezed, never cut or spilled past the card.
local function fitText(g, str, x, y, room, r, gr, b, a)
	local t = textOf(str)
	local s = math.min(1, room / math.max(1, t:getWidth()))

	g.setColorRaw(r, gr, b, a)
	g.draw(t, x, y, 0, s, 1)

	return t:getHeight()
end

-- "32, 32, 36, ..." cut at a comma to fit room, instead of squeezed unreadable.
local function fitList(str, room)
	if textOf(str):getWidth() <= room then
		return str
	end

	local parts = {}

	for p in str:gmatch("[^,]+") do
		parts[#parts + 1] = p
	end

	while #parts > 1 do
		parts[#parts] = nil

		local s = table.concat(parts, ",") .. ", ..."

		if textOf(s):getWidth() <= room then
			return s
		end
	end

	return str
end

-- A card on the right edge. rows: { head } a section bar like the title, or { label, name, sub, art, icon, right,
-- color, dim }: label (grey) over the art, then the name line (icon and right-hand text at its end), then sub.
function pvp.drawCard(title, rows, titleIcon)
	local L = layoutOf()

	if not L then
		return
	end

	local g = G.love.graphics
	local _, sh = g.getDimensions()
	local w, pad, lh = CARD_W, 12, textOf("Ag"):getHeight()
	local bar = lh + pad * 2 - 4
	local heights, total = {}, bar + 4

	for i, r in ipairs(rows) do
		heights[i] = r.head and bar
			or pad * 2 + lh * ((r.label and 1 or 0) + 1 + (r.sub and 1 or 0)) + (r.art and ART_H + 6 or 0)
		total = total + heights[i] + 4
	end

	total = total - 4

	-- The corner brackets sit 6 px outside the card: 12 extra each way.
	local kBase = math.max(0.75, sh / 1080)
	local pr, pg, pb = L.color("panel")

	-- Right edge under the kill feed ("card" zone); a card taller than the room left shrinks to it.
	L.add("card", (total + 12) * kBase, 10, function(zx, zy, zw, zh)
		local k = math.min(kBase, zh / (total + 12), zw / (w + 12))

		g.translate(math.floor(zx + zw - (w + 6) * k), math.floor(zy + 6 * k))
		g.scale(k, k)

		local function drawBar(y, text)
			g.setColorRaw(pr, pg, pb, 0.95)
			g.rectangle("fill", 0, y, w, bar)
			fitText(g, text, pad, y + pad - 2, w - pad * 2, 1, 1, 1, 1)
		end

		drawBar(0, title)

		-- titleIcon: e.g. the vest you wore, top right of the damage card.
		if titleIcon then
			local s = (lh * 1.2) / titleIcon.h

			g.setColorRaw(1, 1, 1, 1)
			g.draw(titleIcon.img, titleIcon.quad, w - pad - titleIcon.w * s, (bar - titleIcon.h * s) / 2, 0, s, s)
		end

		local y = bar + 4

		for i, r in ipairs(rows) do
			if r.head then
				drawBar(y, r.head)
			else
				local rt = r.right and textOf(r.right)
				local room = w - pad * 2 - (rt and rt:getWidth() + pad or 0)
				local ty = y + pad

				-- Near-opaque: at 0.72 a bright floor behind part of the card read as the row ending there.
				g.setColorRaw(pr * 0.5, pg * 0.5, pb * 0.5, 0.9)
				g.rectangle("fill", 0, y, w, heights[i])

				if r.label then
					ty = ty + fitText(g, r.label, pad, ty, room, 0.6, 0.6, 0.6, 1)
				end

				-- IV3: the gun's icon buffer can be released while the card still holds it (gunfight joiner, round change).
				if r.art and pcall(r.art.img.getWidth, r.art.img) then
					local a = r.art
					-- Whole-number scale keeps the pixel art sharp; a gun too wide for the card shrinks to fit.
					local s = math.min((w - pad * 2) / a.w, ART_H / a.h)

					s = s >= 1 and math.min(3, math.floor(s)) or s
					g.setColorRaw(1, 1, 1, 1)
					g.draw(a.img, a.quad, math.floor(pad + (w - pad * 2 - a.w * s) / 2), math.floor(ty + (ART_H - a.h * s) / 2), 0, s, s)
					ty = ty + ART_H + 6
				end

				-- A small icon one text line high at the end of the name line; the name never runs under it.
				local nameRoom = room

				if r.icon then
					local ic = r.icon
					local s = math.min(lh / ic.h, 96 / ic.w)

					nameRoom = room - ic.w * s - pad
					g.setColorRaw(1, 1, 1, 1)
					g.draw(ic.img, ic.quad, pad + room - ic.w * s, ty + (lh - ic.h * s) / 2, 0, s, s)
				end

				if rt then
					g.setColorRaw(1, 1, 1, 1)
					g.draw(rt, w - pad - rt:getWidth(), ty)
				end

				local cr, cg, cb = 1, 1, 1

				if r.color then
					cr, cg, cb = r.color[1], r.color[2], r.color[3]
				elseif r.dim then
					cr, cg, cb = 0.6, 0.6, 0.6
				end

				ty = ty + fitText(g, r.name or "", pad, ty, nameRoom, cr, cg, cb, 1)

				if r.sub then
					fitText(g, fitList(r.sub, w - pad * 2), pad, ty, w - pad * 2, 0.62, 0.8, 0.45, 1)
				end
			end

			y = y + heights[i] + 4
		end

		-- Corner brackets 6 px outside the whole card: an L of two 18x3 bars at each corner.
		local o, len, th, bottom = 6, 18, 3, y - 4

		g.setColorRaw(1, 1, 1, 0.9)

		for _, cx in ipairs({ -o, w + o }) do
			for _, cy in ipairs({ -o, bottom + o }) do
				local dx, dy = cx < 0 and 0 or -len, cy < 0 and 0 or -len

				g.rectangle("fill", cx + dx, cy - (cy < 0 and 0 or th), len, th)
				g.rectangle("fill", cx - (cx < 0 and 0 or th), cy + dy, th, len)
			end
		end
	end)
end

-- Damage report rows for player `me` this round: DAMAGE TAKEN (the card's title) then DAMAGE DONE, one row per
-- opponent and weapon: "damage // hits", the single hits under it. Every hit is one the victim's screen applied
-- (pvp.hits, from pdmg), so both players' cards show the same numbers.
local REPORT_ROWS = 3 -- per section; the rest fold into "+N more"

function pvp.damageRows(me)
	local sections = { {}, {} }
	local index = {}
	-- Respawn modes: only this life (pvp.lifeFrom is set on respawn; a new round's pvp.hits starts over).
	local from = pvp.lifeHits == pvp.hits and pvp.lifeFrom or 0

	for i = from + 1, #pvp.hits do
		local h = pvp.hits[i]
		local s, other = nil, nil

		if h.vic == me then
			s, other = 1, h.by
		elseif h.by == me then
			s, other = 2, h.vic
		end

		if s then
			local key = s .. "|" .. tostring(other) .. "|" .. tostring(h.w)
			local g = index[key]

			if not g then
				g = { other = other, w = h.w, total = 0, hits = {} }
				index[key] = g
				table.insert(sections[s], g)
			end

			local a = math.floor(h.amt + 0.5)

			g.total = g.total + a
			g.hits[#g.hits + 1] = tostring(a)
		end
	end

	local rows = {}

	for s, list in ipairs(sections) do
		if s == 2 then
			rows[#rows + 1] = { head = T("DAMAGE DONE") }
		end

		table.sort(list, function(a, b)
			return a.total > b.total
		end)

		for i, g in ipairs(list) do
			if i > REPORT_ROWS then
				rows[#rows + 1] = { name = T("+%d more", #list - REPORT_ROWS), dim = true }

				break
			end

			local wc = type(g.w) == "string" and weapons.registeredByID[g.w]
			local icon = wc and quadArt(wc.uiIcon)
			local name = g.other and nameOf(g.other) or pvp.weaponName(g.w) or "?"

			-- No picture (melee, fire): the weapon by name. The zone is its own name.
			if not icon and g.other and pvp.weaponName(g.w) then
				name = name .. "  -  " .. pvp.weaponName(g.w)
			end

			rows[#rows + 1] = { name = name, color = g.other and { rgbOf(g.other) } or nil, icon = icon,
				right = string.format("%d // %d", g.total, #g.hits), sub = table.concat(g.hits, ", ") }
		end

		if #list == 0 then
			rows[#rows + 1] = { name = T("None"), dim = true }
		end
	end

	return rows
end

-- While you're dead this round and at the round's end (next to the round board), until the next round starts.
function pvp.damageCardUp()
	local c = coop()
	local me = c and c.players[1]

	return pvp.match and me and game.worldObject and (pvp.showing or me.dead) and not pvp.kitCardUp()
end

function pvp.drawDamage()
	local c = coop()

	if not pvp.damageCardUp() then
		return
	end

	-- The vest this player wore this round (a dead player's copy may have dropped it: then the kit's).
	local p = c.players[1]
	local vest = p and p.armor and p.armor.hudIcon
	local kitVest = pvp.gunfight() and pvp.kitShown and pvp.kitShown.armor
	local ad = kitVest and G.armor.registeredByID[kitVest]

	pvp.drawCard(T(pvp.modeDef().respawns and "LAST LIFE: DAMAGE TAKEN" or "DAMAGE TAKEN"), pvp.damageRows(c.net.session.myId()), quadArt(vest or (ad and ad.hudIcon)))
end

function pvp.armPlayer()
	local c = coop()
	local p = c and c.players[1]

	-- Our own clock: game.levelTime stays at 0.5 on some maps in a match (Warehouse Complex), so nobody got the
	-- starter pistol there.
	if not (p and pvp.match) or p.dead or p.pvpArmed or now() - (pvp.loadedAt or 0) < 2 then
		return
	end

	local function count()
		local weps = p.getWeapons and p:getWeapons()

		return weps and #weps or 0
	end

	if count() > 0 then
		p.pvpArmed = true

		return
	end

	-- Only the starter. The map's own start kit (cfg:giveLoadout) put a Mini Uzi in hand on some maps.
	pvp.giveGun(p, STARTER)

	local e = pvp.entry(c.net.session.myId())

	for id in pairs(e.guns or {}) do
		pvp.giveGun(p, id)
	end

	p.pvpArmed = true
	c.log.info("pvp: weapons " .. tostring(count()))
end

-- Health can hit 0 while the actor stays in the walking state (the death queue never
-- finishes them). Co-op then still counts them as alive, so a 3-player round never ends.
function pvp.finishDowns()
	local c = coop()

	if not c then
		return
	end

	local sp = c.net and c.net.players

	for _, p in ipairs(c.players.api.all()) do
		if (p.health or 0) > 0 then
			p.pvpDownTried = nil
		elseif not p.dead and p.health and p.health <= 0 and p._die and not p.pvpDownTried then
			p.pvpDownTried = true

			-- The gun in their hands hits the floor. Co-op does it in _die below (sp.deathDrop: lives are 0 in a
			-- match, so every down is final), with its mag, mods and an ammo box. Only an older co-op without
			-- that drops here. Only this machine's own player drops; a copy's drop is deleted by co-op.
			if not (sp and sp.deathDrop) and p == c.players[1] and p.weapon and p.dropWeapon then
				pcall(p.dropWeapon, p, p.weapon)
			end

			local was = sp and sp.applying

			if sp then
				sp.applying = true
			end

			local ok, err = pcall(p._die, p, {})

			if sp then
				sp.applying = was
			end

			if not ok then
				c.log.info("pvp: down failed " .. tostring(err))
			elseif p.dead then
				c.log.info("pvp: down")
			else
				c.log.info("pvp: still up at 0 hp")
			end
		end
	end
end

-- Players block each other in a match. Co-op keeps all players in one negative collision group (players.lua,
-- noPlayerCollision, every frame), and the other players on this screen are copies driven by their owner's input
-- plus a pull toward the reported spot. Real copy-vs-player contacts would let a copy shove this player and get
-- shoved and pulled back (jitter). Instead each live copy gets a kinematic circle at its spot that only this
-- screen's player collides with (playerActor.shouldCollide in install() turns the contact off for copies): Box2D
-- stops you there and nothing moves the copy. Every screen does this for its own player.
-- Category "invisible wall" (in the player's mask; bullets, knives and the mod's wall checks ignore it), mask
-- "player", group -22: not co-op's -21, so players still meet it by category/mask; blockers never meet each other.
local BLOCK_GROUP = -22
-- Copy states whose position follows the owner (co-op sync_players FOLLOW); vents, closets and climbs place it.
local BLOCK_STATES = { player_main_state = true, player_prone = true, player_carrying_body = true, player_grabbing_body = true }
pvp.blockers = {} -- copy -> { body = stand-in, ph = the physics world it lives in }

function pvp.clearBlockers()
	for p, b in pairs(pvp.blockers) do
		if not b.body:isDestroyed() then
			pcall(b.body.destroy, b.body)
		end

		pvp.blockers[p] = nil
	end
end

-- ponytail: off until pvp_collide_knife.py passes (0.1.21 test: the host never got closer than 139 to the joiner).
pvp.COLLIDE = false

function pvp.syncBlockers()
	local c = coop()
	local ph = game.worldObject and game.worldObject:getPhysics()

	if not (pvp.COLLIDE and c and ph) then
		return pvp.clearBlockers()
	end

	local live = {}

	for _, p in ipairs(c.players.api.remotes()) do
		local body = p.body

		if body and not body:isDestroyed() and not p.dead and BLOCK_STATES[p.state and p.state.id] then
			live[p] = true

			local b = pvp.blockers[p]

			local shape = p.fixture and p.fixture:getShape()
			local r = shape and shape.getRadius and shape:getRadius() or BODY - 3

			-- A new one when the player's size changed (Roguelike's Huge).
			if b and (b.ph ~= ph or b.body:isDestroyed() or b.r ~= r) then
				pcall(b.body.destroy, b.body)
				b = nil
			end

			if not b then
				local lp = G.love.physics
				local nb = lp.newBody(ph, body:getX(), body:getY(), "kinematic")

				lp.newFixture(nb, lp.newCircleShape(r), 1):setFilterData(world.PHYS_CATEGORIES.INVISIBLEWALL, world.PHYS_CATEGORIES.PLAYER, BLOCK_GROUP)
				b = { body = nb, ph = ph, r = r }
				pvp.blockers[p] = b
			end

			b.body:setPosition(body:getX(), body:getY())
		end
	end

	for p, b in pairs(pvp.blockers) do
		if not live[p] then
			if not b.body:isDestroyed() then
				pcall(b.body.destroy, b.body)
			end

			pvp.blockers[p] = nil
		end
	end
end

function pvp.knifeContacts(c)
	if not pvp.flying then
		return
	end

	local t = now()

	for k, since in pairs(pvp.flying) do
		if since == true then
			since = t
			pvp.flying[k] = t
		end

		if k.collided or k.REMOVED or not k.z or k.z <= 0 or t - since > 3 then
			pvp.flying[k] = nil
		elseif not k.body then
			-- Not physical (yet): onCollide indexes self.body ("knife hits player: 'body' a nil value").
			if not pvp.knifeNoBodyLogged then
				pvp.knifeNoBodyLogged = true
				c.log.info("pvp: tracked knife has no body yet (z " .. tostring(k.z) .. ", id " .. tostring(k.getID and k:getID()) .. ")")
			end
		else
			for _, p in ipairs(c.players.api.all()) do
				local r = (p.hitboxW or 38) * 0.5 + 6
				local fx = p.fixture or (p.getFixture and p:getFixture())

				if p ~= k.thrower and not p.dead and fx and (p.x - k.x) ^ 2 + (p.y - k.y) ^ 2 <= r * r then
					pvp.flying[k] = nil
					c.log.guard("knife hits player", k.onCollide, k, fx)

					break
				end
			end
		end
	end
end

--@iv2 start
function pvp.tick()
	local c = coop()
--@iv2 end
--@iv3 start
-- IV3 aims a shot down only at an aim target (an AIMABLE object under the cursor while aiming: goons). Players aren't
-- one, so every shot at a player flew flat at chest height and passed over a prone one: prone players couldn't be hit
-- by anyone standing (Tim, 2026-12-02). In a live round every enemy (not your own team) is an aim target on this
-- screen, like a goon: aim at them and the shot goes down to their height. Off again between rounds and after a match.
local function setAimable(p, on)
	local w = G.game.worldObject

	if p.pvpAimWorld ~= w then
		p.pvpAimable, p.pvpAimWorld = nil, w
	end

	if on == (p.pvpAimable == true) then
		return
	end

	if on then
		p.aimableQuadTree = w and w.getAimableObjectQuadTree and w:getAimableObjectQuadTree()

		if p.aimableQuadTree and p.makeAimable then
			p:makeAimable()
			p.pvpAimable = true
		end
	else
		if p.makeUnaimable then
			p:makeUnaimable()
		end

		p.pvpAimable = nil
	end
end

function pvp.updateAimTargets(c)
	local me = c.players[1]
	local live = pvp.match and pvp.phase == "live"
	local myN = c.net.session.myId()

	for _, p in ipairs(c.players.api.all()) do
		if p ~= me then
			setAimable(p, live and up(p) and not pvp.sameTeam(myN, c.players.api.netId(p)) or false)
		end
	end
end

-- An aim target is aimed at where it stands (the game's playerActor.getAimPos is the player's own aim point).
if playerActor.pvpAimPos == nil then
	local origAimPos = playerActor.getAimPos

	playerActor.pvpAimPos = origAimPos
	playerActor.getAimPos = function(self, ...)
		if self.pvpAimable then
			return self.x, self.y
		end

		return origAimPos(self, ...)
	end
end

function pvp.tick()
	local c = coop()

	if c then
		c.log.guard("pvp aim targets", pvp.updateAimTargets, c)
	end
--@iv3 end

	if not (c and pvp.match) then
		return
	end

	local me = c.players[1]
	local t = now()

	pvp.knifeContacts(c)

	for _, p in ipairs(c.players.api.all()) do
		if p ~= me and not p.pvpNoCone then
			p.pvpNoCone = true
			--@iv2 start
			c.log.guard("pvp cone off", p.disableViewCone, p)
			--@iv2 end
			--@iv3 start
			-- IV3: no per-player cone light, a flag instead (disableViewCones / enableViewCones)
			c.log.guard("pvp cone off", p.disableViewCone or p.disableViewCones, p)
			--@iv3 end
		end
	end

	-- Ghost-kill trace: a player seen dead on this screen and alive again in the same round (a kill the victim's own
	-- machine didn't agree with). Round resets bring everyone back with full health, so only a live round counts.
	for _, p in ipairs(c.players.api.all()) do
		if p.dead then
			p.pvpSeenDead = true
		elseif p.pvpSeenDead then
			p.pvpSeenDead = nil

			if pvp.phase == "live" and not pvp.modeDef().respawns then
				c.log.info(string.format("pvp: P%s alive again mid-round (hp %.0f)", tostring(c.players.api.netId(p)), p.health or -1))
			end
		end
	end

	if me and not me.dead then
		local h = pvp.hist

		h[#h + 1] = { t = t, x = me.x, y = me.y }

		local cut = t - (LEAD_MAX + 0.1)

		while h[1] and h[1].t < cut do
			table.remove(h, 1)
		end
	end

	-- All round: a script can spawn NPCs or lock a door at any time. Items only right after the (re)load.
	-- stripUntil is set once the map is in and the spawn spots are taken (they come from the NPCs).
	if pvp.stripUntil and t - (pvp.strippedAt or 0) > 0.5 then
		pvp.strippedAt = t
		pvp.strip(pvp.stripUntil and t < pvp.stripUntil, true)
	end

	pvp.place()
	pvp.hookMoney()
	pvp.hookShop()
	pvp.guardLoadDraw()
	pvp.finishDowns()
	pvp.syncBlockers()
	pvp.checkRound()

	-- Nobody moves until every connected player is in the level, the loadout is closed, and the countdown ends.
	if pvp.phase ~= "count" and pvp.phase ~= "live" and pvp.everyoneHere() then
		pvp.phase = "kits"
	end

	-- No shop: co-op's "new player" loadout screen never opens (that's the shop's way in). Gunfight: a player who
	-- spawns mid-round (joined late, or respawned by co-op) gets the round's kit right away.
	if not pvp.shop() and c.net.players then
		c.net.players.menuPending = nil
	end

	if pvp.gunfight() then
		local lsm = G.loadoutSelectionMenu

		if pvp.phase == "live" and pvp.kit and me and not me.dead and not me.pvpKit and pvp.loadingClear() then
			if lsm and lsm.loadoutMenuOpen and lsm.cancel then
				pcall(lsm.cancel, lsm)
			end

			pvp.giveKit(me, pvp.kit)
			me.pvpKit = true
			pvp.sendLoadout(me)
			c.log.info("pvp: mid-round kit")
		end
	end

	if pvp.phase == "kits" then
		pvp.openLoadout()
	elseif pvp.phase == "count" and pvp.countUntil and t >= pvp.countUntil then
		pvp.phase = "live"
		pvp.liveAt = now()
		pvp.released = nil
		pvp.ensureStarter(me)
		-- Everyone has reset and has their copies now: the kit sent at takeKit can land before the other side's reset
		-- (which then put back the saved loadout), so the host showed up without a gun there (playtest 2026-10-29).
		pvp.sendLoadout(me)
	end

	pvp.holdStill()
	pvp.zoneTick(me, t)
	pvp.flagTick(t)

	if pvp.modeDef().tick then
		pvp.modeDef().tick(c, me, t)
	end

	-- Co-op drops a joiner 32 units from whoever it copied. For the first seconds, put anyone that far off their spot back.
	-- Not once the round is live: Gunfight goes live ~4 s after the reset, and players kept being pulled back to their
	-- spawn until PLACE_FOR ran out (playtest 2026-10-29).
	if pvp.placeUntil and t < pvp.placeUntil and pvp.phase ~= "live" then
		for _, s in ipairs(pvp.asg or {}) do
			local p = c.players.api.actorFor(s.n)

			if p and (p.x - s.x) ^ 2 + (p.y - s.y) ^ 2 > 48 * 48 then
				p.pvpSpot = nil
			end
		end

		pvp.place()
	end

	if pvp.matchChoice and c.net.session.isHost() then
		pvp.matchChoiceTick()
	end

	pvp.statFlush()

	if pvp.resultAt and t >= pvp.resultAt and c.net.session.isHost() then
		pvp.resultAt = nil
		pcall(pvp.publishLast)
	end

	if pvp.lobbyAt and t >= pvp.lobbyAt and c.net.session.isHost() then
		pvp.endMatchNow()

		return
	end

	if pvp.resetAt and t >= pvp.resetAt and c.net.session.isHost() and game.worldObject and game.worldObject.beginReset then
		pvp.resetAt = nil
		pvp.reroll = true

		local id = mapId()
		local data = id and G.maps and G.maps.getData and G.maps:getData(id)
		local gameWon = false

		for _, n in ipairs(rosterIds()) do
			gameWon = gameWon or (pvp.entry(n).wins or 0) >= pvp.winsNeeded()
		end

		if data and data.regenerate == true and gameWon then
			-- A map that builds itself (PVP Tiles: regenerate = true in its map config) gets a new layout once someone
			-- has won the whole game (the round wipeIfWon resets money and wins): loaded again instead of reset.
			-- The joiners hear first, so their load starts a round too ("prld"). pvp.starting keeps the loadMap hook
			-- from ending the match. The spot caches belong to the old layout: players were put on the first
			-- layout's spawn spots, which on a new layout can be outside the map.
			pvp.pool, pvp.flagPool = nil, nil
			pvp.roundReload = true
			c.net.session.send({ t = "prld", map = id }, true)
			c.log.info("pvp: new round, reloading " .. tostring(id) .. " for a new layout")
			pvp.starting = true

			local ok, err = pcall(G.game.loadMap, id)

			pvp.starting = false

			if not ok then
				pvp.roundReload = nil
				c.log.info("pvp: round reload failed, resetting instead: " .. tostring(err))
				pcall(game.worldObject.beginReset, game.worldObject)
			end
		else
			pcall(game.worldObject.beginReset, game.worldObject)
		end
	end
end

function pvp.report()
	local c = coop()
	local w = game.worldObject
	local lines = {}
	local function add(s)
		lines[#lines + 1] = s
	end

	add("ver=" .. VERSION)
	add("match=" .. tostring(pvp.match))
	add("mode=" .. tostring(pvp.mode))
	add("map=" .. tostring(mapId()))
	add("npcs=" .. tostring(w and w.getNPCs and #w:getNPCs() or -1))

	local locked = 0

	for _, o in ipairs(w and w.objects or {}) do
		if DOOR[o.class] and o.locked then
			locked = locked + 1
		end
	end

	add("locked=" .. locked)
	add("scale=" .. tostring(camera and camera.scaleX))

	if pvp.asg then
		for _, s in ipairs(pvp.asg) do
			local p = c and c.players.api.actorFor(s.n)
			local px, py = p and p.x or -1, p and p.y or -1

			add(string.format("spot p%d -> %d,%d at %d,%d dead=%s", s.n, s.x, s.y, px, py, tostring(p and p.dead)))
		end
	end

	for key, amt in pairs(pvp.ledger) do
		add("dmg " .. key .. " " .. tostring(math.floor(amt + 0.5)))
	end

	local me = c and c.players[1]

	add(string.format("me hp=%s weapons=%s outlines=%s", tostring(me and me.health), tostring(me and me.weapons and #me.weapons),
		tostring(c and c.rules and c.rules.outlines)))

	local miss = { dmg = 100, ox = (me and me.x or 0) + 600, oy = me and me.y or 0, ax = (me and me.x or 0) + 900, ay = me and me.y or 0 }

	add("chipAgree=" .. tostring(me and pvp.agree(miss)))
	local pid = c and c.agent and c.agent.pid or 0

	G.love.filesystem.write("pvp_state_" .. tostring(pid) .. ".txt", table.concat(lines, "\n"))
end

local function attackerId(attacker)
	local c = coop()
	local api = c and c.players and c.players.api

	if not api then
		return nil
	end

	if api.isCoopPlayer(attacker) then
		return api.netId(attacker)
	end

	if type(attacker) ~= "table" then
		return nil
	end

	if api.isCoopPlayer(attacker.owner) then
		return api.netId(attacker.owner)
	end

	if api.isCoopPlayer(attacker.thrower) then
		return api.netId(attacker.thrower)
	end
end

local function purseKey(n)
	local c = coop()
	local sid = c and c.net.session.playerKey(n)

	if sid and sid ~= "" then
		return tostring(sid)
	end

	return "slot" .. tostring(n)
end

function pvp.wipePurse()
	pvp.purse = {}
	pvp.scored = nil
	pvp.didReset = false
end

function pvp.loadPurse()
	if pvp.purse then
		return
	end

	pvp.purse = {}

	local ok, data = pcall(G.love.filesystem.read, "pvp_purse.txt")

	if not (ok and type(data) == "string") then
		return
	end

	for line in data:gmatch("[^\n]+") do
		local sid, money, wins, round, guns = line:match("^(%S+) (%d+) (%d+) (%d+) ?(.*)$")

		if sid then
			local owned = {}

			for id in tostring(guns or ""):gmatch("[^,]+") do
				owned[id] = true
			end

			pvp.purse[sid] = { money = tonumber(money), wins = tonumber(wins), round = tonumber(round), guns = owned }
		end
	end
end

function pvp.savePurse()
	local c = coop()

	if not (c and c.net.session.isHost()) then
		return
	end

	local lines = {}

	for sid, e in pairs(pvp.purse or {}) do
		local guns = {}

		for id in pairs(e.guns or {}) do
			guns[#guns + 1] = id
		end

		table.sort(guns)
		lines[#lines + 1] = string.format("%s %d %d %d %s", sid, e.money or 0, e.wins or 0, e.round or 1, table.concat(guns, ","))
	end

	table.sort(lines)
	pcall(G.love.filesystem.write, "pvp_purse.txt", table.concat(lines, "\n"))
end

function pvp.entry(n)
	pvp.loadPurse()

	local key = purseKey(n)
	local e = pvp.purse[key]

	if not e then
		e = { money = START_MONEY, wins = 0, round = 1, guns = {} }
		pvp.purse[key] = e
	end

	e.guns = e.guns or {}

	-- Old purses (pvp_purse.txt, prnd rows) can still list a gun that's out of PVP now (the EMPs).
	for id in pairs(NO_BUY) do
		e.guns[id] = nil
	end

	-- Always free: the starter pistol and its crappy ammo. Everything else is paid.
	e.guns[STARTER] = true
	e.guns["ammo:" .. STARTER_AMMO] = true

	return e
end

-- After round r ends, everyone is paid 500 + 250*r (750, 1000, 1250, ...). Round 1 starts on 1000.
-- A kill pays nothing. Five wins is announced here and the purse resets when the next round starts.
function pvp.scoreRound(winN)
	if pvp.scored then
		return
	end

	pvp.scored = true
	pvp.didReset = false
	pvp.loadPurse()

	local c = coop()
	local ids = rosterIds()
	local round = pvp.entry(ids[1]).round or 1
	local pay = 500 + 250 * round

	winN = tonumber(winN)

	for _, n in ipairs(ids) do
		local e = pvp.entry(n)

		e.money = (e.money or 0) + pay
		e.round = round + 1

		if n == winN or (winN and winN > 0 and pvp.sameTeam(n, winN)) then
			e.wins = (e.wins or 0) + 1
		end
	end

	for _, n in ipairs(ids) do
		if (pvp.entry(n).wins or 0) >= pvp.winsNeeded() then
			pvp.champion = n
		end
	end

	-- The purse stays through the win screen. It goes back to round 1 when the next round starts.
	if c then
		c.log.info(string.format("pvp: round %d paid %d champion=%s", round, pay, tostring(pvp.champion)))
	end

	pvp.savePurse()
end

-- Teams with everyone on one team: nobody to beat, so no round end and no round board (it would end the moment it
-- went live).
function pvp.oneTeam()
	local c = coop()

	if pvp.teamCount() < 2 or not c then
		return false
	end

	local first

	for _, p in ipairs(c.players.api.all()) do
		local t = pvp.teamOf(c.players.api.netId(p))

		first = first or t

		if t ~= first then
			return false
		end
	end

	return true
end

function pvp.livingCount()
	local c = coop()
	local n, who = 0, nil

	local pending = pvp.modeDef().pending

	-- pending(p): a dead player the mode brings back this round (Roguelike's Phoenix) still counts.
	-- Teams: n counts teams with someone standing, so the round ends when one team is left.
	local sides = {}

	for _, p in ipairs(c and c.players.api.all() or {}) do
		if up(p) or (pending and pending(p)) then
			local t = pvp.teamOf(c.players.api.netId(p))

			if not (t and sides[t]) then
				n = n + 1
			end

			if t then
				sides[t] = true
			end

			who = p
		end
	end

	return n, who
end

function pvp.checkRound()
	local c = coop()

	-- A moment after the countdown released everyone. This waited for game.levelTime >= 4, which stays at 0.5
	-- on some maps in a match (Warehouse Complex): the round was never scored and no winner was shown.
	if not (c and pvp.match and pvp.phase == "live") or pvp.scored or now() - (pvp.liveAt or 0) < 1 then
		pvp.endsAt = nil

		return
	end

	if #c.players.api.all() < 2 or pvp.modeDef().respawns then
		return
	end

	if pvp.oneTeam() then
		return
	end

	local n, who = pvp.livingCount()

	if n >= 2 then
		return
	end

	if not c.net.session.isHost() then
		return
	end

	-- Counted again every frame until DRAW_WINDOW is up: the survivor going down meanwhile leaves nobody, a draw.
	pvp.endsAt = pvp.endsAt or now() + DRAW_WINDOW

	if now() < pvp.endsAt then
		return
	end

	pvp.endRound(who and c.players.api.netId(who) or 0)
end

-- Host: the round goes to `win` (0 = draw); everyone hears it in "prnd".
function pvp.endRound(win)
	local c = coop()

	pvp.roundWin = win
	pvp.scoredAt = now()
	pvp.scoreRound(win)
	pvp.statRound(win)

	local rows = {}

	for _, n in ipairs(rosterIds()) do
		local e = pvp.entry(n)
		local guns = {}

		for id in pairs(e.guns or {}) do
			guns[#guns + 1] = id
		end

		table.sort(guns)
		rows[#rows + 1] = { n = n, money = e.money, wins = e.wins, round = e.round, guns = table.concat(guns, ",") }
	end

	-- The match is won: nothing moves on until the host picks Continue or Restart (the next kit depends on it).
	local hold = pvp.champion ~= nil
	-- The host asked for the lobby after this round: no next round, no Continue/Restart; tick ends the match.
	local toLobby = pvp.backToLobbyAfterRound == true

	if pvp.modeDef().nextKit and not hold and not toLobby then
		pvp.modeDef().nextKit()
	end

	c.net.session.send({ t = "prnd", win = win, reset = pvp.didReset and true or nil, rows = rows, next = NEXT_ROUND,
		kit = pvp.kit, hold = hold and 1 or nil, bonus = pvp.winsBonus, lobby = toLobby and 1 or nil }, true)

	if toLobby then
		pvp.matchChoice, pvp.resetAt, pvp.nextAt = nil, nil, nil
		pvp.lobbyAt = now() + pvp.LOBBY_AFTER
	elseif hold then
		pvp.matchChoice, pvp.resetAt, pvp.nextAt = true, nil, nil
		-- The match-end scoreboard and pvp.lastResult: a second from now, when the joiners' shots of this round
		-- ("pstat", sent as they hear prnd) are in.
		pvp.resultAt = now() + 1
	else
		pvp.resetAt = now() + NEXT_ROUND
		pvp.nextAt = pvp.resetAt
	end
end

-- Host, the match is won. "continue": CONTINUE_WINS more wins to the same game, cards and wins kept. "restart": a new
-- game, as a match win always was (pvp.wipeIfWon when the next round starts, the mode's nextKit for the rest).
function pvp.matchChoose(kind)
	local c = coop()

	if not (c and pvp.matchChoice and c.net.session.isHost()) then
		return
	end

	-- The result not sent yet (picked within a second of the win): now, before the stats go.
	if pvp.resultAt then
		pvp.resultAt = nil
		pcall(pvp.publishLast)
	end

	-- "lobby": everyone back to the main menu, lobby open (it shows the result). "next": a new match on a random map,
	-- this match's rules. Both end this match; the choice stays up if they can't.
	if kind == "lobby" then
		pvp.backToLobby()

		return
	elseif kind == "next" then
		if pvp.rematchRandomMap() then
			pvp.matchChoice, pvp.boardResult = nil, nil
		end

		return
	end

	pvp.matchChoice, pvp.boardResult = nil, nil

	if kind == "continue" then
		pvp.winsBonus = (pvp.winsBonus or 0) + CONTINUE_WINS
		pvp.champion = nil
	else
		-- Restart (the Rematch button) is a new game on this map: the result went out above, the stats start over
		-- (joiners: pchs).
		pvp.statReset()
	end

	-- A Rematch keeps pvp.champion through nextKit (Roguelike wipes the cards on it), then drops it so round 1 doesn't
	-- say "WINS THE MATCH".
	if pvp.modeDef().nextKit then
		pvp.modeDef().nextKit()
	end

	pvp.champion = nil

	c.net.session.send({ t = "pchs", cont = kind == "continue" and 1 or nil, bonus = pvp.winsBonus, kit = pvp.kit, next = CHOICE_NEXT }, true)
	pvp.resetAt = now() + CHOICE_NEXT
	pvp.nextAt = pvp.resetAt
	c.log.info("pvp: match " .. tostring(kind) .. ", first to " .. pvp.winsNeeded())
end

-- Host: the two buttons' clicks. Over the HUD's draw they share the screen's coordinates (drawMatchChoice).
function pvp.matchChoiceTick()
	local down = G.love.mouse.isDown(1)
	local hit = down and not pvp.matchChoiceDown

	pvp.matchChoiceDown = down

	-- Hidden under a co-op window (render.onFrameFinished): its clicks belong to that window.
	local c = coop()

	if c and c.menu and c.menu.isOpen and c.menu.isOpen() then
		return
	end

	if not (hit and pvp.matchRects) then
		return
	end

	local mx, my = G.love.mouse.getPosition()

	for _, r in ipairs(pvp.matchRects) do
		if mx >= r.x and mx <= r.x + r.w and my >= r.y and my <= r.y + r.h then
			pvp.matchChoose(r.kind)

			return
		end
	end
end

function pvp.drawMatchChoice()
	local c = coop()
	local L = layoutOf()

	pvp.matchRects = nil

	if not (pvp.matchChoice and c and L and c.net.session.isHost()) then
		return
	end

	local g = G.love.graphics
	local depth = g.getStackDepth()
	local rects = {}

	pcall(function()
		g.push("all")
		g.origin()
		g.setCanvas()
		g.setShader()
		g.setScissor()
		g.setStencilTest()
		g.setBlendMode("alpha")

		local sw, sh = g.getDimensions()
		local k = L.k()
		-- Continue keeps this game going; Rematch (Restart) is a new game here; Next map a new match elsewhere.
		local buttons = { { kind = "continue", text = T("Continue: first to %d", pvp.winsNeeded() + CONTINUE_WINS) },
			{ kind = "restart", text = T("Rematch") }, { kind = "next", text = T("Next map") }, { kind = "lobby", text = T("Back to lobby") } }
		local bw, bh, gap = 220 * k, 44 * k, 16 * k

		bw = math.min(bw, (sw - gap * 5) / #buttons)

		-- Under the scoreboard (pvp.drawResult) when it is up.
		local x0, y = (sw - bw * #buttons - gap * (#buttons - 1)) / 2, math.min(sh - bh - gap, math.max(sh * 0.62, (pvp.boardResult and pvp.boardBottom or 0) + gap))
		local mx, my = G.love.mouse.getPosition()

		for i, b in ipairs(buttons) do
			local x = x0 + (i - 1) * (bw + gap)
			local over = mx >= x and mx <= x + bw and my >= y and my <= y + bh

			rects[#rects + 1] = { x = x, y = y, w = bw, h = bh, kind = b.kind }
			L.panel(x, y, bw, bh, over and 1 or 0.8)
			L.label(b.text, x, y + (bh - L.labelHeight(b.text, k, bw)) / 2, bw, k, over and "gold" or "white", "centre", 1)
		end

		g.pop()
	end)

	while g.getStackDepth() > depth do
		g.pop()
	end

	pvp.matchRects = rects
end

-- The "press any key" screen is still a drawn layer after isActive() goes false. Opening the
-- loadout on top of it, then closing that menu, called hide() from inside the loading screen's
-- own draw. hide() cleared the coroutine and the next line, coroutine.status, crashed.
-- Only active during a PVP match; endMatch restores the original draw so campaign loads stay clean.
function pvp.guardLoadDraw()
	local ls = G.loadingScreen

	if not pvp.match or not ls or not ls.draw then
		return
	end

	if ls.pvpDraw == pvp then -- pvp, not true: see hookMoney
		return
	end

	ls.pvpOrigDraw = ls.draw
	ls.pvpDraw = pvp

	function ls.draw(self, ...)
		local orig = self.pvpOrigDraw

		if not pvp.match then
			if orig then
				return orig(self, ...)
			end

			return
		end

		if type(self.loadingCoroutine) ~= "thread" then
			local lr = G.layerRenderer

			if lr and lr.removeLayer then
				pcall(lr.removeLayer, lr, self)
			end

			return
		end

		return orig(self, ...)
	end
end

function pvp.unguardLoadDraw()
	local ls = G.loadingScreen

	if not ls or not ls.pvpDraw then
		return
	end

	if ls.pvpOrigDraw then
		ls.draw = ls.pvpOrigDraw
	end

	ls.pvpDraw = nil
	ls.pvpOrigDraw = nil
end

function pvp.loadingClear()
	local ls = G.loadingScreen

	if not ls or type(ls.loadingCoroutine) ~= "thread" then
		return true
	end

	-- Still building the map. The finished screen can be dismissed from this tick, which is
	-- outside its draw.
	if ls.finished and ls.attemptGoToGame then
		pcall(ls.attemptGoToGame, ls)
	end

	return false
end

function pvp.everyoneHere()
	local c = coop()

	if not (c and pvp.loadingClear()) then
		return false
	end

	local ids = rosterIds()

	if #ids < 1 then
		return false
	end

	for _, n in ipairs(ids) do
		if not c.players.api.actorFor(n) then
			return false
		end
	end

	return true
end

function pvp.holdStill()
	local c = coop()
	local me = c and c.players[1]
	local world = c and c.net and c.net.world

	if pvp.phase == "live" then
		if world then
			world.ffOffUntil = 0
		end

		if me and not me.dead and not pvp.released and me.setInputState then
			pvp.released = true
			pcall(me.setInputState, me, true)
		end

		return
	end

	pvp.released = nil

	if me and not me.dead then
		if me.setInputState then
			pcall(me.setInputState, me, false)
		end

		if me.setLinearVelocity then
			pcall(me.setLinearVelocity, me, 0, 0)
		end
	end
end

function pvp.syncMoney()
	local c = coop()

	if not c then
		return
	end

	local e = pvp.entry(c.net.session.myId())

	if c.net.session.isHost() then
		pvp.savePurse()
	else
		c.net.session.send({ t = "pmoney", money = e.money }, true)
	end
end

-- Five wins is announced on the board. The purse, the locks and the count clear when the next round starts.
-- Round wins that take the match: WINS, plus CONTINUE_WINS each time the host chose to continue (Tim 2026-11-08).
-- pvp.wins: the match's, from pvp.opts.wins at its start (host) or prst/pspawn (joiners); WINS from an older host.
function pvp.winsNeeded()
	return (pvp.wins or WINS) + (pvp.winsBonus or 0)
end

-- Every mode counts round wins to the match: Gun Game's round is one finished ladder (the knife kill), so it is
-- first to N ladders too. A mode with noWins = true would hide the lobby's wins slider.
function pvp.modeUsesWins(id)
	local md = pvp.modes[id or ""]

	return md ~= nil and not md.noWins
end

function pvp.wipeIfWon()
	local hit = false

	for _, n in ipairs(rosterIds()) do
		if (pvp.entry(n).wins or 0) >= pvp.winsNeeded() then
			hit = true
		end
	end

	if not hit then
		return
	end

	for _, n in ipairs(rosterIds()) do
		local e = pvp.entry(n)

		e.money, e.wins, e.round, e.guns, e.kit = START_MONEY, 0, 1, {}, nil
		e.guns[STARTER] = true
		e.guns["ammo:" .. STARTER_AMMO] = true
	end

	pvp.champion, pvp.winsBonus = nil, nil
	pvp.savePurse()
end

function pvp.markReady()
	local c = coop()

	if not (c and pvp.match and pvp.phase == "kits") then
		return
	end

	local lsm = G.loadoutSelectionMenu
	local e = pvp.entry(c.net.session.myId())

	if lsm and lsm.saveLoadout and pvp.shop() then
		local ok, kit = pcall(lsm.saveLoadout, lsm)

		if ok and type(kit) == "table" then
			e.kit = kit
		end
	end

	pvp.ready = pvp.ready or {}
	pvp.ready[c.net.session.myId()] = true

	if not c.net.session.isHost() then
		c.net.session.send({ t = "pready" }, true)
	end

	pvp.tryCount()
end

function pvp.tryCount()
	local c = coop()

	if not (c and c.net.session.isHost()) or pvp.phase ~= "kits" then
		return
	end

	local waiting = {}

	for _, n in ipairs(rosterIds()) do
		if not pvp.ready[n] then
			waiting[#waiting + 1] = n
		end
	end

	-- Everyone who already picked sees who they're waiting for.
	if #waiting > 0 then
		pvp.waiting = waiting
		c.net.session.send({ t = "pwait", ids = waiting }, true)

		return
	end

	pvp.waiting = nil
	pvp.phase = "count"
	pvp.countUntil = now() + 3
	pvp.zone = (pvp.shop() or pvp.modeDef().zone) and pvp.pickZone() or nil

	if pvp.zone then
		pvp.zone.start = pvp.countUntil
	end

	c.net.session.send({ t = "pcount", zone = pvp.zone }, true)
	c.log.info("pvp: countdown")
end

function pvp.fitStarterAmmo(gun)
	if not (gun and gun.getID and gun:getID() == STARTER) then
		return
	end

	if gun.setAmmoTypeList then
		pcall(gun.setAmmoTypeList, gun, { STARTER_AMMO })
	end

	if gun.setAmmoType then
		pcall(gun.setAmmoType, gun, STARTER_AMMO)
	end

	if gun.maxOutAmmo then
		pcall(gun.maxOutAmmo, gun)
	end
end

function pvp.giveGun(p, id)
	if not (p and p.addWeapon and weapons and weapons.instantiate) then
		return
	end

	local have = p.getWeapons and p:getWeapons()

	if have then
		for _, w in ipairs(have) do
			if w.getID and w:getID() == id then
				pvp.fitStarterAmmo(w)

				return
			end
		end
	end

	local ok, gun = pcall(weapons.instantiate, weapons, id)

	if ok and gun then
		pvp.fitStarterAmmo(gun)
		pcall(p.addWeapon, p, gun, false, nil, nil, true)

		if gun.maxOutAmmo then
			pcall(gun.maxOutAmmo, gun)
		end
	end
end

-- Empty kit: the .22 pistol. Always force its crappy ammo if they kept it.
function pvp.ensureStarter(p)
	if not p or p.dead then
		return
	end

	local weps = p.getWeapons and p:getWeapons() or {}

	-- A map's own start kit can hand out an EMP (iv2_map0's disruptor).
	for i = #weps, 1, -1 do
		local w = weps[i]

		if w.getID and NO_BUY[w:getID()] and p.removeWeapon then
			if pcall(p.removeWeapon, p, w) and w.remove then
				pcall(w.remove, w)
			end
		end
	end

	weps = p.getWeapons and p:getWeapons() or {}

	if #weps == 0 then
		pvp.giveGun(p, STARTER)
		weps = p.getWeapons and p:getWeapons() or {}
	end

	for _, w in ipairs(weps) do
		pvp.fitStarterAmmo(w)
	end
end

function pvp.gunfight()
	return pvp.match == true and pvp.mode == "gunfight"
end

-- The current mode's entry (gamemodes/*.lua); {} outside a match. Optional hooks: rollKit() (host, at the match start;
-- the result travels as pvp.kit), nextKit() (host, when a round is scored), takeKit() (the "kits" phase instead of
-- the loadout menu), tick(c, me, t), draw(), onKill(by, vic, w) (every screen, every kill). respawns = true: no
-- last-one-standing round end.
function pvp.modeDef()
	return pvp.match and pvp.modes[pvp.mode] or {}
end

-- Showdown is the only mode with money and the loadout menu.
function pvp.shop()
	return pvp.match == true and pvp.mode == "classic"
end

-- Modded and DLC gear in random kits: only what every player in the match has. Each machine tells the host what it
-- has beyond the base game ("pgear", ids only); the host rolls base gear plus the ids every report shares. Anyone who
-- hasn't reported (yet) keeps the kit base-only, so a joiner can always build it.
--   pgear (reliable, player -> host): { g = "id,id,...", m = "id,id,..." } guns / attachments not in the base game
pvp.gearOf = {}

function pvp.extraGear()
	local g, m = {}, {}

	for id in pairs(weapons.registeredByID or {}) do
		--@iv2 start
		if not BASE_GUN[id] and id ~= "rogue" then
		--@iv2 end
		--@iv3 start
		if not BASE_GUN[id] and not id:find("^rogue") then -- the Rogue's guns are this mod's own, never in other modes
		--@iv3 end
			g[#g + 1] = id
		end
	end

	for id in pairs(weapons.registeredModsByID or {}) do
		if not BASE_MOD[id] then
			m[#m + 1] = id
		end
	end

	table.sort(g)
	table.sort(m)

	return table.concat(g, ","), table.concat(m, ",")
end

local function idSet(s)
	local t = {}

	for id in tostring(s or ""):gmatch("[^,]+") do
		t[id] = true
	end

	return t
end

-- Host: the non-base guns and attachments every player in the roster has.
function pvp.sharedGear()
	local c = coop()
	local g, m = pvp.extraGear()
	local guns, mods = idSet(g), idSet(m)
	local me = c and c.net.session.myId()

	for _, n in ipairs(rosterIds()) do
		if n ~= me then
			local r = pvp.gearOf[n]

			if not r then
				return {}, {}
			end

			for id in pairs(guns) do
				guns[id] = r.g[id] or nil
			end

			for id in pairs(mods) do
				mods[id] = r.m[id] or nil
			end
		end
	end

	return guns, mods
end

-- Every screen: may this attachment be used in a match? Base game, or one every player has (the host's
-- pvp.sharedGear, sent to everyone as "pshared"). Showdown's shop locks the rest: a joiner's own mods used to show up
-- (and be bought) although the host and others didn't have them.
--   pshared (reliable, host -> all): { m = "id,id,..." } non-base attachments every player has
function pvp.modAllowed(id)
	return id == nil or BASE_MOD[id] or (pvp.sharedMods and pvp.sharedMods[id]) or false
end

-- Host, for pvp.rollKit: the shop's guns (base game, buyable, plus shared modded ones), the three vests, attachments
-- per gun (base game plus shared modded ones). cat: a modded gun's weapon category (Gun Game sorts it into a tier).
function pvp.kitPool()
	local types = weapons.TYPES
	local pool = { primary = {}, secondary = {}, gadget = {}, armor = {}, mods = {}, cat = {} }
	local sharedGuns, sharedMods = pvp.sharedGear()
	local ids = {}

	for id in pairs(BASE_GUN) do
		ids[#ids + 1] = id
	end

	for id in pairs(sharedGuns) do
		ids[#ids + 1] = id
		pool.cat[id] = weapons.registeredByID[id] and weapons.registeredByID[id].category
	end

	for _, id in ipairs(ids) do
		local data = weapons.registeredByID[id]
		local list = data and not NO_BUY[id] and id ~= "empty_mag" and id ~= "preview_weapon"
			and not id:find("^cutscene_") and not rawget(data, "BASE")
			and (data.type == types.PRIMARY and pool.primary or data.type == types.SECONDARY and pool.secondary
				or data.type == types.GADGET and pool.gadget)

		if list then
			list[#list + 1] = id

			local slots = {}

			for _, s in ipairs(type(data.selectableMods) == "table" and data.selectableMods or {}) do
				local ok = {}

				for _, m in ipairs(type(s) == "table" and type(s.mods) == "table" and s.mods or {}) do
					if BASE_MOD[m] or sharedMods[m] then
						ok[#ok + 1] = m
					end
				end

				if #ok > 0 then
					slots[#slots + 1] = ok
				end
			end

			pool.mods[id] = slots
		end
	end

	for id in pairs(ARMOR_PRICE) do
		pool.armor[#pool.armor + 1] = id
	end

	for _, k in ipairs({ "primary", "secondary", "gadget", "armor" }) do
		table.sort(pool[k])
	end

	return pool
end

-- Like the loadout menu's giveLoadoutToPlayer: empty hands, the vest, then each gun with its attachments and full ammo.
function pvp.giveKit(p, kit)
	pcall(p.removeWeapons, p)
	pcall(p.clearAmmo, p)

	local vest = kit.armor and ARMOR_PRICE[kit.armor] and G.armor and select(2, pcall(G.armor.instantiate, kit.armor))

	pcall(p.setArmor, p, type(vest) == "table" and vest or nil)

	for _, it in ipairs(type(kit.items) == "table" and kit.items or {}) do
		local id = type(it) == "table" and it.id
		local ok, gun = false, nil

		-- The host only rolls what every player has (pvp.sharedGear); anything this machine lacks is skipped.
		-- A gun this machine lacks (joined after the roll without that mod): the starter instead of empty hands.
		if id and not weapons.registeredByID[id] and weapons.registeredByID[STARTER] then
			id = STARTER
		end

		if id and weapons.registeredByID[id] then
			ok, gun = pcall(weapons.instantiate, weapons, id)
		end

		if ok and gun and pcall(p.addWeapon, p, gun, true) then
			-- A mod whose requirement didn't get rolled (e.g. a suppressor without a threaded barrel) is skipped.
			for _, m in ipairs(type(it.mods) == "table" and it.mods or {}) do
				local okV, valid = pcall(gun.getModAddValidity, gun, m)

				if weapons.registeredModsByID[m] and okV and valid then
					pcall(gun.addMod, gun, weapons.initWeaponMod(m), nil, true)
				end
			end

			local okL, list = pcall(gun.getAmmoTypeList, gun)

			if it.ammo and okL and type(list) == "table" then
				for _, a in ipairs(list) do
					if a == it.ammo then
						pcall(gun.setAmmoType, gun, a)
					end
				end
			end

			for _, fn in ipairs({ "maxOutAmmo", "giveStartingAmmo", "verifyWeaponIcon" }) do
				if gun[fn] then
					pcall(gun[fn], gun)
				end
			end
		end
	end

	pcall(p.calculateGearNoise, p)
	pcall(p.postGiveLoadout, p)
end

-- What co-op's loadout menu sends on MENU_CLOSED (coop/net/sync_world.lua): the copies elsewhere load this player's
-- weapons. A kit given without the menu sent nothing, and co-op's inventory diff can skip it.
function pvp.sendLoadout(p)
	local c = coop()

	if not (c and p and not p.dead and p.saveInterLevelData) then
		return
	end

	local carry = {}

	if pcall(p.saveInterLevelData, p, carry) then
		c.net.session.send({ t = "loadout", data = carry }, true)
	end
end

-- The mission's name as the campaign menu shows it; parts of one mission share a name, so those keep their ID.
-- noSub: without the " - Made by X" (the lobby shows the maker as the map's source, pvp.mapSource).
function pvp.mapLabel(id, seen, noSub)
	local data = G.maps and G.maps:getData(id)
	local ok, name = pcall(function()
		return data and data:getMenuName()
	end)

	-- A map's config can credit its maker: subtitle = 'Made by ...'.
	local sub = not noSub and data and type(data.subtitle) == "string" and data.subtitle ~= "" and " - " .. data.subtitle or ""

	if not ok or type(name) ~= "string" or name == "" or name == id then
		return id .. sub
	end

	if seen[name] then
		return name .. " (" .. id .. ")" .. sub
	end

	seen[name] = true

	return name .. sub
end

-- Game modes live in gamemodes/<name>.lua. They share main.lua's locals through pvp.S (the mod's files share one
-- env, so PVP is visible to them; require re-runs a file each call, so each is required once, here).
PVP = pvp
-- In menu order; each file adds { id, label, lines = { menu lines } }. pvp.modes[id] = the same entry.
pvp.modes = {}

function pvp.modeOf(id)
	return pvp.modes[id] and id or "classic"
end

pvp.S = { CELL = CELL, DRAW_WINDOW = DRAW_WINDOW, rayBlocked = rayBlocked, rgbOf = rgbOf, ARMOR_PRICE = ARMOR_PRICE, BASE_GUN = BASE_GUN, FALLBACK_PRICE = FALLBACK_PRICE, G = G, NO_BUY = NO_BUY, PRICE = PRICE, STARTER = STARTER, T = T, coop = coop, gunArt = gunArt, layoutOf = layoutOf, nameOf = nameOf, now = now, quadArt = quadArt, roomAt = roomAt, rosterIds = rosterIds, up = up }

require("gamemodes/showdown")
require("gamemodes/gunfight")
require("gamemodes/gungame")
require("gamemodes/roguelike")
require("commands") -- chat commands for testing (/give, /restart, ...)

-- Host options for the next match, sent with "prst". Saved in pvp_options.txt (one "key value" per line).
-- hp: health multiplier (1-3 in 0.5 steps). wins: round wins that take the match (1-10). pol: player outlines in
-- matches. map: "random" or a map ID (pvp.play).
-- mode is always a PVP mode: a lobby set to the campaign (co-op's session.lobby) never writes it here.
-- rlg: Roguelike's allowed starting weapons, weapon ids joined by "," (gamemodes/roguelike.lua pvp.RL_GUNS).
-- teams: 0 = free for all, 2-4 teams. tdmg: teammates can hurt each other (only shown and used with teams on).
pvp.opts = { fog = false, mode = "classic", ric = false, hp = 1, pol = false, map = "random", wins = WINS, rlg = "rogue", teams = 0, tdmg = true }

-- A health multiplier from anywhere (option file, lobby, a peer's message): 1-3, snapped to 0.5.
function pvp.snapHp(v)
	v = tonumber(v) or 1

	return math.max(1, math.min(3, math.floor(v * 2 + 0.5) / 2))
end

-- 0 (free for all) or 2-4 teams.
function pvp.snapTeams(v)
	v = math.floor(tonumber(v) or 0)

	return v >= 2 and math.min(4, v) or 0
end

function pvp.snapWins(v)
	return math.max(1, math.min(10, math.floor((tonumber(v) or WINS) + 0.5)))
end

function pvp.loadOptions()
	local ok, data = pcall(G.love.filesystem.read, "pvp_options.txt")

	-- One line each: a custom map's ID is its file name and may hold spaces.
	for line in tostring(ok and data or ""):gmatch("[^\r\n]+") do
		local k, v = line:match("^(%a+) (.-)%s*$")

		if k == "fog" or k == "ric" or k == "pol" or k == "tdmg" then
			pvp.opts[k] = v == "1"
		elseif k == "teams" and tonumber(v) then
			pvp.opts.teams = pvp.snapTeams(v)
		elseif k == "mode" and pvp.modes[v] then
			pvp.opts.mode = v
		elseif k == "hp" and tonumber(v) then
			pvp.opts.hp = pvp.snapHp(v)
		elseif k == "wins" and tonumber(v) then
			pvp.opts.wins = pvp.snapWins(v)
		elseif k == "map" and v ~= "" then
			pvp.opts.map = v
		elseif k == "rlg" and v:match("^[%w_,]+$") then
			pvp.opts.rlg = v
		end
	end
end

function pvp.saveOptions()
	local o = pvp.opts

	pcall(G.love.filesystem.write, "pvp_options.txt", string.format("fog %d\nric %d\nmode %s\nhp %g\nwins %d\npol %d\nrlg %s\nteams %d\ntdmg %d\nmap %s\n",
		o.fog and 1 or 0, o.ric and 1 or 0, o.mode, o.hp, o.wins, o.pol and 1 or 0, o.rlg or "rogue", o.teams or 0,
		o.tdmg == false and 0 or 1, o.map))
end

-- The save folder isn't readable while mods load (read returns nothing), so the file is read on first use instead:
-- every option user (setOption, publishLobby, play) and a frame function call this. Done once a read returns the
-- file; while it doesn't (not readable yet, or no file), it tries again next time. Values set meanwhile were saved
-- (saveOptions), so the file read later holds them too: co-op's first-frame lobby (applyLobby -> setOption) lands on
-- top of the file's options either way.
function pvp.ensureOptions()
	if pvp.optsLoaded then
		return
	end

	local ok, data = pcall(G.love.filesystem.read, "pvp_options.txt")

	if ok and type(data) == "string" then
		pvp.optsLoaded = true
		pvp.loadOptions()
	end
end

pvp.ensureOptions()

do
	local c = coop()

	if c and c.frameFns then
		table.insert(c.frameFns, function()
			-- A few seconds of frames: with no file at all there is nothing to wait for (setOption still tries).
			if not pvp.optsLoaded and (pvp.optsTries or 0) < 300 then
				pvp.optsTries = (pvp.optsTries or 0) + 1
				pvp.ensureOptions()

				if pvp.optsLoaded then
					pvp.publishLobby()
				end
			end
		end)
	end
end

-- A map ID this machine can load. Map-editor saves (maps/*.gdsmap) can have no map data until loaded.
function pvp.hasMap(id)
	if type(id) ~= "string" then
		return false
	end

	local ok, d = pcall(function()
		return G.maps:getData(id)
	end)

	if ok and d ~= nil then
		return true
	end

	for _, m in ipairs(pvp.customMaps()) do
		if m.id == id then
			return true
		end
	end

	return false
end

-- Tim's PVP Tiles 2 isn't finished: it only plays when picked by name, never as the random map.
function pvp.notReady(id)
	return id:upper():find("TILES_?2") ~= nil
end

-- "Random" or the map's menu name, in English: the lobby sends it to everyone, each machine translates.
function pvp.mapName(id)
	return id == "random" and "Random" or pvp.mapLabel(id, {})
end

-- Host. The random map: a PVP map everyone has (PVP Tiles first of all) 3 times in 4, else any campaign map.
-- Campaign maps alone when nobody shares a PVP map. Other custom maps are left out: nobody built them for PVP.
-- ponytail: flat 75/25 split; give each map a weight in its config if more PVP maps arrive.
function pvp.pickRandomMap()
	local rnd = G.love.math.random
	local made, campaign = {}, pvp.maps()

	for _, id in ipairs(pvp.sharedCustom()) do
		if pvp.isPvpMap(id) and not pvp.notReady(id) then
			made[#made + 1] = id
		end
	end

	if #made > 0 and (#campaign == 0 or rnd() < 0.75) then
		return made[rnd(#made)]
	end

	return campaign[1] and campaign[rnd(#campaign)]
end

-- Host: start a match on the chosen map (pvp.opts.map). No UI of its own beyond pvp.start's "Can't start" dialog.
function pvp.play()
	local c = coop()

	if not (c and c.net.session.isHost()) then
		return
	end

	pvp.ensureOptions()

	local id = pvp.opts.map

	-- A map picked earlier can be gone (mod or Workshop item removed): random then.
	if id ~= "random" and not pvp.hasMap(id) then
		c.log.info("pvp: map " .. tostring(id) .. " missing, picking a random one")
		id = "random"
	end

	if id == "random" then
		id = pvp.pickRandomMap()
	end

	if not id then
		pvp.dialog("PVP", { { "Can't start:" }, { "No map everyone has" } })

		return
	end

	pvp.start(id)
end

-- For the lobby screens: modes in menu order, translated, lines also joined into one description.
function pvp.modeList()
	local out = {}
	local c = coop()
	-- "First to %d wins." lines: the host's own option, a joiner the host's lobby.
	local wins = pvp.snapWins((c and c.net.session.isClient and c.net.session.isClient()) and pvp.lobbyView and pvp.lobbyView.wins or pvp.opts.wins)

	for _, md in ipairs(pvp.modes) do
		local lines = {}

		for i, line in ipairs(md.lines or {}) do
			lines[i] = line:find("%d", 1, true) and T(line, wins) or T(line)
		end

		out[#out + 1] = { id = md.id, label = T(md.label), lines = lines, description = table.concat(lines, " ") }
	end

	return out
end

-- For the lobby screens (host): "random", PVP maps, custom maps everyone has, other custom maps, campaign maps.
-- shared = every connected player has it. A player whose "pver" hasn't come yet counts as not having a custom
-- map (pvp.sharedCustom); asking again is left to the lobby opening and player joins, so this can run every frame.
-- The IV1 Remaster DLC's maps (campaign "intravenous1_port", registered outside maps/ so pvp.maps() can't see them),
-- in the campaign's own order. Empty without the DLC.
local DLC_CP = "intravenous1_port"

function pvp.dlcMaps()
	local cp = G.game.campaignsByID and G.game.campaignsByID[DLC_CP]
	local reg = G.maps and G.maps.registeredByID or {}
	local list, seen = {}, {}

	for _, id in ipairs(cp and type(cp.levelList) == "table" and cp.levelList or {}) do
		if type(id) == "string" and reg[id] and not seen[id] then
			seen[id], list[#list + 1] = true, id
		end
	end

	for id, d in pairs(cp and reg or {}) do
		if not seen[id] and type(id) == "string" and id:match("^iv1_") and type(d) == "table" and d.campaign == DLC_CP then
			seen[id], list[#list + 1] = true, id
		end
	end

	return list
end

function pvp.isDlcMap(id)
	for _, d in ipairs(pvp.dlcMaps()) do
		if d == id then
			return true
		end
	end

	return false
end

-- Host: every joiner said it has the DLC ("pver" dlc; an older PVP says nothing: no).
function pvp.dlcShared()
	local me = coop().net.session.myId()

	for _, n in ipairs(rosterIds()) do
		if n ~= me and not (pvp.peerDlc or {})[n] then
			return false
		end
	end

	return true
end

function pvp.mapChoices()
	local out = { { id = "random", label = T("Random"), shared = true, custom = false } }
	local shared, ids = {}, {}
	local seen = {}

	for _, id in ipairs(pvp.sharedCustom()) do
		shared[id] = true
	end

	for _, m in ipairs(pvp.customMaps()) do
		ids[#ids + 1] = m.id
	end

	table.sort(ids, function(a, b)
		return a:lower() < b:lower()
	end)

	local made, own, rest = {}, {}, {}

	for _, id in ipairs(ids) do
		local t = pvp.isPvpMap(id) and made or (shared[id] and own or rest)

		t[#t + 1] = id
	end

	--@iv2 start
	for _, list in ipairs({ made, own, rest }) do
	--@iv2 end
	--@iv3 start
	-- group: the heading the lobby's map list shows above each kind (Tim, 2026-12-01).
	for i, list in ipairs({ made, own, rest }) do
	--@iv3 end
		for _, id in ipairs(list) do
			local src = pvp.mapSource(id, true)

			--@iv2 start
			out[#out + 1] = { id = id, label = pvp.mapLabel(id, seen, src:sub(1, 3) == "by "), shared = shared[id] == true, custom = true, source = src }
			--@iv2 end
			--@iv3 start
			out[#out + 1] = { id = id, label = pvp.mapLabel(id, seen, src:sub(1, 3) == "by "), shared = shared[id] == true, custom = true, source = src,
				group = i == 1 and "PVP maps" or "Custom maps" }
			--@iv3 end
		end
	end

	for _, id in ipairs(pvp.maps()) do
		--@iv2 start
		out[#out + 1] = { id = id, label = pvp.mapLabel(id, seen), shared = true, custom = false, source = "built-in" }
		--@iv2 end
		--@iv3 start
		out[#out + 1] = { id = id, label = pvp.mapLabel(id, seen), shared = true, custom = false, source = "built-in",
			group = id:find("^iv3_") and "IV3 maps" or "IV2 maps" }
		--@iv3 end
	end

	local dlc = pvp.dlcShared()

	for _, id in ipairs(pvp.dlcMaps()) do
		--@iv2 start
		out[#out + 1] = { id = id, label = pvp.mapLabel(id, seen), shared = dlc, custom = false, source = "DLC" }
		--@iv2 end
		--@iv3 start
		out[#out + 1] = { id = id, label = pvp.mapLabel(id, seen), shared = dlc, custom = false, source = "DLC", group = "IV1 Remaster maps (DLC)" }
		--@iv3 end
	end

	return out
end

-- Where a map comes from, for the lobby's map rows (English; the lobby translates "built-in", "workshop", "local"):
-- "built-in" (campaign maps, PVP Tiles), "by <author>" (map config author, or subtitle "Made by X"), "workshop" (a
-- mod map inside a Workshop folder), "local" (a local mod or a map-editor save).
function pvp.mapSource(id, custom)
	if not custom or tostring(id):upper() == "PVP_TILES" then
		return "built-in"
	end

	local data = G.maps and G.maps:getData(id)
	local author = data and (type(data.author) == "string" and data.author ~= "" and data.author
		or type(data.subtitle) == "string" and data.subtitle:match("^[Mm]ade by%s+(.-)%s*$"))

	if author and author ~= "" then
		return "by " .. author
	end

	local dir = data and type(data.modDirectory) == "string" and data.modDirectory:lower()

	return dir and dir:find("workshop", 1, true) and "workshop" or "local"
end

-- Host: labels of the custom maps this machine has that player n lacks (or has a different file of), from their
-- "pver". Empty when unknown (no "pver" from n yet, n is this machine, or this is a joiner).
function pvp.missingMapsFor(n)
	local c = coop()
	local set = c and n ~= c.net.session.myId() and (pvp.peerMaps or {})[n]
	local out = {}

	if not set then
		return out
	end

	local seen = {}

	for _, m in ipairs(pvp.customMaps()) do
		if not set[m.key] then
			out[#out + 1] = pvp.mapLabel(m.id, seen, true)
		end
	end

	return out
end

-- "Normal health, fog of war, ricochet party" for a set of options (pvp.opts or a lobby). english: the host's
-- copy for the lobby (everyone sees it, whatever their language); otherwise in this machine's language.
function pvp.rulesText(o, english)
	local tr = english and tostring or T
	local hp = { [1] = "Normal health", [1.5] = "1.5x health", [2] = "Double health", [2.5] = "2.5x health", [3] = "Triple health" }
	local wins = pvp.snapWins(o.wins)
	local parts = { tr(hp[pvp.snapHp(o.hp)]), english and string.format("first to %d", wins) or T("first to %d", wins) }

	if o.fog then
		parts[#parts + 1] = tr("fog of war")
	end

	if o.ric then
		parts[#parts + 1] = tr("ricochet party")
	end

	if o.pol then
		parts[#parts + 1] = tr("player outlines")
	end

	local tn = pvp.snapTeams(o.teams)

	if tn > 0 then
		parts[#parts + 1] = english and string.format("%d teams", tn) or T("%d teams", tn)

		if o.tdmg == false then
			parts[#parts + 1] = tr("no team damage")
		end
	end

	return table.concat(parts, ", ")
end

-- Host: the PVP choices into co-op's lobby state, so joiners (and the session listing) see them. Only what changed
-- is sent. The lobby's mode is the co-op lobby's (the host picks it there): PVP sets it only when the host picks a
-- PVP mode (forceMode, from pvp.setOption) or when the lobby has none yet.
function pvp.publishLobby(forceMode)
	pvp.ensureOptions()

	local c = coop()
	local session = c and c.net.session

	if not (session and session.setLobby and session.isHost()) then
		return
	end

	local o = pvp.opts
	local md = pvp.modes[o.mode]
	local patch = {
		map = o.map,
		mapLabel = pvp.mapName(o.map),
		hp = o.hp,
		wins = o.wins,
		fog = o.fog,
		ric = o.ric,
		pol = o.pol,
		teams = o.teams or 0,
		tdmg = o.tdmg ~= false,
		rulesText = pvp.rulesText(o, true),
	}
	local lobby = session.lobby or {}

	if forceMode or lobby.mode == nil then
		patch.mode, patch.modeLabel = o.mode, md and md.label or o.mode
	end

	for k, v in pairs(patch) do
		if lobby[k] ~= v then
			session.setLobby(patch)

			return
		end
	end
end

-- Change one PVP option: checked, saved, and sent to the lobby. Returns false for a bad key or value.
-- "campaign" isn't a PVP mode: the lobby's campaign choice belongs to co-op, so it's refused here.
function pvp.setOption(key, value)
	pvp.ensureOptions()

	local o = pvp.opts

	if key == "fog" or key == "ric" or key == "pol" or key == "tdmg" then
		if type(value) ~= "boolean" then
			return false
		end
	elseif key == "teams" then
		if type(value) ~= "number" or pvp.snapTeams(value) ~= value then
			return false
		end
	elseif key == "hp" or key == "wins" then
		-- hp: 1-3, snapped to 0.5 (1.2 -> 1); wins: 1-10, whole. Out of range is refused, not clamped.
		if type(value) ~= "number" or value ~= value or value < 1 or value > (key == "hp" and 3 or 10) then
			return false
		end

		value = key == "hp" and pvp.snapHp(value) or pvp.snapWins(value)
	elseif key == "mode" then
		if not pvp.modes[value] then
			return false
		end
	elseif key == "map" then
		if value ~= "random" and not (pvp.hasMap(value) and not value:find("[\r\n]")) then
			return false
		end
	elseif key == "rlg" then
		-- At least one starting weapon, each a known one.
		if type(value) ~= "string" or value == "" then
			return false
		end

		for id in value:gmatch("[^,]+") do
			if not (pvp.RL_WEAPON and pvp.RL_WEAPON[id]) then
				return false
			end
		end
	else
		return false
	end

	o[key] = value
	pvp.saveOptions()
	pvp.publishLobby(key == "mode")

	return true
end

-- buf: this screen's fog buffer, its map just drawn from its owner. orig: the game's draw, for each teammate.
-- ponytail: a teammate off this buffer (off screen + pad) adds nothing; the obstacle map ends there, rays past its edge
-- would see through walls. Upgrade path: a second, larger buffer per team if off-screen sight matters.
function pvp.teamFog(buf, orig)
	local c = coop()
	local owner = buf.owner
	local api = c and c.players.api

	if not (api and owner and api.isCoopPlayer(owner) and owner.adjustFOWCasterCoords) then
		return
	end

	local myN = api.netId(owner)
	local g = G.love.graphics
	local drew

	for _, p in ipairs(api.all()) do
		local st = p.state

		if p ~= owner and up(p) and pvp.sameTeam(myN, api.netId(p)) and st and st.getExposurePosition
			and not (st.getBlindFogOfWar and st:getBlindFogOfWar()) then
			local _, _, sx, sy = p:getExposurePosition()
			local ex, ey = owner:adjustFOWCasterCoords(sx, sy)

			if ex >= 0 and ex <= 1 and ey >= 0 and ey <= 1 then
				if not drew then
					drew = true
					g.setBlendMode("lighten", "premultiplied")
				end

				buf:setEmitterPosition(ex, ey)
				orig(buf)
			end
		end
	end

	-- The game draws with "replace" here and blurs next; its caster update puts the emitter back every frame.
	if drew then
		g.setBlendMode("replace", "premultiplied")
	end
end

-- Teams ------------------------------------------------------------------------------------------------------------
-- The host picks how many (opts.teams, 0 = free for all) and who plays where. Who: session.lobby.tmap, one digit per
-- player slot (slot n = character n), 0 or missing = not placed yet (then slot order: 1,2,1,2...). The lobby carries
-- it to everyone, live, also during a match (a late joiner gets placed); the lobby UI only edits it between matches.
-- The team count and team damage of a running match come with prst/pspawn (pvp.tn, pvp.td): the host's options may
-- already be set for the next match.
pvp.TEAMS = {
	{ name = "Blue team", rgb = { 0.3, 0.5, 0.95 }, hex = "#4d80f2" },
	{ name = "Orange team", rgb = { 0.95, 0.55, 0.15 }, hex = "#f28c26" },
	{ name = "Green team", rgb = { 0.3, 0.8, 0.38 }, hex = "#4dcc61" },
	{ name = "Purple team", rgb = { 0.7, 0.4, 0.95 }, hex = "#b366f2" },
}

local function lobbyNow()
	local c = coop()

	return c and c.net.session.lobby or {}
end

-- Teams in play: the match's while one runs, else the lobby's (0 = free for all).
function pvp.teamCount()
	if pvp.match then
		return pvp.tn or 0
	end

	return pvp.snapTeams(lobbyNow().teams)
end

local function digit(tm, n, tn)
	local d = tonumber(tostring(tm or ""):sub(n, n)) or 0

	return d >= 1 and d <= tn and d or (n - 1) % tn + 1
end

-- Team of player n (1..teamCount), nil with teams off.
function pvp.teamOf(n)
	local tn = pvp.teamCount()

	n = tonumber(n)

	if tn < 2 or not n then
		return nil
	end

	return digit(lobbyNow().tmap, n, tn)
end

-- Same team (a player is on its own team). Never with teams off.
function pvp.sameTeam(a, b)
	local ta = pvp.teamOf(a)

	return ta ~= nil and ta == pvp.teamOf(b)
end

function pvp.teamName(t)
	local d = pvp.TEAMS[t or 0]

	return d and T(d.name) or "?"
end

-- Teammates can't hurt each other in this match.
function pvp.noTeamDamage()
	return pvp.match and (pvp.tn or 0) >= 2 and pvp.td == false
end

-- Host: write the team map (digits for slots 1..MAX).
local function setTmap(teams)
	local c = coop()
	local s = c and c.net.session

	if not (s and s.isHost() and s.setLobby) then
		return false
	end

	local out = {}

	for n = 1, c.MAX_PLAYERS or 8 do
		out[n] = tostring(teams[n] or 0)
	end

	s.setLobby({ tmap = table.concat(out) })

	return true
end

local function currentTeams()
	local c, tn, t = coop(), pvp.snapTeams(lobbyNow().teams), {}

	for n in pairs(c and c.net.session.roster or {}) do
		t[n] = tn >= 2 and digit(lobbyNow().tmap, n, tn) or 0
	end

	return t, tn
end

-- Host: player n to the next team (the lobby's team chip).
function pvp.cycleTeam(n)
	local t, tn = currentTeams()

	if tn < 2 or not t[n] then
		return false
	end

	t[n] = t[n] % tn + 1

	return setTmap(t)
end

-- Host: everyone on a random team, sizes as even as they go.
function pvp.shuffleTeams()
	local t, tn = currentTeams()
	local ids = {}

	if tn < 2 then
		return false
	end

	for n in pairs(t) do
		ids[#ids + 1] = n
	end

	for i = #ids, 2, -1 do
		local j = math.random(i)

		ids[i], ids[j] = ids[j], ids[i]
	end

	for i, n in ipairs(ids) do
		t[n] = (i - 1) % tn + 1
	end

	return setTmap(t)
end

-- Host: someone joined (slot n): onto the smallest team, so a slot's old digit doesn't decide.
function pvp.placeJoiner(n)
	local t, tn = currentTeams()

	if tn < 2 then
		return
	end

	local size = {}

	for m, k in pairs(t) do
		if m ~= n then
			size[k] = (size[k] or 0) + 1
		end
	end

	local best = 1

	for k = 2, tn do
		if (size[k] or 0) < (size[best] or 0) then
			best = k
		end
	end

	t[n] = best
	setTmap(t)
end

-- A dropped gun can be left in the world with no weapon in it (picked up, or removed by a sync, on another screen)
-- while it is still in the interaction list; the game's unload check then indexes the nil weapon (crash 2026-10-29,
-- iv2_map13_side: dropped_weapon isUnloadValid 'weapon' nil). The menu entries are plain function fields, so each
-- one gets a guard: an empty gun offers nothing. Not match-gated: it only ever turns a crash into "no option".
do
	local objs = G and G.objects
	local dw = objs and objs.getClassData and objs.getClassData("dropped_weapon")

	for _, entry in ipairs(dw and dw.interactionList or {}) do
		for _, key in ipairs({ "actionCheck", "getText", "interact", "onCycledTo", "onCycledAway" }) do
			-- The unguarded one: a hot reload (test builds) runs this file again and would guard the guard.
			local orig = entry["pvpUnguarded_" .. key] or entry[key]

			entry["pvpUnguarded_" .. key] = orig

			if type(orig) == "function" then
				entry[key] = function(self, ...)
					if not self.weapon then
						return key == "getText" and "" or false
					end

					return orig(self, ...)
				end
			end
		end
	end

	if dw and dw.isUnloadValid then
		local origUnload = dw.isUnloadValid

		function dw.isUnloadValid(self, ...)
			return self.weapon ~= nil and origUnload(self, ...)
		end
	end
end

local installed = false

local function install()
	local c = coop()

	if installed or not c then
		return
	end

	installed = true
	G.PVP = pvp

	--@iv2 start
	local armorTile = gui.getClassTable and gui.getClassTable("LoadoutArmorSelection")

	if armorTile and armorTile.onPick then
	--@iv2 end
	--@iv3 start
	-- IV3 builds LoadoutArmorSelectionNew (armor in .armor, redrawn by updateVisuals); IV2's LoadoutArmorSelection
	-- class still exists but isn't used. Hook both so Showdown's armor tags and purchases work on either.
	for _, armorClass in ipairs({ "LoadoutArmorSelection", "LoadoutArmorSelectionNew" }) do
	local armorTile = gui.getClassTable and gui.getClassTable(armorClass)

	if armorTile and rawget(armorTile, "onPick") then
	--@iv3 end
		local origPick = armorTile.onPick

		function armorTile.onPick(self, ...)
			-- Campaign loadout must never see this flag (setLoadoutArmor only charges when match+click).
			if pvp.match then
				pvp.armorClick = true
			end

			local ok, err = pcall(origPick, self, ...)

			pvp.armorClick = false

			if not ok then
				error(err, 0)
			end
		end
	end

	--@iv2 start
	if armorTile and armorTile.updateArmorSprite then
		local origSprite = armorTile.updateArmorSprite

		function armorTile.updateArmorSprite(self, ...)
	--@iv2 end
	--@iv3 start
	local spriteName = rawget(armorTile or {}, "updateArmorSprite") and "updateArmorSprite"
		or rawget(armorTile or {}, "updateVisuals") and "updateVisuals"

	if armorTile and spriteName then
		local origSprite = armorTile[spriteName]

		armorTile[spriteName] = function(self, ...)
	--@iv3 end
			origSprite(self, ...)

			if pvp.match then
				c.log.guard("pvp armor tag", pvp.armorTag, self)
			end
		end
	--@iv3 start
	end
	--@iv3 end
	end

	for id, data in pairs(weapons.registeredByID) do
		-- Modded guns too: their PVP price comes from their stats like any other gun's (pvp.priceOf).
		local gun = BASE_GUN[id] or data.type == weapons.TYPES.PRIMARY or data.type == weapons.TYPES.SECONDARY

		if gun and data.getUnique and data.getPrice then
			local origUnique, origPrice, origText = data.getUnique, data.getPrice, data.getPriceText

			function data.getUnique(self)
				if not pvp.match then
					return origUnique(self)
				end

				return false
			end

			function data.getPrice(self)
				-- self:getID(): the loadout menu shows a "preview_weapon" per gun, whose getID is that gun's. By the
				-- class id it was priced as preview_weapon (no price -> FALLBACK_PRICE): every tag said $1,000.
				if not pvp.match then
					return origPrice(self)
				end

				return pvp.priceOf(self.getID and self:getID() or id)
			end

			-- The tag shows this text, made once from the campaign price: "$0" on guns the campaign gives away,
			-- while the match charged PRICE.
			function data.getPriceText(self)
				if not pvp.match then
					return origText(self)
				end

				return "$" .. G.string.comma(pvp.priceOf(self.getID and self:getID() or id))
			end
		end
	end

	-- Trigger mods (binary, improved, burst, auto) need a campaign blueprint fact before they can be bought.
	local modBase = weapons.registeredModsByID and weapons.registeredModsByID.base_weapon_mod

	if modBase and modBase.getCanPurchase then
		local origCan = modBase.getCanPurchase

		function modBase.getCanPurchase(self)
			if not pvp.match then
				return origCan(self)
			end

			return pvp.modAllowed(self.getID and self:getID() or self.id) and true or false
		end
	end

	for i = 1, SPAWNS do
		local n = i
		local name = "player_spawn_" .. n

		-- A hot reload undoes registeredByID[name] but leaves the game's classIDMap number, and registerNew then
		-- errors "already registered": no spawn class, and the next PVP_TILES map crashed loading (objects.create).
		if not objects.registeredByID[name] then
			objects.classIDMap[name], objects.allCountedClasses[name] = nil, nil
		end

		pcall(objects.registerNew, {
			class = name,
			name = "PVP spawn " .. n,
			mapedDesc = "PVP spawn. Up to 4 are used in number order. More than 4 are a random draw, out of sight of each other. The map's own player_spawn is ignored.",
			MAP_EDITOR = true,
			STATIC_OBJECT = true,
			INTERACT = false,
			PLAYER_INTERACT = false,
			width = 16,
			height = 16,
		}, "map_object")
	end

	local session = c.net.session
	local origSend = session.send

	function session.send(msg, reliable, to)
		if pvp.match and msg and msg.t == "hit" and pvp.shot and type(msg.id) == "string" and msg.id:match("^p%d") and not msg.door then
			msg.ox, msg.oy, msg.ax, msg.ay, msg.rd = pvp.shot.x, pvp.shot.y, pvp.shot.ax, pvp.shot.ay, pvp.shot.rd
			msg.hx, msg.hy = pvp.shot.hx, pvp.shot.hy
			msg.kn, msg.kw = pvp.shot.kn, pvp.shot.kw
			msg.w = pvp.shot.w
			-- A blocked bullet still hits with the stats of whoever fired it (Roguelike's block): damage, knockback.
			msg.sf = pvp.bullet and pvp.bullet.rlStatsFrom or nil

			-- Match stats: a bullet of this player's that hurt someone (melee, knives, grenades aren't shots).
			if pvp.bullet and pvp.bullet.firer == c.players[1] then
				pvp.statOwnHit(pvp.bullet)
			end
			-- Shot log (shooter side): what this screen saw. The victim logs its side in onHit.
			c.log.info(string.format("pvp: shot %s dmg=%.0f from %.0f,%.0f saw them at %.0f,%.0f", msg.id, tonumber(msg.dmg) or -1,
				tonumber(msg.ox) or -1, tonumber(msg.oy) or -1, tonumber(msg.hx) or -1, tonumber(msg.hy) or -1))
		end

		-- The weapon that lit a fire rides on co-op's fire messages (host-decided: a joiner's roots come from these).
		if pvp.match and msg and msg.t == "fire" and msg.k then
			msg.pw = pvp.fireWid[msg.k]
		end

		return origSend(msg, reliable, to)
	end

	-- PVP matches use the auto colours, whatever anyone picked: spread hues keep every player telling apart (Tim 2026-11-13).
	local origColor = session.playerColor

	function session.playerColor(n)
		if pvp.match then
			return session.autoColor(n)
		end

		return origColor(n)
	end

	session.on("fire", function(msg)
		if pvp.match and msg.k and type(msg.pw) == "string" then
			pvp.fireWid[msg.k] = msg.pw
		end
	end)

	-- What pvp.weaponOf reads: the bullet being applied (shrapnel carries no gun) and the weapon that lit each fire.
	local origOnBullet = playerActor.onHitBullet

	if origOnBullet then
		function playerActor.onHitBullet(self, bullet, ...)
			local was = pvp.bullet

			pvp.bullet = bullet

			local r = { pcall(origOnBullet, self, bullet, ...) }

			pvp.bullet = was

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end

	-- pvp[field] = wid (or wid(self)) while cls[name] runs.
	local function tagDuring(cls, name, field, wid)
		local orig = cls and cls[name]

		if not orig then
			return
		end

		cls[name] = function(self, ...)
			local was = pvp[field]

			pvp[field] = type(wid) == "function" and wid(self) or wid

			local r = { pcall(orig, self, ...) }

			pvp[field] = was

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end

	-- Every fire starts in one of these (co-op sync_throw.lua); a frag's incendiary shards call the flare's createFire.
	tagDuring(G.objects.registeredByID.molotov_thrown, "resolveExplosion", "fireTag", "molotov")
	tagDuring(G.objects.registeredByID.flare_projectile, "createFire", "fireTag", function(self)
		return self.class == "shrapnel" and (self.pvpWid or "frag") or "flare_gun"
	end)

	-- Shrapnel: the motion mine is a frag_grenade subclass, so its blast also throws the frag's 30 shards, and a
	-- shard is a pooled "shrapnel" bullet with no gun: every shard read as a frag, so a mine's damage and kills were
	-- listed as a frag grenade (the blast itself is 100 at the centre; the shards often land the kill). Each blast
	-- stamps the shards it throws (createShrapnel sets their firer) with its own weapon id.
	tagDuring(G.objects.registeredByID.frag_grenade, "performBlast", "blastWid", function(self)
		return SRC_WEAPON[self.class]
	end)

	local shrapnelCls = G.objects.registeredByID.shrapnel
	local origShardFirer = shrapnelCls and shrapnelCls.setFirer

	if origShardFirer then
		function shrapnelCls.setFirer(self, ...)
			self.pvpWid = pvp.blastWid

			return origShardFirer(self, ...)
		end
	end

	local fireCls = G.objects.registeredByID.fire_spreading
	local origStartFire = fireCls and fireCls.startSpreading

	if origStartFire then
		function fireCls.startSpreading(self, ...)
			if pvp.match and pvp.fireTag and self.class == "fire_spreading" then
				self.pvpWid = pvp.fireTag
				pvp.fireWid[math.floor(self.x + 0.5) * 100000 + math.floor(self.y + 0.5)] = pvp.fireTag
			end

			return origStartFire(self, ...)
		end
	end

	-- Match blockers (pvp.syncBlockers): only this screen's own living player bumps into them. world.preSolveCallback
	-- asks the player's shouldCollide and switches the contact off for a copy (its own blocker sits on it).
	local origCollide = playerActor.shouldCollide

	function playerActor.shouldCollide(self, fixture, ...)
		if fixture:getGroupIndex() == BLOCK_GROUP then
			return self == c.players[1] and not self.dead
		end

		return origCollide(self, fixture, ...)
	end

	-- A thrown knife that hits someone still standing turns them toward the thrower: getEnemyInSight, setSightPos,
	-- setDestPos, which only goons have. On a player that errored inside the physics callback before the knife was
	-- stopped and marked collided, so it flew on (no rest spot sent, nothing to pick up). A player reports "already
	-- sees an enemy" for the length of the call, which skips that part.
	local knifeObj = G.objects and G.objects.registeredByID.throwing_knife
	local origKnifeHit = knifeObj and knifeObj.onCollide

	if origKnifeHit then
		local function seen()
			return true
		end

		function knifeObj.onCollide(self, fixture, ...)
			local ud = fixture and fixture:getUserData()

			if not (type(ud) == "table" and ud.PLAYER and ud.getEnemyInSight == nil) then
				return origKnifeHit(self, fixture, ...)
			end

			ud.getEnemyInSight = seen

			local ok, err = pcall(origKnifeHit, self, fixture, ...)

			ud.getEnemyInSight = nil

			if not ok then
				error(err, 0)
			end
		end

		-- Knives never touched players at all: a thrown object's category (PHYSICS_IMPACTABLE + INTERACTABLE) isn't in
		-- the player's mask (player_controller.lua:84), so Box2D never reported the contact; the knife flew through
		-- (playtest 2026-10-26). In a match, a knife in flight that reaches a player other than its thrower hits them
		-- through the game's own onCollide (checked each tick, pvp.knifeContacts).
		local origSetThrower = knifeObj.setThrower

		if origSetThrower then
			function knifeObj.setThrower(self, thrower, ...)
				if pvp.match then
					pvp.flying = pvp.flying or {}
					pvp.flying[self] = true
				end

				return origSetThrower(self, thrower, ...)
			end
		end
	end

	local origDamage = playerActor.takeDamage

	function playerActor.takeDamage(self, damage, damageType, attacker, ...)
		-- Team damage off: a teammate's bullet, blast, knife or fire does nothing, on the shooter's screen (no hit is
		-- sent) and on the victim's. Your own grenade still hurts you.
		if pvp.noTeamDamage() and c.players.api.isCoopPlayer(self) then
			local by, vic = attackerId(attacker), c.players.api.netId(self)

			if by and vic and by ~= vic and pvp.sameTeam(by, vic) then
				return
			end
		end

		-- Motion mine: every screen places its own copy, and co-op dropped the blast on the victim's screen (the
		-- placer is a copy there). Each screen hurts only its own player; copies take nothing (no "hit" sent).
		local mineSrc = ...
		local mine = pvp.match and type(mineSrc) == "table" and mineSrc.class == "motion_sensor_mine"
			and c.players.api.isCoopPlayer(self)

		if mine and self ~= c.players[1] then
			return
		end

		local hits = c.net.hits
		local wasApplying = hits and hits.applying

		if mine and hits then
			hits.applying = true
		end

		if pvp.match and c.players.api.isCoopPlayer(self) and self ~= c.players[1] then
			local me = c.players[1]
			local aim = me and me.getAimData and me:getAimData()
			local ax, ay

			if aim and aim.getMousePos then
				ax, ay = aim:getMousePos()
			end

			local ox, oy = me and me.x, me and me.y

			if type(attacker) == "table" and attacker ~= me and attacker.x then
				ox, oy = attacker.x, attacker.y
			end

			local rd

			if ox and self.x then
				rd = math.sqrt((self.x - ox) ^ 2 + (self.y - oy) ^ 2)
			end

			-- A thrown knife hands itself in after the attacker. The hit says so: the victim applies the knife rule.
			local src = ...

			pvp.shot = { x = ox, y = oy, ax = ax, ay = ay, rd = rd, hx = self.x, hy = self.y,
				kn = type(src) == "table" and src.class == "throwing_knife" or nil }
			pvp.shot.kw = pvp.shot.kn and (src.coopWid or tostring(src)) or nil
			pvp.shot.w = pvp.weaponOf(attacker, src, damageType)

			-- Real HP modes (Roguelike): the hit leaves this screen in real numbers. The game scaled it by this save's
			-- difficulty (bullets realPlayerDamage, the rest damageMult), and the victim's save may have another one
			-- (Tim 2026-11-23: a Sniper did 44 instead of 54). Not a knife (unscaled) or the tazer mine's 200.
			local dif = G.game and G.game.difficulty

			if pvp.modeDef().realHp and dif and type(damage) == "number" and not pvp.shot.kn
				and not (damageType == actor.DAMAGE_TYPE.LETHAL and damage >= 200) then
				local dm = damageType == actor.DAMAGE_TYPE.BULLET and (dif.realPlayerDamage or dif.damageMult) or dif.damageMult

				if dm and dm > 0 then
					damage = damage / dm
				end
			end
		end

		-- Health option: this player takes 1/hp of every hit (the bar keeps its normal max). Not a knife: its PVP
		-- damage stays, so it hits relatively harder at double/triple health.
		-- Nor the tazer mine's 200 lethal (onHitTaserMine): it is an instant kill at any health.
		local knife = (hits and hits.applying and pvp.knifeHit and not mine)
			or (type(mineSrc) == "table" and mineSrc.class == "throwing_knife")
			or (damageType == actor.DAMAGE_TYPE.LETHAL and type(damage) == "number" and damage >= 200)

		if pvp.match and self == c.players[1] and (pvp.hp or 1) > 1 and type(damage) == "number" and not knife
			and not pvp.modeDef().realHp then -- Roguelike: the Health option raises max HP instead
			damage = damage / pvp.hp
		end

		-- The mode's own rule for this player's damage (Roguelike's cards). Not the tazer mine's instant kill.
		local lethal = damageType == actor.DAMAGE_TYPE.LETHAL and type(damage) == "number" and damage >= 200

		if pvp.match and self == c.players[1] and pvp.modeDef().hurt and type(damage) == "number" and not lethal then
			damage = pvp.modeDef().hurt(self, damage, attackerId(attacker))
		end

		local before = self.health
		local full = type(damage) == "number" and damage or nil
		local ret = { pcall(origDamage, self, damage, damageType, attacker, ...) }

		pvp.shot = nil

		-- The hit message already arrived scaled. Record what this player actually lost, then tell the others. Also
		-- what this screen applies itself (own grenade or mine, fire, the zone): that had no feed entry or report line.
		local applying = c.net.hits and c.net.hits.applying

		if pvp.match and self == c.players[1] then
			local lost = (before or 0) - (self.health or 0)

			if lost > 0 then
				pvp.hurtAt = now()

				local by = attackerId(attacker)
				-- The killing blow: this machine owns its player's health, so it decides, for every kill feed.
				local kill = (before or 0) > 0 and (self.health or 0) <= 0
				-- A hit from another screen carries the shooter's weapon; co-op passes the copy's held gun instead.
				local w = applying and pvp.hitWid or pvp.weaponOf(attacker, ..., damageType)

				if mine then
					w = "motion_sensor_mine"
				elseif applying and pvp.knifeHit then
					w = "throwing_knife"
				end

				pvp.note(by, session.myId(), lost)
				pvp.addHit(by, session.myId(), lost, w, full)
				-- wn: for an older PVP's kill feed.
				session.send({ t = "pdmg", by = by, vic = session.myId(), amt = lost, full = full, kill = kill or nil, w = w,
					wn = kill and pvp.weaponName(w) or nil }, true)

				if kill then
					pvp.addKill(by, session.myId(), w)
				end
			end
		end

		if mine and hits then
			hits.applying = wasApplying
		end

		if not ret[1] then
			error(ret[2], 0)
		end

		return unpack(ret, 2)
	end

	-- A mine that goes off on one screen goes off on all: someone running over it, or a shot, can differ per screen.
	local mineClass = G.objects.registeredByID.motion_sensor_mine
	local origMineExplode = mineClass and mineClass._explode

	if origMineExplode then
		function mineClass._explode(self, ...)
			if pvp.match and not self.pvpRemote and not self.exploded and self.getCenter then
				local x, y = self:getCenter()

				session.send({ t = "pmine", x = x, y = y }, true)
			end

			return origMineExplode(self, ...)
		end
	end

	session.on("pmine", function(msg)
		local x, y = tonumber(msg.x), tonumber(msg.y)

		if not (pvp.match and x and y and origMineExplode) then
			return
		end

		local best, bestD = nil, 64 * 64

		each(classList("motion_sensor_mine"), function(o)
			if not o.exploded and o.getCenter then
				local ox, oy = o:getCenter()
				local d = (ox - x) ^ 2 + (oy - y) ^ 2

				if d < bestD then
					best, bestD = o, d
				end
			end
		end)

		if best then
			best.pvpRemote = true
			c.log.guard("pvp mine", mineClass._explode, best)
		end
	end)

	local function onHit(msg)
		-- Read by the takeDamage wrapper above while co-op's handler applies this same hit (it runs right after).
		pvp.knifeHit = pvp.match and msg.kn and true or nil
		pvp.hitWid = pvp.match and type(msg.w) == "string" and msg.w or nil
		pvp.hitStatsBy = pvp.match and tonumber(msg.sf) or nil

		if not pvp.match or not msg.dmg or msg.door or msg.ko then
			return
		end

		if type(msg.id) ~= "string" or not msg.id:match("^p%d+$") then
			return
		end

		local target = c.net.own.deref(msg.id)

		if target ~= c.players[1] then
			return
		end

		-- One hit per knife: the same knife was sometimes applied twice (Tim, 2026-10-26).
		if msg.kn and type(msg.kw) == "string" then
			pvp.knivesHit = pvp.knivesHit or {}

			if pvp.knivesHit[msg.kw] then
				c.log.info("pvp: knife " .. msg.kw .. " already hit, second hit dropped")
				msg.dmg = 0

				return
			end

			pvp.knivesHit[msg.kw] = true
		end

		local full = msg.dmg
		local agree = pvp.agree(msg)

		if not agree then
			msg.dmg = full * CHIP
		elseif msg.kn then
			msg.dmg = pvp.knifeDamage(c.players[1], full)
		end

		-- Shot log (victim side): where this player really was around then, against where the shooter saw it.
		local hx, hy = tonumber(msg.hx), tonumber(msg.hy)
		local nearest

		for _, s in ipairs(pvp.hist) do
			if hx and hy and s.t >= now() - LEAD_MAX then
				local d = math.sqrt((s.x - hx) ^ 2 + (s.y - hy) ^ 2)

				nearest = nearest and math.min(nearest, d) or d
			end
		end

		c.log.info(string.format("pvp: hit by %s dmg %.0f -> %.0f (%s) | they saw me at %.0f,%.0f, I'm at %.0f,%.0f, nearest %s (limit %d) hp %.0f",
			tostring(msg.att), tonumber(full) or -1, tonumber(msg.dmg) or -1, agree and "full" or "partial", hx or -1, hy or -1,
			c.players[1].x or -1, c.players[1].y or -1, nearest and string.format("%.0f", nearest) or "?", HIT_SLACK + BODY,
			c.players[1].health or -1))
	end

	session.on("hit", onHit)

	local list = session.handlers.hit

	for i, fn in ipairs(list or {}) do
		if fn == onHit then
			table.remove(list, i)
			table.insert(list, 1, fn)

			break
		end
	end

	session.on("prst", function(msg)
		if c.net.session.isHost() then
			return
		end

		pvp.wipePurse()
		pvp.fog = msg.fog and true or false
		pvp.ric = msg.ric and true or false
		pvp.hp = pvp.snapHp(msg.hp)
		pvp.wins = tonumber(msg.wins) and pvp.snapWins(msg.wins) or nil -- an older host: WINS
		pvp.statReset()
		pvp.pol = msg.pol and true or false -- an older host sends none: outlines off, as before
		pvp.mode = pvp.modeOf(msg.mode)
		pvp.kit = type(msg.kit) == "table" and msg.kit or nil
		pvp.tn, pvp.td = pvp.snapTeams(msg.tn), msg.td ~= false -- an older host sends none: free for all
	end)

	session.on("prnd", function(msg)
		if not pvp.match or c.net.session.isHost() or pvp.scored then
			return
		end

		pvp.scored = true
		pvp.roundWin = tonumber(msg.win)
		pvp.statFlush(true) -- this round's shots reach the host before the match can end with it

		if type(msg.kit) == "table" then
			pvp.kit = msg.kit
		end

		pvp.scoredAt = now()
		pvp.nextAt = now() + (tonumber(msg.next) or NEXT_ROUND)
		pvp.winsBonus = tonumber(msg.bonus)

		if msg.lobby then
			pvp.nextAt = nil -- the host goes back to the lobby after this round
		elseif msg.hold then
			pvp.matchChoice, pvp.nextAt = true, nil
		end

		pvp.loadPurse()

		for _, row in ipairs(msg.rows or {}) do
			local e = pvp.entry(row.n)

			e.money, e.wins, e.round = row.money, row.wins, row.round or 1
			e.guns = {}

			for id in tostring(row.guns or ""):gmatch("[^,]+") do
				e.guns[id] = true
			end

			if (e.wins or 0) >= pvp.winsNeeded() then
				pvp.champion = row.n
			end
		end
	end)

	-- The host's Continue / Restart at the end of a match.
	session.on("pchs", function(msg)
		if not pvp.match or session.isHost() then
			return
		end

		pvp.matchChoice, pvp.winsBonus, pvp.boardResult = nil, tonumber(msg.bonus), nil

		if msg.cont then
			pvp.champion = nil
		else
			pvp.statReset() -- a new game: the host published the last one's result and started over too
			pvp.champion = nil
		end

		if type(msg.kit) == "table" then
			pvp.kit = msg.kit
		end

		pvp.nextAt = now() + (tonumber(msg.next) or NEXT_ROUND)
	end)

	session.on("pmoney", function(msg)
		if not pvp.match or not c.net.session.isHost() then
			return
		end

		local e = pvp.entry(msg.n)

		e.money = tonumber(msg.money) or e.money
		pvp.savePurse()
	end)

	-- Version and custom maps ("id|size:md5" strings): a joiner tells the host once it is in the session; the host
	-- asks again whenever someone joins and whenever the map screen opens.
	local function sendVer()
		local cm = {}
		local ok, mine = pcall(pvp.customMaps)

		for i, m in ipairs(ok and mine or {}) do
			if i > CUSTOM_CAP then
				break
			end

			cm[i] = m.key
		end

		c.net.session.send({ t = "pver", v = VERSION, cm = cm, dlc = #pvp.dlcMaps() > 0 or nil }, true)
	end

	session.onState(function(state)
		if state == "ready" and not c.net.session.isHost() then
			sendVer()
		end

		-- Hosting starts as "listening"; "ready" again after someone joins. publishLobby sends only what changed.
		if state == "listening" or state == "ready" then
			pvp.publishLobby()
		elseif state == "offline" then
			pvp.lobbyView = nil
		end
	end)

	-- Everyone: the host's choices, read-only, for the lobby screens. Never written into this machine's pvp.opts.
	-- Labels arrive in English (the host's names) and get translated here.
	if session.onLobby then
		session.onLobby(function(lobby)
			lobby = type(lobby) == "table" and lobby or {}
			pvp.lobbyView = {
				mode = lobby.mode,
				modeLabel = lobby.modeLabel and T(lobby.modeLabel),
				map = lobby.map,
				mapLabel = lobby.mapLabel and T(lobby.mapLabel),
				hp = lobby.hp,
				wins = lobby.wins,
				fog = lobby.fog == true,
				ric = lobby.ric == true,
				pol = lobby.pol == true,
				teams = pvp.snapTeams(lobby.teams),
				tdmg = lobby.tdmg ~= false,
				rulesText = pvp.rulesText(lobby),
			}
		end)
	end

	pvp.publishLobby()

	session.onPlayer(function(event, n)
		if event == "joined" and c.net.session.isHost() then
			c.net.session.send({ t = "pask" }, true)
			pvp.placeJoiner(n)

			-- Someone (re)joining mid-match only got pspawn at match start, so it played plain co-op on the PVP
			-- map: no PVP rules, no damage. Only to that player; the others' board stays.
			if pvp.match and pvp.asg and n then
				c.net.session.send({ t = "pspawn", map = pvp.asgMap, spots = pvp.asg, fog = pvp.fog, ric = pvp.ric, hp = pvp.hp, pol = pvp.pol, mode = pvp.mode,
					kit = pvp.kit, flag = pvp.flag, wins = pvp.wins, tn = pvp.tn, td = pvp.td }, true, n)
				pvp.pushRules()
			end
		end
	end)

	session.on("pask", function()
		if not c.net.session.isHost() then
			sendVer()
		end
	end)

	session.on("pver", function(msg)
		if not (c.net.session.isHost() and msg.n) then
			return
		end

		pvp.vers = pvp.vers or {}
		pvp.vers[msg.n] = tostring(msg.v)

		-- From a peer: only strings of sane length, at most CUSTOM_CAP of them. Older PVP sends no list (none shared).
		local set, count = {}, 0

		for _, k in ipairs(type(msg.cm) == "table" and msg.cm or {}) do
			if count >= CUSTOM_CAP then
				break
			end

			if type(k) == "string" and #k <= 200 then
				set[k], count = true, count + 1
			end
		end

		pvp.peerMaps = pvp.peerMaps or {}
		pvp.peerMaps[msg.n] = set
		pvp.peerDlc = pvp.peerDlc or {}
		pvp.peerDlc[msg.n] = msg.dlc == true
	end)

	session.on("pready", function(msg)
		if not pvp.match or not c.net.session.isHost() then
			return
		end

		pvp.ready = pvp.ready or {}
		pvp.ready[msg.n] = true

		-- A (re)joiner ready during a running round never got its pcount: it stayed frozen and unhittable until
		-- the next round. It joins now, with the zone as far along as everyone else's.
		if (pvp.phase == "count" or pvp.phase == "live") and msg.n then
			local start = pvp.zone and pvp.zone.start or pvp.countUntil or now()

			c.net.session.send({ t = "pcount", zone = pvp.zone, late = now() - start }, true, msg.n)

			return
		end

		pvp.tryCount()
	end)

	session.on("pflag", function(msg)
		local x, y = tonumber(msg.x), tonumber(msg.y)

		if pvp.match and not c.net.session.isHost() and x and y then
			pvp.flag = { x = x, y = y }
		end
	end)

	session.on("pwait", function(msg)
		if pvp.match and not c.net.session.isHost() then
			pvp.waiting = msg.ids
		end
	end)

	session.on("pcount", function(msg)
		if not pvp.match or c.net.session.isHost() then
			return
		end

		pvp.waiting = nil

		pvp.phase = "count"
		pvp.countUntil = now() + 3
		pvp.zone = type(msg.zone) == "table" and msg.zone or nil

		local late = tonumber(msg.late)

		if late then
			pvp.countUntil = now() + math.max(0, -late)
		end

		if pvp.zone then
			pvp.zone.start = late and now() - late or pvp.countUntil
		end
	end)

	session.on("punlock", function(msg)
		if not pvp.match then
			return
		end

		if c.net.session.isHost() then
			if msg.who then
				return
			end

			pvp.applyUnlock(msg.n, msg.id, tonumber(msg.money))
			pvp.savePurse()
			c.net.session.send({ t = "punlock", who = msg.n, id = msg.id, money = msg.money }, true)

			return
		end

		if msg.who and msg.who ~= c.net.session.myId() then
			pvp.applyUnlock(msg.who, msg.id, tonumber(msg.money))
		end
	end)

	for _, md in ipairs(pvp.modes) do
		if md.install then
			md.install(c)
		end
	end

	-- Time never slows in a match: slow motion is one screen's clock (desyncs the others), and the game's own death
	-- (0.7 timescale) still slipped through now and then when everyone died at once. The caller is logged to find it.
	local gm = G.game
	if gm and not gm.pvpTimeWrapped then
		gm.pvpTimeWrapped = true
		local setTimescale = gm.setTimescale
		gm.setTimescale = function(ts, ...)
			if pvp.match and ts ~= 1 then
				if now() - (pvp.tsLogAt or -10) > 5 and G.debug then
					pvp.tsLogAt = now()
					c.log.info("pvp: blocked timescale " .. tostring(ts) .. " from "
						.. (G.debug.traceback("", 2):gsub("\n%s*", " | ")):sub(1, 400))
				end
				ts = 1
			end
			return setTimescale(ts, ...)
		end
	end

	-- What this machine has beyond the base game, to the host (pvp.sharedGear); again after every (re)join.
	session.on("pgear", function(msg)
		if session.isHost() and msg.n then
			pvp.gearOf[msg.n] = { g = idSet(msg.g), m = idSet(msg.m) }
		end
	end)

	session.on("pshared", function(msg)
		if not session.isHost() then
			pvp.sharedMods = idSet(msg.m)
		end
	end)

	-- Host: the shared attachments, recomputed every 2 s and sent when they change (someone joined, left, reported).
	table.insert(c.frameFns, function()
		if not (session.ready() and session.isHost()) or now() - (pvp.sharedAt or -10) < 2 then
			return
		end

		pvp.sharedAt = now()

		local _, mods = pvp.sharedGear()
		local ids = {}

		for k in pairs(mods) do
			ids[#ids + 1] = k
		end

		table.sort(ids)

		local s = table.concat(ids, ",")
		-- The roster too: a player who joined later gets the list even when it didn't change.
		local key = s .. "|" .. table.concat(rosterIds(), ",")

		pvp.sharedMods = mods

		if key ~= pvp.sharedSent then
			pvp.sharedSent = key
			session.send({ t = "pshared", m = s }, true)
		end
	end)

	table.insert(c.frameFns, function()
		local id = session.ready() and not session.isHost() and session.myId()

		if id and pvp.gearSent ~= id then
			local g, m = pvp.extraGear()

			pvp.gearSent = id
			session.send({ t = "pgear", g = g, m = m }, true)
		elseif not id then
			pvp.gearSent = nil

			if not session.ready() then
				pvp.sharedMods, pvp.sharedSent = nil, nil -- next session starts base-only until the host says
			end
		end
	end)

	-- Security monitors ask their guard (interactor) on every camera sighting; a match removes the NPCs, so a camera
	-- that saw a player crashed the game (security_monitor canDetectObject: index nil). No guard: it sees nothing.
	local monitor = G.objects and G.objects.getClassData and G.objects.getClassData("security_monitor")

	if monitor and not monitor.pvpGuarded then
		monitor.pvpGuarded = true

		for _, name in ipairs({ "canDetectObject", "onDetectedPlayer", "onDetectedBody" }) do
			local orig = monitor[name]

			if orig then
				monitor[name] = function(self, ...)
					if not self.interactor then
						return false
					end

					return orig(self, ...)
				end
			end
		end
	end

	-- No tips or tutorial popups in a match (e.g. "You have not unlocked this weapon yet" on every pickup).
	local tc = G.tipController
	-- The function under it kept across hot reloads (a flag stayed set while the reload put the original back).
	if tc then
		local addTip = tc.pvpAddTip or tc.addTip
		tc.pvpAddTip = addTip
		tc.addTip = function(self, ...)
			if pvp.match then
				return
			end
			return addTip(self, ...)
		end
	end

	session.on("pdmg", function(msg)
		if not pvp.match or msg.n == session.myId() then
			return
		end

		local w = type(msg.w) == "string" and msg.w or nil

		pvp.note(msg.by, msg.vic, msg.amt)
		pvp.addHit(msg.by, msg.vic, msg.amt, w, msg.full)

		if msg.kill then
			pvp.addKill(msg.by, msg.vic, w, type(msg.wn) == "string" and msg.wn or nil)
		end
	end)

	-- Match stats: a joiner's shots and hits since its last report (pvp.statFlush). Capped: a peer's numbers.
	session.on("pstat", function(msg)
		local e = pvp.match and session.isHost() and pvp.statOf(msg.n)

		if e then
			e.shots = e.shots + math.max(0, math.min(1000, math.floor(tonumber(msg.s) or 0)))
			e.hits = e.hits + math.max(0, math.min(1000, math.floor(tonumber(msg.h) or 0)))
		end
	end)

	-- The host's match result (pvp.sendResult). Comes with or after "tomenu", so not match-gated.
	session.on("pres", function(msg)
		if session.isHost() or type(msg.r) ~= "table" or type(msg.r.players) ~= "table" then
			return
		end

		local r = msg.r

		r.rounds = type(r.rounds) == "table" and r.rounds or {}

		for _, p in ipairs(r.players) do
			if type(p) == "table" then
				p.name = tostring(p.name or "")

				for _, k in ipairs({ "n", "rounds", "kills", "deaths", "acc" }) do
					p[k] = tonumber(p[k]) or 0
				end
			end
		end

		pvp.lastResult = pvp.localResult(r)
		pvp.boardResult = pvp.match and pvp.matchChoice and pvp.lastResult or nil
	end)

	-- Match stats: this player's own shots, whatever the gun (weapon:fire; copies fire on this screen too: not theirs).
	-- A fixed receiver object, removed first: a hot reload runs install again and would count every shot twice.
	if weapons and weapons.EVENTS and weapons.EVENTS.FIRED then
		G.PVP_STAT_RECV = G.PVP_STAT_RECV or {}
		pcall(events.removeFunctionReceiver, events, G.PVP_STAT_RECV, weapons.EVENTS.FIRED)
		events:addFunctionReceiver(G.PVP_STAT_RECV, function(_, w)
			if pvp.match and type(w) == "table" and w.owner == c.players[1] then
				pvp.statOwn("s")
			end
		end, weapons.EVENTS.FIRED)
	end

	-- A map the PVP mod didn't load (the normal map loader, a save) is a normal campaign level. The match ended
	-- only when the map id changed, so the same map came up as PVP again. The host ends it before loading and
	-- tells the joiners first ("pend"), so nobody's copy of the level gets stripped for PVP.
	for _, name in ipairs({ "loadMap", "load" }) do
		local orig = G.game[name]

		G.game[name] = function(...)
			if not pvp.starting and (pvp.match or pvp.asg) and c.net.session.isHost() then
				pvp.endMatch()
				c.net.session.send({ t = "pend" }, true)
			end

			return orig(...)
		end
	end

	session.on("pend", function()
		if not c.net.session.isHost() then
			pvp.endMatch()
		end
	end)

	-- No saves during PVP (Tim 2026-11-22): the level-start autosave ("<Map> - Start") made a PVP match the newest
	-- save, so the campaign's Continue loaded it. Every save path goes through game.beginSaving; quicksave asks canSave.
	G.game.pvpBeginSaving = G.game.pvpBeginSaving or G.game.beginSaving
	G.game.pvpCanSave = G.game.pvpCanSave or G.game.canSave

	G.game.beginSaving = function(...)
		if pvp.match or pvp.starting then
			return
		end

		return G.game.pvpBeginSaving(...)
	end

	if G.game.pvpCanSave then
		G.game.canSave = function(...)
			if pvp.match or pvp.starting then
				return false
			end

			return G.game.pvpCanSave(...)
		end
	end

	session.on("pspawn", function(msg)
		pvp.asg = msg.spots
		pvp.asgMap = msg.map
		pvp.match = true

		if msg.fog ~= nil then
			pvp.fog = msg.fog and true or false
		end

		if msg.ric ~= nil then
			pvp.ric = msg.ric and true or false
		end

		if tonumber(msg.hp) then
			pvp.hp = pvp.snapHp(msg.hp)
		end

		if tonumber(msg.wins) then
			pvp.wins = pvp.snapWins(msg.wins)
		end

		if msg.tn ~= nil then
			pvp.tn, pvp.td = pvp.snapTeams(msg.tn), msg.td ~= false
		end

		if msg.pol ~= nil then
			pvp.pol = msg.pol and true or false
		end

		-- Only the host's pspawn to a (re)joiner carries these; round-start pspawns leave them alone.
		if msg.mode then
			pvp.mode = pvp.modeOf(msg.mode)
		end

		if type(msg.kit) == "table" then
			pvp.kit = msg.kit
		end

		if type(msg.flag) == "table" then
			pvp.flag = msg.flag
		end
		pvp.ledger, pvp.hits = {}, {}
		pvp.board = nil
		textCache = {}

		if mapId() == msg.map then
			pvp.onMap()
		end
	end)

	session.onState(function(state)
		if state == "offline" then
			pvp.endMatch()
		end
	end)

	events:addFunctionReceiver({}, function()
		if pvp.roundReload and pvp.match then
			pvp.roundReload = nil
			c.log.guard("pvp new round", pvp.newRound)
		else
			c.log.guard("pvp map", pvp.onMap)
		end
	end, game.EVENTS.MAP_LOADED)

	session.on("prld", function()
		if not c.net.session.isHost() and pvp.match then
			pvp.roundReload = true
		end
	end)

	-- The zone, board and match state outlived the level: the red circle stayed on the main menu.
	events:addFunctionReceiver({}, function()
		c.log.guard("pvp menu end", pvp.endMatch)
	end, game.EVENTS.RETURNING_TO_MAIN_MENU)

	-- A new round on the same match: after a reset, or after a round reload of a map that builds itself.
	function pvp.newRound()
		if not pvp.match then
			return
		end

		pvp.ledger, pvp.hits = {}, {}
		pvp.fireWid = {}
		textCache = {}

		for _, p in ipairs(c.players.api.all()) do
			p.pvpSpot = nil
			p.pvpDownTried = nil
		end

		pvp.hist = {}
		pvp.scored = nil
		pvp.reroll = nil
		pvp.loadoutOpened = nil
		pvp.phase = "wait"
		pvp.ready = {}
		pvp.waiting = nil
		pvp.roundWin = nil
		pvp.countUntil = nil
		pvp.nextAt = nil
		pvp.zone = nil
		pvp.flag, pvp.flagHold = nil, nil
		pvp.released = nil
		pvp.wipeIfWon()

		if c.net.session.isHost() then
			local spots = pvp.captureSpots()

			pvp.asg = pvp.assign(spots, rosterIds())
			pvp.asgMap = mapId()
			c.net.session.send({ t = "pspawn", map = pvp.asgMap, spots = pvp.asg }, true)
		end

		pvp.loadedAt = now()
		pvp.strip(true)
		pvp.place()
		pvp.stripUntil = now() + STRIP_FOR
		pvp.placeUntil = now() + PLACE_FOR
	end

	events:addFunctionReceiver({}, function()
		c.log.guard("pvp new round", pvp.newRound)
	end, game.EVENTS.RESET_FINISHED)

	table.insert(c.frameFns, function()
		c.log.guard("pvp", pvp.tick)
	end)

	local origDraw = c.pointer and c.pointer.draw

	if origDraw then
		function c.pointer.draw()
			-- Off-screen arrows blink 1 s on / 5 s off while you're alive. While dead (spectating), keep the
			-- HUD up the whole time: the "DEAD - back next level" / Spectating line used to blink with them.
			local me = c.players[1]
			local spectating = me and me.dead

			if pvp.match and not spectating and (now() % LOOP) >= SHOW then
				return
			end

			-- Outlines off leaves the fog stencil up, and that stencil throws away
			-- anything drawn outside the vision cone, including this off-screen line.
			local g = G.love.graphics

			if g.setStencilTest then
				g.setStencilTest()
			end

			if g.setBlendMode then
				g.setBlendMode("alpha")
			end

			if pvp.match then
				pvp.lineDrew = (pvp.lineDrew or 0) + 1

				if not pvp.lineLogged then
					pvp.lineLogged = true
					c.log.info("pvp: pointer line")
				end
			end

			return origDraw()
		end
	end

	if c.pointer and c.pointer.livesText then
		local origLives = c.pointer.livesText

		function c.pointer.livesText(left)
			if pvp.match then
				return nil
			end

			return origLives(left)
		end
	end

	-- Nobody else's view cone (the flashlight-like light) in a match: it gave away where they look, through walls too.
	-- The game turns cones back on in several places (NVG off, vent exit, handleViewConeState): all go through here.
	local origCone = playerActor.enableViewCone

	function playerActor.enableViewCone(self, ...)
		if pvp.match and self ~= c.players[1] and c.players.api.isCoopPlayer(self) then
			return self:disableViewCone()
		end

		return origCone(self, ...)
	end

	-- Teams: your teammates (and you) always outlined, every line in its team's colour (co-op's pointer hooks).
	if c.pointer then
		function c.pointer.lineShow(p)
			local me = c.players[1]

			return pvp.match and me ~= nil and pvp.sameTeam(c.players.api.netId(me), c.players.api.netId(p))
		end

		function c.pointer.lineTint(p)
			local t = pvp.match and pvp.teamOf(c.players.api.netId(p))

			return t and pvp.TEAMS[t].rgb or nil
		end
	end

	-- Teams + fog of war: your fog map also gets what your teammates see. The game builds it from one viewpoint (the
	-- fog buffer's owner, this screen's player); each standing teammate on that buffer is drawn into the same map from
	-- their spot, keeping the brighter pixel, before the game blurs it. Enemies' sight never goes in.
	local fowData = G.shadowMapping and G.shadowMapping.playerFOWBufferData
	local origFow = fowData and (fowData.pvpOrigUpdate or fowData.updateShadowMap)

	if origFow then
		fowData.pvpOrigUpdate = origFow

		function fowData.updateShadowMap(self, ...)
			local r = { origFow(self, ...) }

			if pvp.match and pvp.fog and (pvp.tn or 0) >= 2 then
				c.log.guard("pvp team fog", pvp.teamFog, self, origFow)
			end

			return unpack(r)
		end
	end

	local origRegenTick = playerActor.regenerateHealth

	if origRegen then
		function playerActor.addHealthRegen(self, ...)
			if pvp.match then
				return 0
			end

			return origRegen(self, ...)
		end
	end

	if origRegenTick then
		function playerActor.regenerateHealth(self, ...)
			if pvp.match then
				return
			end

			return origRegenTick(self, ...)
		end
	end

	if G.loadoutSelectionMenu and G.loadoutSelectionMenu.EVENTS then
		events:addFunctionReceiver({}, function()
			c.log.guard("pvp ready", pvp.markReady)
		end, G.loadoutSelectionMenu.EVENTS.MENU_CLOSED)
	end

	local origFrame = render.onFrameFinished

	-- The zone (world space) is drawn right away, under everything. The rest goes into the co-op layout's zones
	-- (c.layout, coop/layout.lua) before the co-op wrap (origFrame) flushes them, so both mods' lines share one stack.
	function render.onFrameFinished(self, ...)
		-- A co-op window over the level (the lobby from the pause menu's Players button): none of the match's
		-- overlays on top of it.
		local covered = c.menu and c.menu.isOpen and c.menu.isOpen()

		if pvp.match and not covered then
			c.log.guard("pvp zone", pvp.drawZone)
			c.log.guard("pvp flag", pvp.drawFlag)

			if pvp.modeDef().draw then
				c.log.guard("pvp mode", pvp.modeDef().draw)
			end
			c.log.guard("pvp board", pvp.drawBoard)
			c.log.guard("pvp winner", pvp.drawWinner)
			c.log.guard("pvp count", pvp.drawCount)
			c.log.guard("pvp kit card", pvp.drawKitCard)
			c.log.guard("pvp damage", pvp.drawDamage)
			c.log.guard("pvp feed", pvp.drawFeed)
		end

		local r = { origFrame(self, ...) }

		-- drawTop: over co-op's HUD too (Roguelike's card picker covers the objective and "Syncing" lines).
		if pvp.match and not covered and pvp.modeDef().drawTop then
			c.log.guard("pvp mode top", pvp.modeDef().drawTop)
		end

		if pvp.match and not covered and pvp.matchChoice then
			c.log.guard("pvp match choice", pvp.drawMatchChoice)
		end

		return unpack(r)
	end

	-- Fog of War option: set where the game applies its own mutators (initWorld, right after initBaseSystems,
	-- before the players exist), so every player's fog buffer is built with it. The campaign playthrough is never
	-- touched; a later campaign load clears it here and the save's own mutators (applied next) set it again.
	local origInitBase = G.game.initBaseSystems

	G.game.initBaseSystems = function(...)
		origInitBase(...)

		local want = pvp.fog and true or false

		if want or pvp.fogSet then
			G.game.fogOfWar = want
			pvp.fogSet = want or nil
			c.log.guard("pvp fog shaders", G.render.setupActorShaders, G.render)
		end

		-- Ricochet party: the game's own mutator (bullets always bounce off walls), every screen.
		local wall = G.walls and G.walls.defaultWallClass

		if wall and (pvp.ric or pvp.ricSet) then
			wall.ricochetAng = pvp.ric and math.rad(180) or wall._ricochetAng
			pvp.ricSet = pvp.ric or nil
		end
	end

	-- No cutscenes in a match. The trigger objects are stripped, but scripts, objectives and NPC events still call
	-- start (all paths go through cutscene.state:start). Installed after co-op's hook, so the host refuses before
	-- co-op revives everyone and sends the scene, and a joiner refuses a scene sent anyway.
	local cst = G.cutscene and G.cutscene.state

	if cst and cst.start then
		local origCs = cst.start

		cst.start = function(self, id, ...)
			if pvp.match then
				c.log.info("pvp: cutscene " .. tostring(id) .. " refused during a match")

				return
			end

			return origCs(self, id, ...)
		end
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
		assert(marks(en) == marks(ru), "pvp i18n placeholders differ: " .. en)
	end

	c.log.info("pvp " .. VERSION .. " loaded")
end

if coop() then
	install()
else
	events:addFunctionReceiver({}, install, game.EVENTS.POST_MODS_LOADED)
end

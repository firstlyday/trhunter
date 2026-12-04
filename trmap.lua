script_author('lovandog')
script_name('Карта Кладов')

local CURRENT_VERSION = '0.2'
local UPDATE_JSON_URL = 'https://raw.githubusercontent.com/firstlyday/trhunter/refs/heads/main/update.json'

local sampev = require 'lib.samp.events'
local imgui = require 'mimgui'
local encoding = require 'encoding'
local ffi = require 'ffi'

encoding.default = 'CP1251'
local u8 = encoding.UTF8
local new = imgui.new

-- =========================================
-- НАСТРОЙКИ И СОСТОЯНИЕ
-- =========================================

local ZONE_EXPIRE_DAYS = 30
local TREASURE_DROP_WINDOW = 15.0
local EXTRA_CP_WINDOW_SEC = 8.0
local CONFIRM_DELAY_SEC = 5.0
local CONFIRM_EXPIRE_SEC = 10.0

local RS = {
    enabled = true,
    isRunning = false,

    pickupModes = {
        'Без создания пикапов',
        'Создавать все пикапы в зоне',
        'Создавать пикапы при вхождении в зону поиска'
    },

    pickupMode = new.int(2),

    prefix = '{6398c9}[TR-HUNTER]{FFFFFF} – ',
    pickupModel = 19197,
    pickupType = 2,
    mapIconSprite = 56,
    gangZoneColor = -16776961,
    restoreColor = -2130706433,
    restoreZoneId = 610,
    zoneExpireDays = ZONE_EXPIRE_DAYS,
    zoneSavedAt = nil,
    lastSessionAt = nil,
    pointDistance = 2.0,
    pointsFile = getWorkingDirectory() .. '\\config\\klad_points.txt',
    configFile = getWorkingDirectory() .. '\\config\\tr_hunter_config.json',
    dropLogFile = getWorkingDirectory() .. '\\config\\trhunter\\drop_log.json',
    activationCommand = 'trmap',
    registeredCommand = nil,

    mainZoneActive = false,
    zonepaste = false,
    mapUsed = false,
    kladZone = nil,
    zone = {
        left = nil,
        up = nil,
        right = nil,
        down = nil
    },
    mainPickups = {},
    pointBlips = {},
    radarPoints = {},
    points = {},
    extraCheckpoints = {},
    maxExtraCheckpoints = 11,

    ui = {
        mainWindow = new.bool(false),
        activeTab = new.int(0),
        settingsSection = new.int(0),
        selectedStatsDay = nil,
        dropSortMode = new.int(0), -- 0: больше всего выпало, 1: меньше всего выпало
        clearDayClickedAt = 0,
        clearAllClickedAt = 0,
        territorySubTab = new.int(0)
    },

    settings = {
        autoMask = new.bool(false),
        autoFlip = new.bool(false),
        flipped = false,
        flipStartTime = nil,
        autoRestoreZone = new.bool(true),
        autoSaveEnabled = new.bool(true),
        duplicateDistance = new.float(2.0),
        mapIconRadius = new.float(150.0)
    },

    drop = {
        windowSeconds = TREASURE_DROP_WINDOW,
        windowUntil = 0,
        maxHistory = 100,
        lastSignature = '',
        lastDropTime = 0,
        sortModes = {
            'больше всего выпало',
            'меньше всего выпало'
        }
    },

    lastAutoSave = 0,
    lastFoundRecordClock = 0,
    lastRadarUpdateClock = 0,
    stats = {
        foundTimestamps = {}
    },
    statsAllTime = false
}

local activationCommandBuffer = new.char[32]()
ffi.copy(activationCommandBuffer, RS.activationCommand)

local PACKET_ARIZONA_CEF = 220
local CEF_DISPLAY_ID = 17
local MAX_DROP_HISTORY = RS.drop.maxHistory

local drops = {}
local selectedStatsDay = RS.ui.selectedStatsDay
local clearDayClickedAt = RS.ui.clearDayClickedAt
local clearAllClickedAt = RS.ui.clearAllClickedAt

local extraCpWindowUntil = 0
local activeExtraCp = nil
local activeExtraTarget = nil
local lastServerCp = nil

-- =========================================
-- КОДИРОВКИ И ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
-- =========================================

local function trim(text)
    return tostring(text or ''):match('^%s*(.-)%s*$') or ''
end

local function isValidUtf8(s)
    local i, len = 1, #s
    while i <= len do
        local b = s:byte(i)
        if b < 0x80 then
            i = i + 1
        elseif b >= 0xC2 and b <= 0xDF then
            local b2 = s:byte(i + 1)
            if not b2 or b2 < 0x80 or b2 > 0xBF then return false end
            i = i + 2
        elseif b >= 0xE0 and b <= 0xEF then
            local b2, b3 = s:byte(i + 1), s:byte(i + 2)
            if not b2 or not b3 or b2 < 0x80 or b2 > 0xBF or b3 < 0x80 or b3 > 0xBF then return false end
            if b == 0xE0 and b2 < 0xA0 then return false end
            if b == 0xED and b2 > 0x9F then return false end
            i = i + 3
        elseif b >= 0xF0 and b <= 0xF4 then
            local b2, b3, b4 = s:byte(i + 1), s:byte(i + 2), s:byte(i + 3)
            if not b2 or not b3 or not b4 or b2 < 0x80 or b2 > 0xBF or b3 < 0x80 or b3 > 0xBF or b4 < 0x80 or b4 > 0xBF then return false end
            if b == 0xF0 and b2 < 0x90 then return false end
            if b == 0xF4 and b2 > 0x8F then return false end
            i = i + 4
        else
            return false
        end
    end
    return true
end

local function normalizeToUtf8(text)
    local str = tostring(text or '')
    if str == '' then return '' end

    if isValidUtf8(str) then
        local okDec, dec = pcall(function() return u8:decode(str) end)
        if okDec and type(dec) == 'string' and dec ~= '' and isValidUtf8(dec) then
            return dec
        end
        return str
    end

    local ok, res = pcall(function() return u8(str) end)
    if ok and type(res) == 'string' then
        return res
    end
    return str
end

local function utf8ToCp1251(text)
    local str = tostring(text or '')
    if str == '' then return '' end
    if isValidUtf8(str) then
        local ok, res = pcall(function() return u8:decode(str) end)
        if ok and type(res) == 'string' and res ~= '' then
            return res
        end
    end
    return str
end

local function readUInt8(bs)
    local v = raknetBitStreamReadInt8(bs)
    if v < 0 then v = v + 256 end
    return v
end

local function readUInt16(bs)
    local v = raknetBitStreamReadInt16(bs)
    if v < 0 then v = v + 65536 end
    return v
end

local function readUInt32(bs)
    local v = raknetBitStreamReadInt32(bs)
    if v < 0 then v = v + 4294967296 end
    return v
end

local function armExtraCheckpointWindow(seconds)
    extraCpWindowUntil = os.clock() + (tonumber(seconds) or EXTRA_CP_WINDOW_SEC)
end

local function isExtraCheckpointWindowActive()
    return os.clock() <= (extraCpWindowUntil or 0)
end

local function startTreasureDropWindow()
    RS.drop.windowUntil = os.clock() + (RS.drop.windowSeconds or TREASURE_DROP_WINDOW)
    armExtraCheckpointWindow(EXTRA_CP_WINDOW_SEC)
end

-- =========================================
-- ПАЛИТРА ИНТЕРФЕЙСА
-- =========================================

local themeColorDefaults = {
    window = {0.08, 0.06, 0.10, 0.92},
    panel = {0.10, 0.08, 0.12, 0.90},
    text = {0.95, 0.90, 1.00, 1.00},
    muted = {0.60, 0.55, 0.70, 1.00},
    accent = {1.00, 0.50, 0.80, 1.00},
    button = {0.20, 0.12, 0.20, 1.00},
    buttonHover = {0.90, 0.40, 0.70, 0.90},
    field = {0.15, 0.10, 0.15, 1.00}
}

local themeColorBuffers = {}
for name, rgba in pairs(themeColorDefaults) do
    themeColorBuffers[name] = new.float[4](rgba[1], rgba[2], rgba[3], rgba[4])
end

local function themeColor(name)
    local c = themeColorBuffers[name]
    return imgui.ImVec4(c[0], c[1], c[2], c[3])
end

local function applyCustomThemeColors()
    local colors = imgui.GetStyle().Colors
    colors[imgui.Col.WindowBg] = themeColor('window')
    colors[imgui.Col.ChildBg] = themeColor('panel')
    colors[imgui.Col.TitleBg] = themeColor('button')
    colors[imgui.Col.TitleBgActive] = themeColor('buttonHover')
    colors[imgui.Col.TitleBgCollapsed] = themeColor('panel')
    colors[imgui.Col.PopupBg] = themeColor('window')
    colors[imgui.Col.Border] = themeColor('accent')
    colors[imgui.Col.Text] = themeColor('text')
    colors[imgui.Col.TextDisabled] = themeColor('muted')
    colors[imgui.Col.Button] = themeColor('button')
    colors[imgui.Col.ButtonHovered] = themeColor('buttonHover')
    colors[imgui.Col.FrameBg] = themeColor('field')
    colors[imgui.Col.Header] = themeColor('button')
    colors[imgui.Col.HeaderHovered] = themeColor('buttonHover')
    colors[imgui.Col.CheckMark] = themeColor('accent')
    colors[imgui.Col.SliderGrab] = themeColor('accent')
    colors[imgui.Col.Separator] = themeColor('accent')
end

local function resetThemeColors()
    for name, rgba in pairs(themeColorDefaults) do
        local c = themeColorBuffers[name]
        c[0], c[1], c[2], c[3] = rgba[1], rgba[2], rgba[3], rgba[4]
    end
end

local function loadThemeColors(data)
    for name, defaults in pairs(themeColorDefaults) do
        local block = data:match('"theme_' .. name .. '"%s*:%s*%[([^%]]+)%]')
        if block then
            local a, b, c, d = block:match('([%d%.%-]+)%s*,%s*([%d%.%-]+)%s*,%s*([%d%.%-]+)%s*,%s*([%d%.%-]+)')
            a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
            if a and b and c and d then
                local buf = themeColorBuffers[name]
                buf[0] = math.max(0.0, math.min(1.0, a))
                buf[1] = math.max(0.0, math.min(1.0, b))
                buf[2] = math.max(0.0, math.min(1.0, c))
                buf[3] = math.max(0.0, math.min(1.0, d))
            else
                local buf = themeColorBuffers[name]
                buf[0], buf[1], buf[2], buf[3] = defaults[1], defaults[2], defaults[3], defaults[4]
            end
        end
    end
end

local function GetThemeTextColor(role)
    if role == 'success' then return themeColor('accent') end
    if role == 'warning' then return themeColor('accent') end
    return themeColor('accent')
end

-- =========================================
-- СООБЩЕНИЯ И ФАЙЛОВЫЕ ПОМОЩНИКИ
-- =========================================

local function message(text)
    if sampAddChatMessage then
        sampAddChatMessage(RS.prefix .. utf8ToCp1251(tostring(text or '')), -1)
    end
end

local function ensureConfigDir()
    local configPath = getWorkingDirectory() .. '\\config'
    local trhunterPath = configPath .. '\\trhunter'
    local tmpPath = trhunterPath .. '\\tmp'

    if doesDirectoryExist and createDirectory then
        if not doesDirectoryExist(configPath) then
            createDirectory(configPath)
        end
        if not doesDirectoryExist(trhunterPath) then
            createDirectory(trhunterPath)
        end
        if not doesDirectoryExist(tmpPath) then
            createDirectory(tmpPath)
        end
    end
end

local function loadDrops()
    drops = {}

    local f = io.open(RS.dropLogFile, 'r')
    if not f then return end

    local content = f:read('*a')
    f:close()

    if not content or content == '' then return end

    local ok, decoded = pcall(decodeJson, content)

    if not ok or type(decoded) ~= 'table' then
        sampAddChatMessage('{FF4444}[DropLog] Ошибка чтения JSON!', -1)
        return
    end

    for _, item in ipairs(decoded) do
        if type(item) == 'table'
            and item.date
            and item.time
            and item.itemId
            and item.amount
            and item.name then

            table.insert(drops, {
                date = tostring(item.date),
                time = tostring(item.time),
                itemId = tonumber(item.itemId),
                amount = tonumber(item.amount),
                name = normalizeToUtf8(tostring(item.name))
            })
        end
    end
end

local function saveDrop(drop)
    ensureConfigDir()

    local drops = {}

    local f = io.open(RS.dropLogFile, 'r')
    if f then
        local content = f:read('*a')
        f:close()

        if content and content ~= '' then
            local ok, decoded = pcall(decodeJson, content)
            if ok and type(decoded) == 'table' then
                drops = decoded
            end
        end
    end

    local found = false

    for _, item in ipairs(drops) do
        if item.name == drop.name and item.date == drop.date then
            item.amount = (tonumber(item.amount) or 0) + (tonumber(drop.amount) or 0)
            item.time = drop.time
            found = true
            break
        end
    end

    if not found then
        table.insert(drops, drop)
    end

    local ok, encoded = pcall(encodeJson, drops)
    if not ok or not encoded then
        sampAddChatMessage('{FF4444}[DropLog] Ошибка кодирования JSON!', -1)
        return
    end

    f = io.open(RS.dropLogFile, 'w')
    if not f then
        sampAddChatMessage('{FF4444}[DropLog] Ошибка записи файла!', -1)
        return
    end

    f:write(encoded)
    f:close()
end

local function recordDrop(name, itemId, amount, source)
    name = trim(normalizeToUtf8(name))
    itemId = tonumber(itemId)
    amount = tonumber(amount)

    if not name or name == '' or not itemId or not amount then
        return
    end

    local now = os.time()
    local signature = tostring(itemId) .. ':' .. tostring(amount) .. ':' .. name

    if signature == RS.drop.lastSignature and (now - (RS.drop.lastDropTime or 0)) <= 3 then
        return
    end

    RS.drop.lastSignature = signature
    RS.drop.lastDropTime = now

    local drop = {
        date = os.date('%Y-%m-%d'),
        time = os.date('%H:%M:%S'),
        itemId = itemId,
        amount = amount,
        name = name
    }

    local found = false

    for _, item in ipairs(drops) do
        if item.name == drop.name and item.date == drop.date then
            item.amount = item.amount + drop.amount
            item.time = drop.time
            found = true
            break
        end
    end

    if not found then
        table.insert(drops, 1, drop)
    end

    while #drops > MAX_DROP_HISTORY do
        table.remove(drops)
    end

    saveDrop(drop)
end

local function processCef(text)
    local eventName =
        text:match("window%.executeEvent%('%s*(.-)%s*',")
        or text:match('window%.executeEvent%("%s*(.-)%s*",')

    if eventName ~= 'event.damageInformer.initializeDamageInfo' then
        return
    end

    if not text:find('"type"%s*:%s*"outgoing"') then
        return
    end

    if not text:find('"imageType"%s*:%s*1') then
        return
    end

    local name = text:match('"name"%s*:%s*"(.-)"')
    local itemId = tonumber(text:match('"imageId"%s*:%s*(%-?%d+)'))
    local amount = tonumber(text:match('"tag"%s*:%s*"%+(%d+)"'))

    lua_thread.create(function()
        wait(400)
        recordDrop(name, itemId, amount, 'CEF')
    end)
end

function onReceivePacket(id, bs)
    if id ~= PACKET_ARIZONA_CEF then return end
    if RS.drop.tracking == false then return end

    if type(raknetBitStreamGetReadOffset) ~= 'function'
        or type(raknetBitStreamSetReadOffset) ~= 'function' then
        return
    end

    local oldOffset = raknetBitStreamGetReadOffset(bs)

    local ok, err = pcall(function()
        raknetBitStreamSetReadOffset(bs, 8)

        local subId = readUInt8(bs)
        if subId ~= CEF_DISPLAY_ID then return end

        readUInt32(bs)

        local len = readUInt16(bs)
        local encoded = readUInt8(bs)

        if len <= 0 or len > 60000 then return end

        local text
        if encoded == 0 then
            text = raknetBitStreamReadString(bs, len)
        else
            text = raknetBitStreamDecodeString(bs, len + 1)
        end

        if type(text) == 'string' and text ~= '' then
            processCef(text)
        end
    end)

    pcall(raknetBitStreamSetReadOffset, bs, oldOffset)

    if not ok then
        print('[DropLog] CEF error: ' .. tostring(err))
    end
end

local function getDayStart(timestamp)
    local t = os.date('*t', timestamp)
    t.hour = 0
    t.min = 0
    t.sec = 0
    return os.time(t)
end

local function getNextDay(timestamp)
    local t = os.date('*t', getDayStart(timestamp))
    t.day = t.day + 1
    t.hour = 0
    t.min = 0
    t.sec = 0
    return os.time(t)
end

local function getStatsPeriods(now)
    local current = os.date('*t', now)
    local dayStart = os.time({
        year = current.year,
        month = current.month,
        day = current.day,
        hour = 0,
        min = 0,
        sec = 0
    })
    local daysFromMonday = (current.wday + 5) % 7
    local weekStart = dayStart - daysFromMonday * 24 * 60 * 60
    local monthStart = os.time({
        year = current.year,
        month = current.month,
        day = 1,
        hour = 0,
        min = 0,
        sec = 0
    })
    return dayStart, weekStart, monthStart
end

local function countFoundInPeriod(startTime, now)
    local count = 0
    for _, timestamp in ipairs(RS.stats.foundTimestamps) do
        if type(timestamp) == 'number' and timestamp >= startTime and timestamp <= now then
            count = count + 1
        end
    end
    return count
end

local function getTreasureStats()
    local now = os.time()
    local dayStart, weekStart, monthStart = getStatsPeriods(now)
    return {
        hour = countFoundInPeriod(now - 3600, now),
        today = countFoundInPeriod(dayStart, now),
        week = countFoundInPeriod(weekStart, now),
        month = countFoundInPeriod(monthStart, now)
    }
end

local function countFoundOnDay(day)
    local startTime = getDayStart(day)
    local endTime = getNextDay(startTime)
    local count = 0

    for _, timestamp in ipairs(RS.stats.foundTimestamps) do
        if type(timestamp) == 'number' and timestamp >= startTime and timestamp < endTime then
            count = count + 1
        end
    end

    return count
end

local function getStatsDateLabel(timestamp)
    return os.date('%d.%m.%Y', timestamp)
end

local function getDropStatsOnDay(day)
    local result = {}
    local total = 0
    local dateStr = os.date('%Y-%m-%d', getDayStart(day))

    for _, drop in ipairs(drops) do
        if drop.date == dateStr and drop.name and drop.name ~= '' then
            local amt = tonumber(drop.amount) or 1
            result[drop.name] = (result[drop.name] or 0) + amt
            total = total + amt
        end
    end

    return result, total
end

local function getDropItemsForCurrentMode(day)
    if RS.statsAllTime then
        local result = {}
        local total = 0

        for _, drop in ipairs(drops) do
            if drop.name and drop.name ~= '' then
                local amt = tonumber(drop.amount) or 1
                result[drop.name] = (result[drop.name] or 0) + amt
                total = total + amt
            end
        end

        return result, total
    end

    return getDropStatsOnDay(day)
end

local function getDropStatsPeriods()
    local now = os.time()
    local dayStart, weekStart, monthStart = getStatsPeriods(now)

    local result = {
        hour = 0,
        today = 0,
        week = 0,
        month = 0,
        all = 0
    }

    for _, drop in ipairs(drops) do
        local dateStr = tostring(drop.date or '')
        local timeStr = tostring(drop.time or '00:00:00')
        local y, m, d = dateStr:match('^(%d+)%-(%d+)%-(%d+)$')
        local hh, mm, ss = timeStr:match('^(%d+):(%d+):(%d+)$')
        local ts = nil
        if y and m and d and hh and mm and ss then
            ts = os.time({
                year = tonumber(y),
                month = tonumber(m),
                day = tonumber(d),
                hour = tonumber(hh),
                min = tonumber(mm),
                sec = tonumber(ss)
            })
        end

        local amt = tonumber(drop.amount) or 1
        result.all = result.all + amt

        if ts then
            if ts >= now - 3600 and ts <= now then
                result.hour = result.hour + amt
            end
            if ts >= dayStart and ts <= now then
                result.today = result.today + amt
            end
            if ts >= weekStart and ts <= now then
                result.week = result.week + amt
            end
            if ts >= monthStart and ts <= now then
                result.month = result.month + amt
            end
        end
    end

    return result
end

-- =========================================
-- СОХРАНЕНИЕ И ЗАГРУЗКА ТОЧЕК И КОНФИГА
-- =========================================

function savePoints()
    ensureConfigDir()
    local file = io.open(RS.pointsFile, 'w')
    if not file then
        message('Ошибка сохранения точек!')
        return false
    end

    for _, point in ipairs(RS.points) do
        file:write(string.format('%.6f|%.6f|%.6f\n', point.x, point.y, point.z))
    end

    file:close()
    return true
end

function loadPoints()
    local file = io.open(RS.pointsFile, 'r')
    if not file then return end

    RS.points = {}
    for line in file:lines() do
        local x, y, z = line:match('^([^|]+)|([^|]+)|([^|]+)$')
        x, y, z = tonumber(x), tonumber(y), tonumber(z)
        if x and y and z then
            table.insert(RS.points, {x = x, y = y, z = z})
        end
    end

    file:close()
end

local function recordFoundTreasure()
    local clock = os.clock()
    if clock - RS.lastFoundRecordClock < 2 then
        return
    end

    RS.lastFoundRecordClock = clock
    armExtraCheckpointWindow(EXTRA_CP_WINDOW_SEC)

    local now = os.time()
    table.insert(RS.stats.foundTimestamps, now)

    local cutoff = now - 35 * 24 * 60 * 60
    local recent = {}
    for _, timestamp in ipairs(RS.stats.foundTimestamps) do
        if type(timestamp) == 'number' and timestamp >= cutoff and timestamp <= now then
            table.insert(recent, timestamp)
        end
    end

    RS.stats.foundTimestamps = recent
    saveConfig()
end

local function jsonValue(data, key)
    local pattern = '"' .. key .. '"%s*:%s*([^,%}%s]+)'
    return data:match(pattern)
end

function saveConfig()
    ensureConfigDir()
    local file = io.open(RS.configFile, 'w')
    if not file then
        message('Ошибка сохранения config.json!')
        return false
    end

    local function bool(value)
        return value and 'true' or 'false'
    end

    local left = RS.zone.left and string.format('%.6f', RS.zone.left) or 'null'
    local up = RS.zone.up and string.format('%.6f', RS.zone.up) or 'null'
    local right = RS.zone.right and string.format('%.6f', RS.zone.right) or 'null'
    local down = RS.zone.down and string.format('%.6f', RS.zone.down) or 'null'

    local tsValues = {}
    for _, timestamp in ipairs(RS.stats.foundTimestamps) do
        if type(timestamp) == 'number' then
            table.insert(tsValues, tostring(math.floor(timestamp)))
        end
    end

    local cpItems = {}
    for _, cp in ipairs(RS.extraCheckpoints or {}) do
        if type(cp) == 'table' and cp.x and cp.y and cp.z then
            table.insert(cpItems, string.format('{"x": %.6f, "y": %.6f, "z": %.6f}', cp.x, cp.y, cp.z))
        end
    end

    local themeLines = {}
    for _, n in ipairs({'window', 'panel', 'text', 'muted', 'accent', 'button', 'buttonHover', 'field'}) do
        local c = themeColorBuffers[n]
        table.insert(themeLines, string.format('    "theme_%s": [%.4f, %.4f, %.4f, %.4f],\n', n, c[0], c[1], c[2], c[3]))
    end

    file:write(string.format([[
{
    "autoSaveEnabled": %s,
    "autoMask": %s,
    "autoFlip": %s,
    "autoRestoreZone": %s,
    "pickupMode": %d,
    "duplicateDistance": %.2f,
    "mapIconRadius": %.1f,
    "activationCommand": "%s",
    "foundTimestamps": [%s],
    "extraCheckpoints": [%s],
%s    "lastSessionAt": %s,
    "lastZone": {
        "left": %s,
        "up": %s,
        "right": %s,
        "down": %s,
        "savedAt": %s
    }
}
]],
        bool(RS.settings.autoSaveEnabled[0]),
        bool(RS.settings.autoMask[0]),
        bool(RS.settings.autoFlip[0]),
        bool(RS.settings.autoRestoreZone[0]),
        RS.pickupMode[0],
        RS.settings.duplicateDistance[0],
        RS.settings.mapIconRadius[0],
        RS.activationCommand,
        table.concat(tsValues, ', '),
        table.concat(cpItems, ', '),
        table.concat(themeLines),
        RS.lastSessionAt and tostring(math.floor(RS.lastSessionAt)) or 'null',
        left,
        up,
        right,
        down,
        RS.zoneSavedAt and tostring(math.floor(RS.zoneSavedAt)) or 'null'
    ))

    file:close()
    return true
end

function loadConfig()
    local file = io.open(RS.configFile, 'r')
    if not file then return false end

    local data = file:read('*a')
    file:close()
    if not data or data == '' then return false end

    loadThemeColors(data)

    RS.stats.foundTimestamps = {}
    local timestampsBlock = data:match('"foundTimestamps"%s*:%s*%[([^%]]*)%]')
    if timestampsBlock then
        for value in timestampsBlock:gmatch('%d+') do
            local timestamp = tonumber(value)
            if timestamp then
                table.insert(RS.stats.foundTimestamps, timestamp)
            end
        end
    end

    local function readBool(key, current)
        local value = jsonValue(data, key)
        if value == 'true' then return true end
        if value == 'false' then return false end
        return current
    end

    RS.settings.autoSaveEnabled[0] = readBool('autoSaveEnabled', RS.settings.autoSaveEnabled[0])
    RS.settings.autoMask[0] = readBool('autoMask', RS.settings.autoMask[0])
    RS.settings.autoFlip[0] = readBool('autoFlip', RS.settings.autoFlip[0])
    RS.settings.autoRestoreZone[0] = readBool('autoRestoreZone', RS.settings.autoRestoreZone[0])

    local pickupMode = tonumber(jsonValue(data, 'pickupMode'))
    if pickupMode and pickupMode >= 0 and pickupMode < #RS.pickupModes then
        RS.pickupMode[0] = math.floor(pickupMode)
    end

    local duplicateDistance = tonumber(jsonValue(data, 'duplicateDistance'))
    if duplicateDistance and duplicateDistance >= 0.5 and duplicateDistance <= 10.0 then
        RS.settings.duplicateDistance[0] = duplicateDistance
    end

    local mapIconRadius = tonumber(jsonValue(data, 'mapIconRadius'))
    if mapIconRadius and mapIconRadius >= 10.0 and mapIconRadius <= 500.0 then
        RS.settings.mapIconRadius[0] = mapIconRadius
    end

    local activationCommand = data:match('"activationCommand"%s*:%s*"([%w_]+)"')
    if activationCommand and #activationCommand > 0 and #activationCommand <= 24 then
        RS.activationCommand = activationCommand:lower()
        ffi.copy(activationCommandBuffer, RS.activationCommand)
    end

    local zoneData = data:match('"lastZone"%s*:%s*{([^}]+)}')
    if zoneData then
        local function zoneNumber(key)
            local value = zoneData:match('"' .. key .. '"%s*:%s*([^,%}%s]+)')
            if not value or value == 'null' then return nil end
            return tonumber(value)
        end

        local left = zoneNumber('left')
        local up = zoneNumber('up')
        local right = zoneNumber('right')
        local down = zoneNumber('down')
        if left and up and right and down then
            RS.zone.left = left
            RS.zone.up = up
            RS.zone.right = right
            RS.zone.down = down
            local savedAtVal = zoneData:match('"savedAt"%s*:%s*([^,%}%s]+)')
            RS.zoneSavedAt = (savedAtVal and savedAtVal ~= 'null') and tonumber(savedAtVal) or nil
            RS.mainZoneActive = RS.settings.autoRestoreZone[0]
        end
    end

    local now = tonumber(os.time()) or 0
    local previousSession = tonumber(jsonValue(data, 'lastSessionAt'))
    local expireDays = tonumber(RS.zoneExpireDays) or ZONE_EXPIRE_DAYS
    if previousSession and (now - previousSession) >= expireDays * 24 * 60 * 60 then
        RS.zone.left, RS.zone.up, RS.zone.right, RS.zone.down = nil, nil, nil, nil
        RS.zoneSavedAt = nil
        RS.mainZoneActive = false
        message('Координаты старой зоны сброшены: скрипт не запускался более ' .. expireDays .. ' дней.')
    end

    RS.extraCheckpoints = {}
    local cpBlock = data:match('"extraCheckpoints"%s*:%s*%[(.-)%]')
    if cpBlock then
        for obj in cpBlock:gmatch('{(.-)}') do
            local x = tonumber(obj:match('"x"%s*:%s*([%d%.%-]+)'))
            local y = tonumber(obj:match('"y"%s*:%s*([%d%.%-]+)'))
            local z = tonumber(obj:match('"z"%s*:%s*([%d%.%-]+)'))
            if x and y and z and #RS.extraCheckpoints < (RS.maxExtraCheckpoints or 11) then
                table.insert(RS.extraCheckpoints, {x = x, y = y, z = z})
            end
        end
    end

    RS.lastSessionAt = now
    saveConfig()
    return true
end

local function getConfirmState(clickedAt)
    if type(clickedAt) ~= 'number' or clickedAt <= 0 then
        return 'idle', 0
    end

    local elapsed = os.clock() - clickedAt
    if elapsed < CONFIRM_DELAY_SEC then
        return 'waiting', math.ceil(CONFIRM_DELAY_SEC - elapsed)
    elseif elapsed <= (CONFIRM_DELAY_SEC + CONFIRM_EXPIRE_SEC) then
        return 'ready', math.ceil((CONFIRM_DELAY_SEC + CONFIRM_EXPIRE_SEC) - elapsed)
    else
        return 'idle', 0
    end
end

local function rewriteDropLogFile()
    ensureConfigDir()
    local f = io.open(RS.dropLogFile, 'w')
    if not f then
        sampAddChatMessage('{FF4444}[DropLog] Ошибка перезаписи файла!', -1)
        return false
    end

    for i = #drops, 1, -1 do
        local drop = drops[i]
        f:write(string.format(
            '%s\t%s\t%d\t%d\t%s\n',
            drop.date,
            drop.time,
            drop.itemId,
            drop.amount,
            tostring(drop.name or ''):gsub('[\t\r\n]', ' ')
        ))
    end

    f:close()
    return true
end

local function clearDropByDay(day)
    local targetDate = os.date('%Y-%m-%d', getDayStart(day))
    local remaining = {}
    local removedCount = 0

    for _, drop in ipairs(drops) do
        if drop.date == targetDate then
            removedCount = removedCount + (tonumber(drop.amount) or 1)
        else
            table.insert(remaining, drop)
        end
    end

    drops = remaining
    rewriteDropLogFile()
    message('Дроп за ' .. getStatsDateLabel(day) .. ' очищен (удалено шт.: ' .. removedCount .. ').')
end

local function clearAllStats()
    drops = {}
    RS.stats.foundTimestamps = {}
    RS.drop.lastSignature = ''
    RS.drop.lastDropTime = 0
    RS.lastFoundRecordClock = 0

    rewriteDropLogFile()
    saveConfig()
    message('Статистика кладов и выпавших предметов за всё время очищена.')
end

-- =========================================
-- ТОЧКИ, ПИКАПЫ, ИКОНКИ РАДАРА И ТЕРРИТОРИЯ
-- =========================================

function isPointAlreadySaved(x, y, z)
    local distanceLimit = RS.settings.duplicateDistance[0]
    local distanceLimitSquared = distanceLimit * distanceLimit

    for _, point in ipairs(RS.points) do
        local dx = x - point.x
        local dy = y - point.y
        local dz = z - point.z
        if (dx * dx + dy * dy + dz * dz) <= distanceLimitSquared then
            return true
        end
    end
    return false
end

local function clearMainPickups()
    for _, pickup in ipairs(RS.mainPickups) do
        if pickup and type(removePickup) == 'function' then
            pcall(removePickup, pickup)
        end
    end
    for i = #RS.mainPickups, 1, -1 do
        RS.mainPickups[i] = nil
    end
end

local function clearPointBlips()
    for _, entry in ipairs(RS.pointBlips) do
        if entry and entry.blip and type(removeBlip) == 'function' then
            pcall(removeBlip, entry.blip)
        end
    end
    for i = #RS.pointBlips, 1, -1 do
        RS.pointBlips[i] = nil
    end
end

local function createSpritePointBlip(x, y, z)
    local spriteId = RS.mapIconSprite or 56
    if type(addSpriteBlipForCoord) == 'function' then
        local ok, blip = pcall(addSpriteBlipForCoord, x, y, z, spriteId)
        if ok and blip then
            return blip
        end
    end

    if type(addBlipForCoord) == 'function' then
        local ok, blip = pcall(addBlipForCoord, x, y, z)
        if ok and blip then
            if type(setBlipSprite) == 'function' then
                pcall(setBlipSprite, blip, 1)
            end
            if type(changeBlipDisplay) == 'function' then
                pcall(changeBlipDisplay, blip, 3)
            end
            return blip
        end
    end

    return nil
end

local function updateRadarBlipsByRadius()
    if not doesCharExist(PLAYER_PED) or #RS.radarPoints == 0 then
        if #RS.pointBlips > 0 then
            clearPointBlips()
        end
        return
    end

    local maxDist = RS.settings.mapIconRadius and RS.settings.mapIconRadius[0] or 150.0
    local removeDist = maxDist + 15.0
    local px, py, pz = getCharCoordinates(PLAYER_PED)

    for i = #RS.pointBlips, 1, -1 do
        local item = RS.pointBlips[i]
        local dist = getDistanceBetweenCoords3d(item.x, item.y, item.z, px, py, pz)
        if dist > removeDist then
            if item.blip and type(removeBlip) == 'function' then
                pcall(removeBlip, item.blip)
            end
            table.remove(RS.pointBlips, i)
        end
    end

    for _, pt in ipairs(RS.radarPoints) do
        local dist = getDistanceBetweenCoords3d(pt.x, pt.y, pt.z, px, py, pz)
        if dist <= maxDist then
            local exists = false
            for _, item in ipairs(RS.pointBlips) do
                if math.abs(item.x - pt.x) < 0.01
                    and math.abs(item.y - pt.y) < 0.01
                    and math.abs(item.z - pt.z) < 0.01 then
                    exists = true
                    break
                end
            end

            if not exists then
                local blip = createSpritePointBlip(pt.x, pt.y, pt.z)
                if blip then
                    table.insert(RS.pointBlips, {
                        blip = blip,
                        x = pt.x,
                        y = pt.y,
                        z = pt.z
                    })
                end
            end
        end
    end
end

local function isPointInsideBounds(point, l, u, r, d)
    if not l or not u or not r or not d then
        return false
    end
    local minX, maxX = math.min(l, r), math.max(l, r)
    local minY, maxY = math.min(u, d), math.max(u, d)
    return point.x >= minX and point.x <= maxX and point.y >= minY and point.y <= maxY
end

function checkPointsInZone()
    clearMainPickups()
    RS.radarPoints = {}

    if RS.pickupMode[0] == 0 then
        updateRadarBlipsByRadius()
        return
    end

    if not RS.zone.left or not RS.zone.up or not RS.zone.right or not RS.zone.down then
        updateRadarBlipsByRadius()
        return
    end

    local found = 0
    for _, point in ipairs(RS.points) do
        if isPointInsideBounds(point, RS.zone.left, RS.zone.up, RS.zone.right, RS.zone.down) then
            table.insert(RS.radarPoints, point)
            if RS.pickupMode[0] == 1 then
                local pickup = createPickup(RS.pickupModel, RS.pickupType, point.x, point.y, point.z)
                if pickup then
                    table.insert(RS.mainPickups, pickup)
                end
            end
            found = found + 1
        end
    end

    updateRadarBlipsByRadius()
    message('Найдено точек: {3cb043}' .. found .. '{FFFFFF}. Создано пикапов: {3cb043}' .. #RS.mainPickups)
end

function savePointIfNew()
    if not doesCharExist(PLAYER_PED) then return false end
    local x, y, z = getCharCoordinates(PLAYER_PED)

    if isPointAlreadySaved(x, y, z) then
        return false
    end

    table.insert(RS.points, {x = x, y = y, z = z})
    savePoints()

    message('{3cb043}Новая точка сохранена! Всего: ' .. #RS.points)

    if RS.mainZoneActive then
        checkPointsInZone()
    end
    return true
end

local function getDistanceToPoint(point)
    if not doesCharExist(PLAYER_PED) then
        return nil
    end
    local x, y, z = getCharCoordinates(PLAYER_PED)
    local dx = x - point.x
    local dy = y - point.y
    local dz = z - point.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function deletePointByIndex(index)
    if not RS.points[index] then
        return
    end
    table.remove(RS.points, index)
    savePoints()
    if RS.mainZoneActive then
        checkPointsInZone()
    end
    message('Точка №' .. index .. ' удалена!')
end

function addGangZone(id, l, u, r, d, color)
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt16(bs, id)
    raknetBitStreamWriteFloat(bs, l)
    raknetBitStreamWriteFloat(bs, u)
    raknetBitStreamWriteFloat(bs, r)
    raknetBitStreamWriteFloat(bs, d)
    raknetBitStreamWriteInt32(bs, color)
    raknetEmulRpcReceiveBitStream(108, bs)
    raknetDeleteBitStream(bs)
end

function removeGangZone(id)
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt16(bs, id)
    raknetEmulRpcReceiveBitStream(120, bs)
    raknetDeleteBitStream(bs)
end

-- =========================================
-- РУЧНОЕ ОБНОВЛЕНИЕ
-- =========================================

local updateState = {
    checking = false,
    downloading = false,
    checkedOnce = false,
    available = false,
    remoteVersion = nil,
    downloadUrl = nil,
    statusText = 'Не проверялось'
}

local function parseVersionParts(ver)
    local parts = {}
    for num in tostring(ver or ''):gmatch('%d+') do
        table.insert(parts, tonumber(num) or 0)
    end
    return parts
end

local function isNewerVersion(remoteVer, localVer)
    local r = parseVersionParts(remoteVer)
    local l = parseVersionParts(localVer)
    local maxLen = math.max(#r, #l)
    for i = 1, maxLen do
        local rv = r[i] or 0
        local lv = l[i] or 0
        if rv > lv then return true end
        if rv < lv then return false end
    end
    return false
end

local function getFileSize(path)
    local f = io.open(path, 'rb')
    if not f then return 0 end
    local size = f:seek('end') or 0
    f:close()
    return size
end

local function installDownloadedScript(tempFile, targetPath)
    local size = getFileSize(tempFile)
    if size <= 100 then
        pcall(os.remove, tempFile)
        return false, 'скачан пустой файл'
    end

    pcall(os.remove, targetPath)
    local renamed, renErr = os.rename(tempFile, targetPath)
    if renamed then
        return true, nil
    end

    local src = io.open(tempFile, 'rb')
    if not src then
        pcall(os.remove, tempFile)
        return false, tostring(renErr or 'не удалось открыть временный файл')
    end
    local content = src:read('*a')
    src:close()

    local dst = io.open(targetPath, 'wb')
    if not dst then
        pcall(os.remove, tempFile)
        return false, tostring(renErr or 'ресурс занят')
    end
    dst:write(content or '')
    dst:close()
    pcall(os.remove, tempFile)

    if getFileSize(targetPath) > 100 then
        return true, nil
    end

    return false, tostring(renErr or 'ошибка записи файла')
end

local function downloadWithBusyRetry(url, destPath, onFinished)
    local attempts = 0
    local maxAttempts = 4

    local function runAttempt()
        attempts = attempts + 1
        local finished = false

        local function done(okFlag, info)
            if finished then return end
            finished = true
            if type(onFinished) == 'function' then
                onFinished(okFlag, info)
            end
        end

        local ok, callErr = pcall(downloadUrlToFile, url, destPath, function(_, status)
            if status == 58 then
                local sz = getFileSize(destPath)
                if sz > 100 then
                    done(true, status)
                end
            end
        end)

        if ok then
            lua_thread.create(function()
                local prevSize = -1
                local stableTicks = 0

                for _ = 1, 150 do
                    wait(100)
                    if finished then return end

                    local curSize = getFileSize(destPath)
                    if curSize > 100 then
                        if curSize == prevSize then
                            stableTicks = stableTicks + 1
                            if stableTicks >= 5 then
                                done(true, 'size_ready')
                                return
                            end
                        else
                            stableTicks = 0
                            prevSize = curSize
                        end
                    end
                end

                local finalSize = getFileSize(destPath)
                if finalSize > 100 then
                    done(true, 'final_size')
                else
                    done(false, 'таймаут скачивания (размер ' .. tostring(finalSize) .. ' Б)')
                end
            end)
            return
        end

        local errText = tostring(callErr or '')
        if attempts < maxAttempts and errText:lower():find('busy', 1, true) then
            lua_thread.create(function()
                wait(1200 * attempts)
                runAttempt()
            end)
        else
            done(false, errText)
        end
    end

    runAttempt()
end

local function checkUpdateAvailability(notifyUser)
    if updateState.checking then
        if notifyUser then
            message('Проверка обновления уже выполняется...')
        end
        return
    end

    if type(downloadUrlToFile) ~= 'function' then
        updateState.statusText = 'downloadUrlToFile недоступна'
        if notifyUser then
            message('Функция загрузки недоступна.')
        end
        return
    end

    updateState.checking = true
    updateState.statusText = 'Проверяю обновление...'

    lua_thread.create(function()
        ensureConfigDir()

        local stamp = tostring(os.time()) .. '_' .. tostring(math.floor((os.clock() % 1) * 1000))
        local tempJson = getWorkingDirectory() .. '\\config\\trhunter\\tmp\\update_' .. stamp .. '.json'

        local okJson, callErr = pcall(downloadUrlToFile, UPDATE_JSON_URL, tempJson, function(_, status)
            if status == 58 then
                local f = io.open(tempJson, 'r')
                if not f then
                    updateState.checking = false
                    updateState.statusText = 'Ошибка чтения манифеста'
                    return
                end
                local raw = f:read('*a')
                f:close()
                pcall(os.remove, tempJson)

                local remoteVer = raw and raw:match('"version"%s*:%s*"([^"]+)"')
                local downloadUrl = raw and raw:match('"url"%s*:%s*"([^"]+)"')

                updateState.checking = false
                updateState.checkedOnce = true

                if not remoteVer or not downloadUrl or downloadUrl == '' then
                    updateState.available = false
                    updateState.statusText = 'Некорректный update.json'
                    if notifyUser then
                        message('Не удалось прочитать данные из update.json.')
                    end
                    return
                end

                updateState.remoteVersion = remoteVer
                updateState.downloadUrl = downloadUrl

                if isNewerVersion(remoteVer, CURRENT_VERSION) then
                    updateState.available = true
                    updateState.statusText = 'Доступна версия ' .. remoteVer
                    if notifyUser then
                        message('Доступно обновление ' .. remoteVer .. '. Скачайте его в меню или командой /updateklad.')
                    end
                else
                    updateState.available = false
                    updateState.statusText = 'Установлена актуальная версия (' .. CURRENT_VERSION .. ')'
                    if notifyUser then
                        message('У вас установлена актуальная версия ' .. CURRENT_VERSION .. '.')
                    end
                end
            end
        end)

        if not okJson then
            pcall(os.remove, tempJson)
            updateState.checking = false
            updateState.statusText = 'Ошибка запроса: ' .. tostring(callErr)
            if notifyUser then
                message('Ошибка проверки обновления: ' .. tostring(callErr))
            end
        end
    end)
end

local function downloadAndInstallUpdateManual()
    if updateState.downloading then
        message('Обновление уже скачивается...')
        return
    end

    if not updateState.available or not updateState.downloadUrl or updateState.downloadUrl == '' then
        message('Новое обновление не найдено. Сначала выполните проверку.')
        return
    end

    local scriptObj = thisScript()
    local currentPath = scriptObj and scriptObj.path
    if not currentPath or currentPath == '' then
        message('Ошибка обновления: не удалось определить путь скрипта.')
        return
    end

    updateState.downloading = true
    updateState.statusText = 'Скачиваю версию ' .. tostring(updateState.remoteVersion) .. '...'
    message('Скачиваю обновление ' .. tostring(updateState.remoteVersion) .. '...')

    lua_thread.create(function()
        ensureConfigDir()
        local stamp = tostring(os.time()) .. '_' .. tostring(math.floor((os.clock() % 1) * 1000))
        local tempFile = getWorkingDirectory() .. '\\config\\trhunter\\tmp\\trmap_' .. stamp .. '.tmp'

        downloadWithBusyRetry(updateState.downloadUrl, tempFile, function(success, reason)
            updateState.downloading = false

            if not success then
                pcall(os.remove, tempFile)
                updateState.statusText = 'Ошибка: ' .. tostring(reason)
                message('Ошибка скачивания обновления: ' .. tostring(reason))
                return
            end

            local installed, installErr = installDownloadedScript(tempFile, currentPath)
            if installed then
                updateState.available = false
                updateState.statusText = 'Обновлено до ' .. tostring(updateState.remoteVersion)
                message('Обновлено до версии ' .. tostring(updateState.remoteVersion) .. '. Перезагрузка...')
                lua_thread.create(function()
                    wait(500)
                    if thisScript() and type(thisScript().reload) == 'function' then
                        thisScript():reload()
                    end
                end)
            else
                updateState.statusText = 'Ошибка установки: ' .. tostring(installErr)
                message('Ошибка установки обновления: ' .. tostring(installErr))
            end
        end)
    end)
end

local function registerActivationCommand(command)
    if type(sampUnregisterChatCommand) == 'function' and RS.registeredCommand then
        sampUnregisterChatCommand(RS.registeredCommand)
    end

    sampRegisterChatCommand('cpwait', function(args)
        local sec = tonumber(trim(args))
        if not sec or sec <= 0 then
            sec = EXTRA_CP_WINDOW_SEC
        end
        armExtraCheckpointWindow(sec)
        message(string.format('Таймер ожидания чекпоинта запущен на %.1f сек.', sec))
    end)

    sampRegisterChatCommand('checkupdate', function()
        checkUpdateAvailability(true)
    end)

    sampRegisterChatCommand('updateklad', function()
        downloadAndInstallUpdateManual()
    end)

    sampRegisterChatCommand(command, function()
        RS.ui.mainWindow[0] = not RS.ui.mainWindow[0]
    end)
    RS.registeredCommand = command
end

local restoreZone

local function applyActivationCommand()
    local command = ffi.string(activationCommandBuffer):match('^%s*(.-)%s*$')
    command = command and command:lower() or ''

    if command == '' or #command > 24 or not command:match('^[%w_]+$') then
        message('Некорректная команда. Используй только латинские буквы, цифры и _.')
        ffi.copy(activationCommandBuffer, RS.activationCommand)
        return
    end

    if command == RS.activationCommand then
        message('Эта команда уже установлена.')
        return
    end

    if RS.registeredCommand and type(sampUnregisterChatCommand) ~= 'function' then
        message('Не удалось изменить команду: sampUnregisterChatCommand недоступна.')
        ffi.copy(activationCommandBuffer, RS.activationCommand)
        return
    end

    registerActivationCommand(command)
    RS.activationCommand = command
    saveConfig()
    message('Команда активации изменена: /' .. command)
end

-- Сохранение и удаление точек ДОП кладов
local activeExtraBlip = nil
local extraTargetBlips = {}

local function sendClientRaceCheckpoint(x, y, z, size)
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteFloat(bs, x)
    raknetBitStreamWriteFloat(bs, y)
    raknetBitStreamWriteFloat(bs, z)
    raknetBitStreamWriteFloat(bs, x)
    raknetBitStreamWriteFloat(bs, y)
    raknetBitStreamWriteFloat(bs, z)
    raknetBitStreamWriteFloat(bs, size or 2.0)
    raknetEmulRpcReceiveBitStream(38, bs)
    raknetDeleteBitStream(bs)
end

local function disableClientRaceCheckpoint()
    local bs = raknetNewBitStream()
    raknetEmulRpcReceiveBitStream(39, bs)
    raknetDeleteBitStream(bs)
end

local function clearActiveExtraTarget()
    if type(disableClientRaceCheckpoint) == 'function' then
        pcall(disableClientRaceCheckpoint)
    end
    if type(removeBlip) == 'function' then
        for i = #extraTargetBlips, 1, -1 do
            local blip = extraTargetBlips[i]
            if blip then pcall(removeBlip, blip) end
            extraTargetBlips[i] = nil
        end
        if #extraTargetBlips == 0 and activeExtraBlip then
            pcall(removeBlip, activeExtraBlip)
        end
    end
    activeExtraCp = nil
    activeExtraBlip = nil
    activeExtraTarget = nil
end

local function setExtraTarget(x, y, z)
    clearActiveExtraTarget()

    sendClientRaceCheckpoint(x, y, z, 2.0)
    activeExtraCp = true

    if type(addBlipForCoord) == 'function' then
        local ok, blip = pcall(addBlipForCoord, x, y, z)
        if ok and blip then
            if type(changeBlipColour) == 'function' then
                pcall(changeBlipColour, blip, 0)
            end
            if type(changeBlipDisplay) == 'function' then
                pcall(changeBlipDisplay, blip, 3)
            end
            activeExtraBlip = blip
            extraTargetBlips[#extraTargetBlips + 1] = blip
        end
    end

    activeExtraTarget = {x = x, y = y, z = z}
    message(string.format('Красная метка установлена: %.1f, %.1f, %.1f', x, y, z))
end

local function removeExtraCheckpointAt(x, y, z, radius)
    if not x or not y or not z then return false end
    local r = radius or 3.5
    local r2 = r * r
    local removed = false

    for i = #RS.extraCheckpoints, 1, -1 do
        local cp = RS.extraCheckpoints[i]
        local dx, dy, dz = x - cp.x, y - cp.y, z - cp.z
        if (dx * dx + dy * dy + dz * dz) <= r2 then
            table.remove(RS.extraCheckpoints, i)
            removed = true
        end
    end

    if removed then
        if activeExtraTarget then
            local dx = activeExtraTarget.x - x
            local dy = activeExtraTarget.y - y
            local dz = activeExtraTarget.z - z
            if (dx * dx + dy * dy + dz * dz) <= r2 then
                clearActiveExtraTarget()
            end
        end
        saveConfig()
        message(string.format('Доп. клад собран и удалён из списка (осталось: %d)', #RS.extraCheckpoints))
    end
    return removed
end

local function saveExtraCheckpointCoords(x, y, z)
    if not x or not y or not z then return false end

    local limit = RS.maxExtraCheckpoints or 11
    for _, cp in ipairs(RS.extraCheckpoints) do
        local dx, dy, dz = x - cp.x, y - cp.y, z - cp.z
        if (dx * dx + dy * dy + dz * dz) <= 4.0 then
            return false
        end
    end

    if #RS.extraCheckpoints >= limit then
        table.remove(RS.extraCheckpoints, 1)
    end

    table.insert(RS.extraCheckpoints, {x = x, y = y, z = z})
    extraCpWindowUntil = 0
    lastServerCp = nil
    saveConfig()
    message(string.format('Чекпоинт доп. клада сохранён (%d/%d): %.1f, %.1f, %.1f', #RS.extraCheckpoints, limit, x, y, z))
    return true
end

local function addExtraCheckpoint(x, y, z)
    if not x or not y or not z then return end
    lastServerCp = {x = x, y = y, z = z, time = os.clock()}

    if isExtraCheckpointWindowActive() then
        saveExtraCheckpointCoords(x, y, z)
    end
end

local function flushPendingExtraCheckpoint()
    armExtraCheckpointWindow(EXTRA_CP_WINDOW_SEC)
    if lastServerCp and (os.clock() - lastServerCp.time) <= 3.0 then
        saveExtraCheckpointCoords(lastServerCp.x, lastServerCp.y, lastServerCp.z)
    end
end

function sampev.onSetRaceCheckpoint(cpType, position, nextPosition, size)
    if RS.enabled and position then
        addExtraCheckpoint(position.x, position.y, position.z)
    end
end

-- =========================================
-- ИНТЕРФЕЙС MIMGUI
-- =========================================

imgui.OnFrame(function()
    return RS.ui.mainWindow[0]
end, function()
    imgui.SetNextWindowSize(imgui.ImVec2(560, 600), imgui.Cond.FirstUseEver)

    local style = imgui.GetStyle()
    style.WindowRounding = 10
    style.ChildRounding = 8
    style.FrameRounding = 6
    style.PopupRounding = 7
    style.ScrollbarRounding = 8
    style.GrabRounding = 6
    style.WindowPadding = imgui.ImVec2(10, 10)
    style.FramePadding = imgui.ImVec2(8, 6)
    style.ItemSpacing = imgui.ImVec2(7, 7)

    applyCustomThemeColors()

    imgui.Begin(u8'TR-HUNTER', RS.ui.mainWindow)

    imgui.SameLine()
    imgui.TextColored(GetThemeTextColor('accent'), u8'TR-HUNTER')
    imgui.SameLine()
    imgui.TextDisabled(u8'author - firstlyday')

    imgui.Separator()

    imgui.BeginChild('##profile_overview', imgui.ImVec2(0, 55), true)

    if imgui.Button(u8'Профиль', imgui.ImVec2(-1, 31)) then
        RS.ui.activeTab[0] = 0
    end

    imgui.EndChild()

    imgui.BeginChild('##navigation', imgui.ImVec2(116, 0), true)

    if imgui.Button(u8'Территория', imgui.ImVec2(-1, 31)) then
        RS.ui.activeTab[0] = 1
    end

    if RS.extraCheckpoints and #RS.extraCheckpoints > 0 then
        if imgui.Button(u8('Доп. клады (' .. #RS.extraCheckpoints .. ')'), imgui.ImVec2(-1, 31)) then
            RS.ui.activeTab[0] = 4
        end
    end

    if imgui.Button(u8'Точки', imgui.ImVec2(-1, 31)) then
        RS.ui.activeTab[0] = 2
    end

    if imgui.Button(u8'Настройки', imgui.ImVec2(-1, 31)) then
        RS.ui.activeTab[0] = 3
    end

    imgui.EndChild()
    imgui.SameLine()

    imgui.BeginChild('##workspace', imgui.ImVec2(0, 0), true)

    -- ТЕРРИТОРИЯ
    if RS.ui.activeTab[0] == 1 then
        local zoneValid = RS.zone.left ~= nil and RS.zone.up ~= nil
            and RS.zone.right ~= nil and RS.zone.down ~= nil

        local zoneStatus = zoneValid and RS.mainZoneActive
            and 'ЗОНА АКТИВНА'
            or (zoneValid and 'КООРДИНАТЫ СОХРАНЕНЫ' or 'ЗОНА НЕ НАЙДЕНА')

        imgui.TextColored(GetThemeTextColor('accent'), u8'Управление территорией')

        if imgui.Button(u8'Зона', imgui.ImVec2(120, 26)) then
            RS.ui.territorySubTab[0] = 0
        end
        imgui.Separator()

        if RS.ui.territorySubTab[0] == 0 then
            imgui.BeginChild('##zone_overview', imgui.ImVec2(0, 90), true)

            imgui.TextColored(
                zoneValid and GetThemeTextColor('success') or GetThemeTextColor('warning'),
                u8(zoneStatus)
            )

            imgui.SameLine()
            imgui.TextDisabled(u8('| Точек в базе: ' .. #RS.points))
            imgui.Text(u8('Создано пикапов: ' .. #RS.mainPickups .. ' | иконок (ID 56): ' .. #RS.pointBlips))

            imgui.EndChild()

            imgui.Spacing()
            imgui.TextColored(GetThemeTextColor('accent'), u8'Быстрые действия')

            local actionWidth = 184

            if imgui.Button(u8'Обновить пикапы', imgui.ImVec2(actionWidth, 32)) then
                if RS.mainZoneActive and zoneValid then
                    checkPointsInZone()
                else
                    message('Активная зона не найдена.')
                end
            end

            imgui.SameLine()

            if imgui.Button(u8'Сохранить позицию', imgui.ImVec2(actionWidth, 32)) then
                savePointIfNew()
            end

            if imgui.Button(u8'Скопировать координаты', imgui.ImVec2(actionWidth, 32)) then
                if zoneValid then
                    local coords = string.format(
                        'l: %.6f; u: %.6f; r: %.6f; d: %.6f',
                        RS.zone.left, RS.zone.up, RS.zone.right, RS.zone.down
                    )
                    setClipboardText(coords)
                    message('Координаты скопированы!')
                else
                    message('Нет сохранённых координат территории.')
                end
            end

            imgui.SameLine()

            if imgui.Button(u8'Восстановить территорию', imgui.ImVec2(actionWidth, 32)) then
                if zoneValid then
                    restoreZone()
                else
                    message('Нет координат для восстановления.')
                end
            end

            if imgui.Button(
                u8(RS.zonepaste and 'Убрать копию с карты' or 'Показать зону на карте'),
                imgui.ImVec2(-1, 32)
            ) then
                RS.zonepaste = not RS.zonepaste

                if RS.zonepaste then
                    if zoneValid then
                        removeGangZone(RS.restoreZoneId)
                        addGangZone(
                            RS.restoreZoneId,
                            RS.zone.left,
                            RS.zone.up,
                            RS.zone.right,
                            RS.zone.down,
                            RS.restoreColor
                        )
                        message('Копия территории добавлена на карту!')
                    else
                        RS.zonepaste = false
                        message('Нет координат основной территории!')
                    end
                else
                    removeGangZone(RS.restoreZoneId)
                    message('Копия территории удалена с карты!')
                end
            end
        end

    -- ТОЧКИ
    elseif RS.ui.activeTab[0] == 2 then
        imgui.TextDisabled(u8'В настройках можно изменить статус автоматического сохранения точек.')

        if imgui.Button(u8'Сохранить мою позицию', imgui.ImVec2(-1, 30)) then
            savePointIfNew()
        end

        if imgui.Button(u8'Удалить все точки', imgui.ImVec2(-1, 29)) then
            RS.points = {}
            RS.radarPoints = {}
            savePoints()
            clearMainPickups()
            clearPointBlips()
            message('Все точки удалены.')
        end

        imgui.TextDisabled(u8'Файл: moonloader/config/klad_points.txt')
        imgui.Separator()

        imgui.TextColored(
            GetThemeTextColor('accent'),
            u8('База сохранённых точек (всего: ' .. #RS.points .. ')')
        )

        if #RS.points == 0 then
            imgui.TextDisabled(u8'Сохранённых точек пока нет.')
        else
            for i, point in ipairs(RS.points) do
                local distance = getDistanceToPoint(point)

                imgui.TextColored(GetThemeTextColor('accent'), u8('Точка №' .. i))
                imgui.SameLine()

                if distance then
                    imgui.Text(u8(string.format('Расстояние: %.1f м', distance)))
                else
                    imgui.TextDisabled(u8'Расстояние недоступно')
                end

                imgui.TextDisabled(u8(string.format(
                    'X: %.2f | Y: %.2f | Z: %.2f',
                    point.x, point.y, point.z
                )))

                imgui.SameLine()

                if imgui.Button(u8('Удалить##territory_point_' .. i), imgui.ImVec2(85, 24)) then
                    deletePointByIndex(i)
                    break
                end

                imgui.Separator()
            end
        end

    -- НАСТРОЙКИ
    elseif RS.ui.activeTab[0] == 3 then
        imgui.Spacing()

        if imgui.Button(u8'Основное', imgui.ImVec2(130, 30)) then
            RS.ui.settingsSection[0] = 0
        end
        imgui.SameLine()
        if imgui.Button(u8'Автоматизация', imgui.ImVec2(150, 30)) then
            RS.ui.settingsSection[0] = 1
        end

        imgui.Separator()
        imgui.Spacing()

        if RS.ui.settingsSection[0] == 0 then
            imgui.TextColored(GetThemeTextColor('accent'), u8'ОСНОВНОЕ')
            imgui.Spacing()

            imgui.Text(u8'Команда активации скрипта')
            imgui.PushItemWidth(145)
            imgui.InputText('##activation_command', activationCommandBuffer, 32)
            imgui.PopItemWidth()

            imgui.SameLine()
            if imgui.Button(u8'Применить', imgui.ImVec2(110, 25)) then
                applyActivationCommand()
            end

            imgui.TextDisabled(u8('Текущая команда: /' .. RS.activationCommand))

            imgui.Separator()
            imgui.TextColored(GetThemeTextColor('accent'), u8'Обновление скрипта')
            imgui.TextDisabled(u8('Версия: ' .. tostring(CURRENT_VERSION) .. ' | ' .. tostring(updateState.statusText)))

            if imgui.Button(u8('Проверить обновление'), imgui.ImVec2(175, 28)) then
                checkUpdateAvailability(true)
            end

            if updateState.available and not updateState.downloading then
                imgui.SameLine()
                if imgui.Button(u8('Скачать ' .. tostring(updateState.remoteVersion)), imgui.ImVec2(175, 28)) then
                    downloadAndInstallUpdateManual()
                end
            end

            imgui.Separator()
            imgui.TextColored(GetThemeTextColor('accent'), u8'Редактор цветов')
            imgui.TextDisabled(u8'Меняй цвета интерфейса в реальном времени. Значения сохраняются в JSON.')

            local colorItems = {
                {'Фон окна', 'window'},
                {'Фон панелей', 'panel'},
                {'Основной текст', 'text'},
                {'Вторичный текст', 'muted'},
                {'Акцент / выделение', 'accent'},
                {'Кнопки', 'button'},
                {'Кнопки при наведении', 'buttonHover'},
                {'Поля ввода', 'field'}
            }

            for _, item in ipairs(colorItems) do
                local colorLabel = u8(item[1]) .. '##theme_' .. item[2]
                if imgui.ColorEdit4(colorLabel, themeColorBuffers[item[2]]) then
                    applyCustomThemeColors()
                    saveConfig()
                end
            end

            if imgui.Button(u8'Сбросить цвета', imgui.ImVec2(145, 26)) then
                resetThemeColors()
                applyCustomThemeColors()
                saveConfig()
                message('Палитра сброшена к стандартным цветам.')
            end
        else
            imgui.TextColored(GetThemeTextColor('accent'), u8'АВТОМАТИЗАЦИЯ')
            imgui.Spacing()

            if imgui.Checkbox(u8'Сохранять точку клада автоматически', RS.settings.autoSaveEnabled) then
                saveConfig()
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip(u8'Автоматически сохранять точку найденного клада')
            end

            if imgui.Checkbox(u8'Надевать маску при спавне', RS.settings.autoMask) then
                saveConfig()
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip(u8'Автоматически использовать маску при спавне игрока')
            end

            if imgui.Checkbox(u8'Автоматически использовать домкрат', RS.settings.autoFlip) then
                saveConfig()
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip(u8'Автоматически использовать домкрат при перевороте автомобиля')
            end

            if imgui.Checkbox(u8'Восстанавливать зону при перезаходе', RS.settings.autoRestoreZone) then
                saveConfig()
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip(u8'Автоматически восстанавливать зону клада при перезаходе')
            end

            imgui.Separator()
            imgui.TextDisabled(u8'Настройки пикапов в зоне поиска')

            if imgui.BeginCombo(u8'##RS.pickupMode', u8(RS.pickupModes[RS.pickupMode[0] + 1])) then
                for i, mode in ipairs(RS.pickupModes) do
                    local isSelected = RS.pickupMode[0] == i - 1
                    if imgui.Selectable(u8(mode), isSelected) then
                        RS.pickupMode[0] = i - 1
                        saveConfig()
                    end
                    if isSelected then
                        imgui.SetItemDefaultFocus()
                    end
                end
                imgui.EndCombo()
            end

            imgui.Separator()
            imgui.Text(u8'Радиус видимости иконок на радаре')
            imgui.PushItemWidth(-1)
            if imgui.SliderFloat(
                '##RS.settings.mapIconRadius',
                RS.settings.mapIconRadius,
                10.0,
                500.0,
                '%.0f m.'
            ) then
                saveConfig()
                updateRadarBlipsByRadius()
            end
            imgui.PopItemWidth()
            imgui.TextDisabled(u8'Иконки кладов отображаются только в пределах этого расстояния от игрока.')

            imgui.Separator()
            imgui.Text(u8'Фильтрация дубликатов')
            imgui.Text(u8'Минимальное расстояние между точками')

            imgui.PushItemWidth(-1)
            if imgui.SliderFloat(
                '##RS.settings.duplicateDistance',
                RS.settings.duplicateDistance,
                0.5,
                10.0,
                '%.1f m.'
            ) then
                saveConfig()
            end
            imgui.PopItemWidth()
            imgui.TextDisabled(u8'Если новая точка ближе этого расстояния — она не сохранится.')
        end

    -- СТАТИСТИКА И ДРОП
    elseif RS.ui.activeTab[0] == 0 then
        imgui.TextColored(GetThemeTextColor('accent'), u8'Статистика найденных кладов')
        imgui.Spacing()

        if not selectedStatsDay then
            selectedStatsDay = getDayStart(os.time())
            RS.ui.selectedStatsDay = selectedStatsDay
        end

        imgui.TextColored(GetThemeTextColor('accent'), u8'Период')

        if RS.statsAllTime then
            imgui.PushItemWidth(-125)
            imgui.TextDisabled(u8'за всё время')
            imgui.PopItemWidth()
        else
            imgui.PushItemWidth(-125)
            if imgui.BeginCombo(u8'##stats_date', u8(getStatsDateLabel(selectedStatsDay))) then
                local today = getDayStart(os.time())
                for i = 0, 34 do
                    local t = os.date('*t', today)
                    t.day = t.day - i
                    local day = getDayStart(os.time(t))
                    local label = getStatsDateLabel(day)
                    local count = countFoundOnDay(day)

                    if imgui.Selectable(u8(label .. '  |  Кладов: ' .. count), selectedStatsDay == day) then
                        selectedStatsDay = day
                        RS.ui.selectedStatsDay = day
                    end
                    if selectedStatsDay == day then
                        imgui.SetItemDefaultFocus()
                    end
                end
                imgui.EndCombo()
            end
            imgui.PopItemWidth()
        end

        imgui.SameLine()
        local allTimeBtnLabel = RS.statsAllTime and u8'По дате##stats_all_time_toggle' or u8'За всё время##stats_all_time_toggle'
        if imgui.Button(allTimeBtnLabel, imgui.ImVec2(118, 0)) then
            RS.statsAllTime = not RS.statsAllTime
        end

        imgui.Spacing()

        local stats = getTreasureStats()
        local dropPeriods = getDropStatsPeriods()

        imgui.Text(u8('Кладов — час: ' .. stats.hour .. ' | сегодня: ' .. stats.today .. ' | неделя: ' .. stats.week .. ' | месяц: ' .. stats.month))
        imgui.TextDisabled(u8('Предметов — час: ' .. dropPeriods.hour .. ' | сегодня: ' .. dropPeriods.today .. ' | неделя: ' .. dropPeriods.week .. ' | месяц: ' .. dropPeriods.month .. ' | всего: ' .. dropPeriods.all))
        imgui.Spacing()

        imgui.TextColored(GetThemeTextColor('accent'), u8'Статистика дропа')

        imgui.BeginChild('##drop_overview', imgui.ImVec2(0, 350), true)

        imgui.TextColored(GetThemeTextColor('accent'), u8'Сортировка предметов')

        imgui.PushItemWidth(-1)
        if imgui.BeginCombo('##drop_sort_mode', u8(RS.drop.sortModes[RS.ui.dropSortMode[0] + 1])) then
            for idx, label in ipairs(RS.drop.sortModes) do
                local selected = (RS.ui.dropSortMode[0] == idx - 1)
                if imgui.Selectable(u8(label), selected) then
                    RS.ui.dropSortMode[0] = idx - 1
                end
                if selected then
                    imgui.SetItemDefaultFocus()
                end
            end
            imgui.EndCombo()
        end
        imgui.PopItemWidth()

        imgui.Spacing()

        imgui.TextColored(
            GetThemeTextColor('accent'),
            u8(RS.statsAllTime and 'Выпавшие предметы (за всё время)' or 'Выпавшие предметы (за дату)')
        )

        local clearFooterHeight = 76
        imgui.BeginChild('##drop_list_scroll', imgui.ImVec2(0, -clearFooterHeight), false)

        local items, total = getDropItemsForCurrentMode(selectedStatsDay)

        if total == 0 then
            imgui.TextDisabled(u8(RS.statsAllTime and 'За всё время предметов нет' or 'За выбранную дату предметов нет'))
        else
            local sortedList = {}

            for name, amt in pairs(items) do
                table.insert(sortedList, { name = name, amount = amt })
            end

            if RS.ui.dropSortMode[0] == 1 then
                table.sort(sortedList, function(a, b)
                    if a.amount == b.amount then return a.name < b.name end
                    return a.amount < b.amount
                end)
            else
                table.sort(sortedList, function(a, b)
                    if a.amount == b.amount then return a.name < b.name end
                    return a.amount > b.amount
                end)
            end

            imgui.Text(u8('Всего выпало: ' .. total .. ' шт. (видов: ' .. #sortedList .. ')'))
            imgui.Spacing()

            for _, entry in ipairs(sortedList) do
                imgui.BulletText(entry.name .. u8(' — ' .. entry.amount .. ' шт.'))
            end
        end

        imgui.EndChild()

        imgui.Spacing()

        local btnWidth = math.max(120, (imgui.GetContentRegionAvail().x - style.ItemSpacing.x) * 0.5)

        local function drawProtectedClearButton(clickedAt, setClickedAt, idleLabel, waitPrefix, readyPrefix, idSuffix, onConfirm)
            local state, sec = getConfirmState(clickedAt)
            local prevAlpha = style.Alpha

            if state == 'idle' then
                if imgui.Button(u8(idleLabel), imgui.ImVec2(btnWidth, 28)) then
                    setClickedAt(os.clock())
                end
            elseif state == 'waiting' then
                style.Alpha = prevAlpha * 0.55
                imgui.Button(u8(waitPrefix .. sec .. ' сек...##' .. idSuffix), imgui.ImVec2(btnWidth, 28))
                style.Alpha = prevAlpha
            elseif state == 'ready' then
                if imgui.Button(u8(readyPrefix .. ' (' .. sec .. ' с.)##' .. idSuffix), imgui.ImVec2(btnWidth, 28)) then
                    setClickedAt(0)
                    onConfirm()
                end
            end
        end

        drawProtectedClearButton(
            clearDayClickedAt,
            function(v)
                clearDayClickedAt = v
                clearAllClickedAt = 0
                RS.ui.clearDayClickedAt = clearDayClickedAt
                RS.ui.clearAllClickedAt = clearAllClickedAt
            end,
            'Очистить дроп по дате',
            'Через ',
            'Очистить за дату',
            'clear_day',
            function() clearDropByDay(selectedStatsDay) end
        )

        imgui.SameLine()

        drawProtectedClearButton(
            clearAllClickedAt,
            function(v)
                clearAllClickedAt = v
                clearDayClickedAt = 0
                RS.ui.clearAllClickedAt = clearAllClickedAt
                RS.ui.clearDayClickedAt = clearDayClickedAt
            end,
            'Очистить за всё время',
            'Через ',
            'Очистить всё',
            'clear_all',
            function() clearAllStats() end
        )

        imgui.EndChild()

    -- ДОП. КЛАДЫ
    elseif RS.ui.activeTab[0] == 4 then
        imgui.TextColored(GetThemeTextColor('accent'), u8('Дополнительные клады (' .. #RS.extraCheckpoints .. '/' .. (RS.maxExtraCheckpoints or 11) .. ')'))
        imgui.Spacing()

        if isExtraCheckpointWindowActive() then
            local rem = math.max(0, extraCpWindowUntil - os.clock())
            imgui.TextColored(GetThemeTextColor('success'), u8(string.format('Окно записи чекпоинта активно: %.1f сек.', rem)))
        else
            imgui.TextDisabled(u8('Окно записи чекпоинта неактивно.'))
        end

        if imgui.SmallButton(u8'Очистить список') then
            RS.extraCheckpoints = {}
            clearActiveExtraTarget()
            saveConfig()
        end

        if activeExtraTarget then
            imgui.SameLine()
            if imgui.SmallButton(u8'Снять чекпоинт') then
                clearActiveExtraTarget()
            end
        end

        imgui.Separator()
        imgui.Spacing()

        if #RS.extraCheckpoints == 0 then
            imgui.TextDisabled(u8'Сохранённых чекпоинтов пока нет.')
        else
            local hasPed = doesCharExist(PLAYER_PED)
            local px, py, pz = 0, 0, 0
            if hasPed then
                px, py, pz = getCharCoordinates(PLAYER_PED)
            end

            local sortedCheckpoints = {}
            for originalIndex, cp in ipairs(RS.extraCheckpoints) do
                local distance = hasPed
                    and getDistanceBetweenCoords3d(px, py, pz, cp.x, cp.y, cp.z)
                    or math.huge
                sortedCheckpoints[#sortedCheckpoints + 1] = {
                    cp = cp,
                    originalIndex = originalIndex,
                    distance = distance
                }
            end
            table.sort(sortedCheckpoints, function(a, b)
                return a.distance < b.distance
            end)

            for displayIndex, entry in ipairs(sortedCheckpoints) do
                local cp = entry.cp
                local originalIndex = entry.originalIndex
                local distText = hasPed and string.format('%.1f м', entry.distance) or '---'

                imgui.PushIDInt(originalIndex)
                imgui.Text(string.format('#%d | %.1f, %.1f, %.1f | %s', displayIndex, cp.x, cp.y, cp.z, u8(distText)))
                imgui.SameLine()
                if imgui.SmallButton(u8'Чекпоинт') then
                    setExtraTarget(cp.x, cp.y, cp.z)
                end
                imgui.SameLine()
                if imgui.SmallButton(u8'Удалить') then
                    table.remove(RS.extraCheckpoints, originalIndex)
                    saveConfig()
                end
                imgui.PopID()
            end
        end
    end

    imgui.EndChild()
    imgui.End()
end)

-- =========================================
-- ОСНОВНОЙ ЦИКЛ И СОБЫТИЯ
-- =========================================

function main()
    while not isSampAvailable() do
        wait(100)
    end

    loadPoints()
    loadConfig()
    loadDrops()
    local zoneLoaded = RS.mainZoneActive

    registerActivationCommand(RS.activationCommand)

    message('Скрипт загружен. Версия ' .. tostring(CURRENT_VERSION))
    message('Загружено точек: ' .. #RS.points)

    if zoneLoaded then
        message('Координаты последней зоны загружены.')
    end

    message('Открыть меню: /' .. tostring(RS.activationCommand or 'trmap'))
    checkUpdateAvailability(false)

    local flipStartTime = nil
    local flipped = false

    while true do
        wait(0)

        if RS.enabled and doesCharExist(PLAYER_PED) then
            local px, py, pz = getCharCoordinates(PLAYER_PED)

            if activeExtraTarget then
                if getDistanceBetweenCoords3d(px, py, pz, activeExtraTarget.x, activeExtraTarget.y, activeExtraTarget.z) <= 3.5 then
                    clearActiveExtraTarget()
                end
            end

            if #RS.extraCheckpoints > 0 then
                for i = #RS.extraCheckpoints, 1, -1 do
                    local cp = RS.extraCheckpoints[i]
                    if getDistanceBetweenCoords3d(px, py, pz, cp.x, cp.y, cp.z) <= 3.5 then
                        removeExtraCheckpointAt(cp.x, cp.y, cp.z, 3.5)
                        break
                    end
                end
            end
        end

        local nowClock = os.clock()
        if nowClock - RS.lastRadarUpdateClock >= 0.25 then
            RS.lastRadarUpdateClock = nowClock
            updateRadarBlipsByRadius()
        end

        if RS.settings.autoFlip[0] then
            if isCharInAnyCar(PLAYER_PED) then
                if type(rotate_vector_on_quaternion) == 'function' then
                    local car = storeCarCharIsInNoSave(PLAYER_PED)
                    if car and doesVehicleExist(car) then
                        local x, y, z, w = getVehicleQuaternion(car)
                        local _, _, vz = rotate_vector_on_quaternion(0, 0, 1, w, x, y, z)

                        if vz and vz < 0 then
                            local currentTime = os.clock()
                            if not flipStartTime then
                                flipStartTime = currentTime
                            end
                            if not flipped and currentTime - flipStartTime >= 0.75 then
                                flipped = true
                                sampSendChat('/domkrat')
                            end
                        else
                            flipStartTime = nil
                            flipped = false
                        end
                    end
                end
            else
                flipStartTime = nil
                flipped = false
            end
        else
            flipStartTime = nil
            flipped = false
        end
    end
end

function sampev.onCreateGangZone(zoneId, squareStart, squareEnd, color)
    if color ~= RS.gangZoneColor then
        return
    end

    clearMainPickups()
    clearPointBlips()
    RS.radarPoints = {}

    RS.mapUsed = true
    RS.kladZone = zoneId

    RS.zone.left = squareStart.x
    RS.zone.up = squareStart.y
    RS.zone.right = squareEnd.x
    RS.zone.down = squareEnd.y
    RS.zoneSavedAt = os.time()

    RS.mainZoneActive = true
    saveConfig()

    message('Настоящая территория кладов обнаружена!')
    checkPointsInZone()
end

function sampev.onGangZoneDestroy(zoneId)
    if zoneId ~= RS.kladZone then
        return
    end

    clearMainPickups()
    clearPointBlips()
    RS.radarPoints = {}
    message('Территория исчезла. Восстанавливаю...')

    restoreZone()
    RS.kladZone = nil
end

restoreZone = function()
    local left, up, right, down = RS.zone.left, RS.zone.up, RS.zone.right, RS.zone.down
    if not (left and up and right and down) then
        RS.mainZoneActive = false
        message('Не удалось восстановить территорию: координаты не сохранены.')
        return false
    end

    if left == right or up == down then
        RS.mainZoneActive = false
        message('Не удалось восстановить территорию: координаты некорректны.')
        return false
    end

    removeGangZone(RS.restoreZoneId)
    addGangZone(RS.restoreZoneId, left, up, right, down, RS.restoreColor)

    RS.mainZoneActive = true
    message('Территория восстановлена.')
    return true
end

addEventHandler('onWindowMessage', function(msg, wparam, lparam)
    if wparam == 27 then
        if RS.ui.mainWindow[0] then
            if msg == 0x0100 then
                consumeWindowMessage(true, false)
            end
            if msg == 0x0101 then
                RS.ui.mainWindow[0] = false
            end
        end
    end
end)

addEventHandler('onScriptTerminate', function(script, quitGame)
    if script == thisScript() then
        clearMainPickups()
        clearPointBlips()
    end
end)

local function autoSaveCurrentPosition()
    if not RS.settings.autoSaveEnabled[0] then
        return
    end

    local now = os.clock()
    if now - RS.lastAutoSave < 1.0 then
        return
    end

    RS.lastAutoSave = now

    lua_thread.create(function()
        wait(300)
        savePointIfNew()
    end)
end

function sampev.onServerMessage(color, text)
    if type(text) ~= 'string' then return end

    local lowerText = text:lower()

    if text:find('Вы успешно достали из клада', 1, true)
        or text:find('достали из клада', 1, true)
        or text:find('открыли клад', 1, true)
        or text:find('откопали клад', 1, true)
        or text:find('выкопали клад', 1, true)
    then
        startTreasureDropWindow()
        flushPendingExtraCheckpoint()

        if activeExtraTarget then
            removeExtraCheckpointAt(activeExtraTarget.x, activeExtraTarget.y, activeExtraTarget.z, 3.5)
            clearActiveExtraTarget()
        end

        recordFoundTreasure()
        if RS.settings.autoSaveEnabled[0] then
            autoSaveCurrentPosition()
        end
        return
    end

    local result, playerId = sampGetPlayerIdByCharHandle(PLAYER_PED)
    if not result then
        return
    end

    local myNick = sampGetPlayerNickname(playerId)
    if myNick
        and text:find(myNick, 1, true)
        and text:find('начал что-то копать', 1, true)
    then
        autoSaveCurrentPosition()
    end
end

function sampev.onSendSpawn()
    if RS.settings.autoMask[0] then
        lua_thread.create(function()
            wait(500)
            sampSendChat('/mask')
        end)
    end

    if RS.settings.autoRestoreZone[0] then
        lua_thread.create(function()
            wait(1500)
            if RS.zone.left and RS.zone.up and RS.zone.right and RS.zone.down then
                restoreZone()
                checkPointsInZone()
            end
        end)
    end
end

function sampev.onDisplayGameText(style, time, text)
    if type(text) ~= 'string' then return end
    if text:find('~b~ЊO€ѓPA‹‡•EM!~n~~b~‹‘ HAЋ‡… €OHY K‡AѓA!', 1, true) then
        message('Зона найдена!')
    end
end

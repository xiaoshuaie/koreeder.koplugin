-- KO Reeder: Configuration management
-- Stores server URL(s), auth credentials, and reading preferences under
-- <koreader data dir>/koreeder/config.lua

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs         = require("libs/libkoreader-lfs")

local BASE_DIR    = DataStorage:getDataDir() .. "/koreeder"
local CONFIG_PATH = BASE_DIR .. "/config.lua"

local Config = {}

Config.DEFAULTS = {
    server_url        = "",
    fallback_url      = "",
    username          = "",
    password          = "",
    api_token         = "",
    language                  = "auto", -- "auto" | "zh" | "en"
    sync_days                 = 10,     -- 0 = All unread; >0 = all unread within last N days
    max_sync_entries          = 0,      -- 0 = unlimited (governed purely by sync_days)
    show_images               = true,
    cache_images_on_sync      = true,
    image_cache_entries       = 40,
    image_cache_max_mb        = 100,
    show_excerpt              = true,
    hide_empty_folders        = true,
    mark_read_on_open         = true,
    open_in_native_by_default = false,
    bilingual_mode            = "both", -- "both" | "zh" | "en" | "digest"
    reader_font_size          = 22,
    reader_line_height   = 1.55,
    reader_font_family   = "default",
    list_font_size       = 18,
    items_per_page       = 6,
}

local function ensureDir()
    lfs.mkdir(BASE_DIR)
end

function Config.getBaseDir()
    ensureDir()
    return BASE_DIR
end

function Config.load()
    ensureDir()
    local s = LuaSettings:open(CONFIG_PATH)
    local cfg = {}
    for k, v in pairs(Config.DEFAULTS) do
        local saved = s:readSetting(k)
        if saved ~= nil then
            cfg[k] = saved
        else
            cfg[k] = v
        end
    end
    return cfg
end

function Config.save(cfg)
    ensureDir()
    local s = LuaSettings:open(CONFIG_PATH)
    for k, _ in pairs(Config.DEFAULTS) do
        if cfg[k] ~= nil then
            s:saveSetting(k, cfg[k])
        end
    end
    s:flush()
end

function Config.set(key, value)
    local cfg = Config.load()
    cfg[key] = value
    Config.save(cfg)
    return cfg
end

function Config.isConfigured(cfg)
    cfg = cfg or Config.load()
    if not cfg.server_url or cfg.server_url == "" then
        return false
    end
    if cfg.api_token and cfg.api_token ~= "" then
        return true
    end
    return (cfg.username and cfg.username ~= "" and cfg.password and cfg.password ~= "")
end

Config.PAGE_TURN_DEBOUNCE_SEC = 0.28
Config.END_CONFIRM_WINDOW_SEC = 4.0

local _ok_socket, _socket = pcall(require, "socket")

function Config.nowSec()
    if Config._clock then
        return Config._clock()
    end
    if _ok_socket and _socket and _socket.gettime then
        return _socket.gettime()
    end
    return os.time()
end

-- Returns true if the page-turn event arrived within min_interval seconds of
-- the previous accepted page turn on `owner` (mitigates Kindle Voyage
-- WhisperTouch FSR bounce & simultaneous bezel-key + screen-edge-tap).
function Config.shouldDebouncePageTurn(owner, min_interval)
    if not owner then return false end
    local interval = min_interval or Config.PAGE_TURN_DEBOUNCE_SEC
    local now = Config.nowSec()
    local last = owner._last_page_turn_ts
    if last and (now - last) >= 0 and (now - last) < interval then
        return true
    end
    owner._last_page_turn_ts = now
    return false
end

return Config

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
    language             = "auto", -- "auto" | "zh" | "en"
    sync_days            = 14,   -- 0 = All unread (up to max_sync_entries)
    max_sync_entries     = 1000, -- safety cap for e-ink RAM/time
    show_images          = true,
    cache_images_on_sync = true,
    image_cache_entries  = 10,
    image_cache_max_mb   = 40,
    show_excerpt         = true,
    hide_empty_folders   = true,
    mark_read_on_open    = true,
    reader_font_size     = 22,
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

return Config

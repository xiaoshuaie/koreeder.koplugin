-- KO Reeder: Concise Internationalized Settings UI
-- Supports Auto / 简体中文 / English language switching, Miniflux server config,
-- time-window sync, image caching, and reading preferences.

local ButtonDialog     = require("ui/widget/buttondialog")
local InfoMessage      = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr       = require("ui/network/manager")
local SpinWidget       = require("ui/widget/spinwidget")
local UIManager        = require("ui/uimanager")

local Config   = require("koreeder_config")
local API      = require("koreeder_api")
local Store    = require("koreeder_store")
local ImgCache = require("koreeder_imgcache")
local T        = require("koreeder_i18n").t

local SettingsUI = {}

local function formatBytes(bytes)
    bytes = tonumber(bytes) or 0
    if bytes < 1024 then
        return "0K"
    elseif bytes < 1024 * 1024 then
        return string.format("%dK", math.floor(bytes / 1024 + 0.5))
    else
        return string.format("%.1fM", bytes / (1024 * 1024))
    end
end

function SettingsUI.showAdvancedServerDialog(on_back)
    local cfg = Config.load()
    local dialog
    dialog = MultiInputDialog:new{
        title = T("Advanced Server"),
        fields = {
            {
                text = cfg.fallback_url or "",
                description = T("Fallback URL (optional)"),
                hint = "http://192.168.1.10:8080",
            },
        },
        buttons = {
            {
                {
                    text = T("Back"),
                    callback = function()
                        UIManager:close(dialog)
                        if on_back then on_back() end
                    end,
                },
                {
                    text = T("Save"),
                    is_enter_default = true,
                    callback = function()
                        local fields = dialog:getFields()
                        cfg.fallback_url = (fields[1] or ""):gsub("%s+", "")
                        Config.save(cfg)
                        UIManager:close(dialog)
                        if on_back then on_back() end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function SettingsUI.showServerDialog(on_saved)
    local cfg = Config.load()
    local dialog
    dialog = MultiInputDialog:new{
        title = T("Server Settings"),
        fields = {
            {
                text = cfg.server_url or "",
                description = T("Server URL *"),
                hint = "https://miniflux.example.com",
            },
            {
                text = cfg.username or "",
                description = T("Username (or blank for Token)"),
                hint = "username",
            },
            {
                text = cfg.password or "",
                description = T("Password"),
                text_type = "password",
                hint = "password",
            },
            {
                text = cfg.api_token or "",
                description = T("API Token (optional)"),
                hint = "Miniflux X-Auth-Token",
            },
        },
        buttons = {
            {
                {
                    text = T("Cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = T("Advanced"),
                    callback = function()
                        local fields = dialog:getFields()
                        cfg.server_url = (fields[1] or ""):gsub("%s+", "")
                        cfg.username   = (fields[2] or ""):gsub("%s+", "")
                        cfg.password   = fields[3] or ""
                        cfg.api_token  = (fields[4] or ""):gsub("%s+", "")
                        Config.save(cfg)
                        UIManager:close(dialog)
                        SettingsUI.showAdvancedServerDialog(function()
                            SettingsUI.showServerDialog(on_saved)
                        end)
                    end,
                },
                {
                    text = T("Test & Save"),
                    is_enter_default = true,
                    callback = function()
                        local fields = dialog:getFields()
                        cfg.server_url = (fields[1] or ""):gsub("%s+", "")
                        cfg.username   = (fields[2] or ""):gsub("%s+", "")
                        cfg.password   = fields[3] or ""
                        cfg.api_token  = (fields[4] or ""):gsub("%s+", "")
                        Config.save(cfg)
                        UIManager:close(dialog)

                        NetworkMgr:runWhenOnline(function()
                            local me, err = API.testConnection(cfg)
                            if me then
                                UIManager:show(InfoMessage:new{
                                    text = string.format(T("Connected: %s"), me.username or "ok"),
                                    timeout = 2,
                                })
                                if on_saved then on_saved(cfg) end
                            else
                                UIManager:show(InfoMessage:new{
                                    text = T("Saved, test failed:\n") .. tostring(err),
                                })
                            end
                        end)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

local LANG_ORDER = { "auto", "zh", "en" }
local function formatLang(lang)
    if lang == "zh" then return "中文" end
    if lang == "en" then return "English" end
    return T("Auto")
end
local function nextLang(cur)
    cur = cur or "auto"
    for i, v in ipairs(LANG_ORDER) do
        if v == cur then
            return LANG_ORDER[(i % #LANG_ORDER) + 1]
        end
    end
    return "auto"
end

function SettingsUI.showMenu(on_changed)
    local cfg = Config.load()
    local img_count, img_bytes = ImgCache.getStats()
    local _, body_bytes = Store.getBodiesStats()
    local total_cache_str = formatBytes(img_bytes + body_bytes)
    local img_cache_str = formatBytes(img_bytes)
    local dialog
    local function reopen()
        UIManager:close(dialog)
        if on_changed then on_changed() end
        SettingsUI.showMenu(on_changed)
    end

    local SYNC_WINDOWS = { 7, 10, 14, 30, 90, 0 }
    local function formatSyncWindow(days)
        days = tonumber(days) or 10
        if days <= 0 then return T("All") end
        return string.format(T("%d days"), days)
    end
    local function nextSyncWindow(cur)
        cur = tonumber(cur) or 10
        for i, v in ipairs(SYNC_WINDOWS) do
            if v == cur then
                return SYNC_WINDOWS[(i % #SYNC_WINDOWS) + 1]
            end
        end
        return 10
    end

    dialog = ButtonDialog:new{
        title = string.format(T("Settings · Cache %s"), total_cache_str),
        buttons = {
            {
                {
                    text = T("Server") .. ": " .. (cfg.server_url ~= "" and cfg.server_url or T("Not set")),
                    callback = function()
                        UIManager:close(dialog)
                        SettingsUI.showServerDialog(on_changed)
                    end,
                },
            },
            {
                {
                    text = T("Language: ") .. formatLang(cfg.language),
                    callback = function()
                        Config.set("language", nextLang(cfg.language))
                        reopen()
                    end,
                },
                {
                    text = T("Window: ") .. formatSyncWindow(cfg.sync_days),
                    callback = function()
                        Config.set("sync_days", nextSyncWindow(cfg.sync_days))
                        reopen()
                    end,
                },
            },
            {
                {
                    text = T("Images: ") .. (cfg.show_images and T("On") or T("Off")),
                    callback = function()
                        Config.set("show_images", not cfg.show_images)
                        reopen()
                    end,
                },
                {
                    text = T("Excerpt: ") .. (cfg.show_excerpt and T("On") or T("Off")),
                    callback = function()
                        Config.set("show_excerpt", not cfg.show_excerpt)
                        reopen()
                    end,
                },
            },
            {
                {
                    text = T("Auto Read: ") .. (cfg.mark_read_on_open and T("On") or T("Off")),
                    callback = function()
                        Config.set("mark_read_on_open", not cfg.mark_read_on_open)
                        reopen()
                    end,
                },
                {
                    text = T("Hide Empty: ") .. (cfg.hide_empty_folders and T("On") or T("Off")),
                    callback = function()
                        Config.set("hide_empty_folders", not cfg.hide_empty_folders)
                        reopen()
                    end,
                },
            },
            {
                {
                    text = T("Default Native: ") .. (cfg.open_in_native_by_default and T("On") or T("Off")),
                    callback = function()
                        Config.set("open_in_native_by_default", not cfg.open_in_native_by_default)
                        reopen()
                    end,
                },
                {
                    text = T("Display: ") .. (
                        cfg.bilingual_mode == "zh" and T("Chinese Only")
                        or (cfg.bilingual_mode == "en" and T("Original Only")
                        or (cfg.bilingual_mode == "digest" and T("Digest") or T("Bilingual")))
                    ),
                    callback = function()
                        local next_m = (cfg.bilingual_mode == "zh") and "en"
                            or ((cfg.bilingual_mode == "en") and "digest"
                            or ((cfg.bilingual_mode == "digest") and "both" or "zh"))
                        Config.set("bilingual_mode", next_m)
                        reopen()
                    end,
                },
            },
            {
                {
                    text = string.format(T("Per Page: %d"), cfg.items_per_page),
                    callback = function()
                        UIManager:close(dialog)
                        local spin = SpinWidget:new{
                            title_text = T("Articles / Page"),
                            value = cfg.items_per_page,
                            value_min = 4,
                            value_max = 12,
                            value_step = 1,
                            ok_text = T("Save"),
                            callback = function(s)
                                Config.set("items_per_page", s.value)
                                if on_changed then on_changed() end
                            end,
                        }
                        UIManager:show(spin)
                    end,
                },
                {
                    text = string.format(T("Font Size: %d"), cfg.reader_font_size),
                    callback = function()
                        UIManager:close(dialog)
                        local spin = SpinWidget:new{
                            title_text = T("Font Size: %d"):gsub(": %%d", ""),
                            value = cfg.reader_font_size,
                            value_min = 14,
                            value_max = 36,
                            value_step = 2,
                            ok_text = T("Save"),
                            callback = function(s)
                                Config.set("reader_font_size", s.value)
                                if on_changed then on_changed() end
                            end,
                        }
                        UIManager:show(spin)
                    end,
                },
            },
            {
                {
                    text = T("Cache Imgs: ") .. (cfg.cache_images_on_sync and T("On") or T("Off")),
                    callback = function()
                        Config.set("cache_images_on_sync", not cfg.cache_images_on_sync)
                        reopen()
                    end,
                },
                {
                    text = string.format(T("Clear Imgs (%d · %s)"), img_count, img_cache_str),
                    callback = function()
                        ImgCache.clearAll()
                        reopen()
                    end,
                },
            },
            {
                {
                    text = T("Close"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

return SettingsUI

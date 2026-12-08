-- KO Reeder: Settings UI
-- Allows editing Miniflux server URLs, credentials, and reader preferences on-device.

local ButtonDialog     = require("ui/widget/buttondialog")
local InfoMessage      = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr       = require("ui/network/manager")
local SpinWidget       = require("ui/widget/spinwidget")
local UIManager        = require("ui/uimanager")
local _                = require("gettext")

local Config   = require("koreeder_config")
local API      = require("koreeder_api")
local ImgCache = require("koreeder_imgcache")

local SettingsUI = {}

function SettingsUI.showServerDialog(on_saved)
    local cfg = Config.load()
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Miniflux Server Settings"),
        fields = {
            {
                text = cfg.server_url or "",
                description = _("Primary Server URL"),
                hint = "https://miniflux.example.com",
            },
            {
                text = cfg.fallback_url or "",
                description = _("Fallback URL (optional, e.g. LAN / Tailscale)"),
                hint = "http://192.168.1.10:8080",
            },
            {
                text = cfg.username or "",
                description = _("Username (leave blank if using API Token)"),
                hint = "username",
            },
            {
                text = cfg.password or "",
                description = _("Password"),
                text_type = "password",
                hint = "password",
            },
            {
                text = cfg.api_token or "",
                description = _("API Token (optional, overrides user/pass)"),
                hint = "Miniflux X-Auth-Token",
            },
        },
        buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Test & Save"),
                    is_enter_default = true,
                    callback = function()
                        local fields = dialog:getFields()
                        cfg.server_url   = (fields[1] or ""):gsub("%s+", "")
                        cfg.fallback_url = (fields[2] or ""):gsub("%s+", "")
                        cfg.username     = (fields[3] or ""):gsub("%s+", "")
                        cfg.password     = fields[4] or ""
                        cfg.api_token    = (fields[5] or ""):gsub("%s+", "")
                        Config.save(cfg)
                        UIManager:close(dialog)

                        NetworkMgr:runWhenOnline(function()
                            local me, err = API.testConnection(cfg)
                            if me then
                                UIManager:show(InfoMessage:new{
                                    text = string.format(_("Connected as %s!"), me.username or "ok"),
                                    timeout = 2,
                                })
                                if on_saved then on_saved(cfg) end
                            else
                                UIManager:show(InfoMessage:new{
                                    text = _("Saved, but connection test failed:\n") .. tostring(err),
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

function SettingsUI.showMenu(on_changed)
    local cfg = Config.load()
    local img_count, img_bytes = ImgCache.getStats()
    local img_mb = img_bytes / (1024 * 1024)
    local dialog
    local function reopen()
        UIManager:close(dialog)
        if on_changed then on_changed() end
        SettingsUI.showMenu(on_changed)
    end

    dialog = ButtonDialog:new{
        title = _("KO Reeder Settings"),
        buttons = {
            {
                {
                    text = _("Server & Account: ") .. (cfg.server_url ~= "" and cfg.server_url or _("Not set")),
                    callback = function()
                        UIManager:close(dialog)
                        SettingsUI.showServerDialog(on_changed)
                    end,
                },
            },
            {
                {
                    text = _("Article Images: ") .. (cfg.show_images and _("On") or _("Off")),
                    callback = function()
                        Config.set("show_images", not cfg.show_images)
                        reopen()
                    end,
                },
                {
                    text = _("List Excerpt: ") .. (cfg.show_excerpt and _("On") or _("Off")),
                    callback = function()
                        Config.set("show_excerpt", not cfg.show_excerpt)
                        reopen()
                    end,
                },
            },
            {
                {
                    text = _("Mark Read on Open: ") .. (cfg.mark_read_on_open and _("On") or _("Off")),
                    callback = function()
                        Config.set("mark_read_on_open", not cfg.mark_read_on_open)
                        reopen()
                    end,
                },
                {
                    text = string.format(_("Items / Page: %d"), cfg.items_per_page),
                    callback = function()
                        UIManager:close(dialog)
                        local spin = SpinWidget:new{
                            title_text = _("Articles per Page"),
                            value = cfg.items_per_page,
                            value_min = 4,
                            value_max = 12,
                            value_step = 1,
                            ok_text = _("Save"),
                            callback = function(s)
                                Config.set("items_per_page", s.value)
                                if on_changed then on_changed() end
                            end,
                        }
                        UIManager:show(spin)
                    end,
                },
            },
            {
                {
                    text = string.format(_("Sync Limit: %d"), cfg.sync_limit),
                    callback = function()
                        UIManager:close(dialog)
                        local spin = SpinWidget:new{
                            title_text = _("Max Unread Entries to Sync"),
                            value = cfg.sync_limit,
                            value_min = 20,
                            value_max = 300,
                            value_step = 20,
                            ok_text = _("Save"),
                            callback = function(s)
                                Config.set("sync_limit", s.value)
                                if on_changed then on_changed() end
                            end,
                        }
                        UIManager:show(spin)
                    end,
                },
                {
                    text = string.format(_("Reader Font Size: %d"), cfg.reader_font_size),
                    callback = function()
                        UIManager:close(dialog)
                        local spin = SpinWidget:new{
                            title_text = _("Article Font Size"),
                            value = cfg.reader_font_size,
                            value_min = 14,
                            value_max = 36,
                            value_step = 2,
                            ok_text = _("Save"),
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
                    text = _("Cache Images on Sync: ") .. (cfg.cache_images_on_sync and _("On") or _("Off")),
                    callback = function()
                        Config.set("cache_images_on_sync", not cfg.cache_images_on_sync)
                        reopen()
                    end,
                },
                {
                    text = string.format(_("Clear Cache (%d · %.1f MB)"), img_count, img_mb),
                    callback = function()
                        ImgCache.clearAll()
                        reopen()
                    end,
                },
            },
            {
                {
                    text = _("Hide Empty Folders: ") .. (cfg.hide_empty_folders and _("On") or _("Off")),
                    callback = function()
                        Config.set("hide_empty_folders", not cfg.hide_empty_folders)
                        reopen()
                    end,
                },
            },
            {
                {
                    text = _("Close"),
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

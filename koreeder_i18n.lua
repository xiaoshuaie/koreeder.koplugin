-- KO Reeder: Lightweight Built-in i18n (Auto / 简体中文 / English)
-- Automatically follows KOReader's UI language when set to "auto",
-- or lets the user switch explicitly in Preferences.

local Config = require("koreeder_config")

local I18n = {}

local ZH = {
    -- Smart views & common
    ["Unread"]            = "未读",
    ["Starred"]           = "星标",
    ["All"]               = "全部",
    ["Folder"]            = "分类",
    ["Feed"]              = "订阅源",
    ["All Feeds"]         = "全部订阅源",
    ["All Feeds…"]        = "全部订阅源…",
    ["Feeds in Folder…"]  = "查看订阅源…",
    ["Uncategorized"]     = "未分类",
    ["Article"]           = "文章",
    ["Close"]             = "关闭",
    ["Cancel"]            = "取消",
    ["Done"]              = "完成",
    ["Save"]              = "保存",
    ["On"]                = "开",
    ["Off"]               = "关",
    ["Not set"]           = "未设置",

    -- Home & menus
    ["Sync"]              = "立即同步",
    ["Sync Mode"]         = "同步模式",
    ["Daily Sync (Incremental)"] = "日常同步（增量快拉）",
    ["Offline Full (Text + All Imgs)"] = "离线全量（重拉 + 全部图片）",
    ["Server"]            = "服务器",
    ["Refresh Server"]    = "刷新源",
    ["Preferences"]       = "偏好设置",
    ["Hide Empty: "]      = "隐藏空夹: ",
    ["Mark Read"]         = "全部归档",
    ["Mark Page Read"]    = "本页归档",
    ["Batch Read"]        = "批量归档",
    ["Batch Archive"]     = "批量归档",
    ["Multi-Select"]      = "多选归档",
    ["Select Page"]       = "全选本页",
    ["Archive"]           = "归档",
    ["Archive (%d)"]      = "归档 (%d)",
    ["Archive Page"]      = "本页归档",
    ["Archive All (%d)"]  = "全部归档 (%d)",
    ["Archived %d"]       = "已归档 %d 篇",
    ["Selected %d"]       = "已选 %d 篇",
    ["Mark All Read (%d)"]= "全部归档 (%d)",
    ["Mark Above Read"]   = "此条及以上归档",
    ["Filter"]            = "筛选",
    ["By Feed…"]          = "按订阅源…",

    -- Status & empty states
    ["%d unread"]                     = "%d 篇未读",
    ["%d unread · %d pending"]        = "%d 未读 · %d 待同步",
    ["%d · %d pending"]               = "%d · %d 待同步",
    ["No folders.\nTap Sync below."]  = "暂无分类\n点击底部同步按钮拉取",
    ["Server not set.\nTap ☰ → Server."] = "尚未配置服务器\n点左上角 ☰ → 服务器",
    ["No articles.\nTap Sync below."] = "暂无文章\n点击底部同步",
    ["Syncing…"]                      = "正在同步…",
    ["Syncing… (%d)"]                 = "正在同步… (%d)",
    ["Caching images…"]               = "正在缓存图片…",
    ["Caching images… (%d/%d)\nTap to cancel"] = "正在缓存图片… (%d/%d)\n点击可中断",
    ["Image caching cancelled"]       = "已中断图片缓存",
    ["Synced %d"]                     = "已同步 %d 篇",
    ["Sync failed:\n"]                = "同步失败:\n",
    ["Refresh failed: "]              = "刷新失败: ",
    ["Server refresh triggered"]      = "已触发服务端刷新",
    ["Page marked read"]              = "本页已标已读",
    ["Marked %d read"]                = "已标 %d 篇已读",
    ["Skipped %d"]                    = "已跳过 %d 篇 (不感兴趣)",

    -- Article actions & reader
    ["Mark Read (Single)"] = "标为已读",
    ["Mark Unread"]        = "标为未读",
    ["Star"]               = "收藏",
    ["Unstar"]             = "取消收藏",
    ["Starred (synced)"]   = "已收藏 (已同步)",
    ["Starred (pending)"]  = "已收藏 (待同步)",
    ["Unstarred (synced)"] = "已取消 (已同步)",
    ["Unstarred (pending)"]= "已取消 (待同步)",
    ["Marked read"]        = "已标已读",
    ["Marked unread"]      = "已标未读",
    ["Fetch Full Text"]    = "抓取全文",
    ["Fetching full text…"]= "正在抓取全文…",
    ["Full-text failed:\n"]= "抓取全文失败:\n",
    ["Back to Folders"]    = "返回分类",
    ["Native Reader"]      = "原生阅读",
    ["Quick Preview"]      = "内建速览",
    ["Share"]              = "分享",
    ["Original URL (QR)"]  = "原网页链接（二维码）",
    ["Plain Text (No URL)"]= "纯文字（无网址）",
    ["Copied plain text"]  = "已复制纯文字",
    ["QR Share"]           = "二维码分享",
    ["First article"]      = "已是第一篇",
    ["Last article"]       = "已是最后一篇",
    ["End of article · Press again for next"] = "已到文末 · 再按一次进入下一篇",
    ["Top edge to exit · Hold top-left → KO Reeder"] = "点顶部退出 · 长按左上角返回",
    ["Failed to export HTML."] = "导出 HTML 失败",

    -- Typography
    ["Typography"]         = "排版设置",
    ["Font: "]             = "字体: ",
    ["Select Font"]        = "选择字体",
    ["Size: %d"]           = "字号: %d",
    ["Tighter"]            = "行距 -",
    ["Line: %.2f"]         = "行距: %.2f",
    ["Wider"]              = "行距 +",
    ["Default"]            = "默认",
    ["LXGW WenKai"]        = "霞鹜文楷",
    ["Source Han Serif"]   = "思源宋体",
    ["Sans"]               = "黑体",
    ["Display: "]          = "双语显示: ",
    ["Display Mode"]       = "阅读模式",
    ["Bilingual"]          = "双语对照",
    ["Chinese Only"]       = "仅看中文",
    ["Original Only"]      = "仅看原文",
    ["Digest"]             = "仅看导读",
    ["Both"]               = "双语",
    ["ZH"]                 = "中文",
    ["EN"]                 = "原文",
    ["Sum"]                = "导读",
    ["Full Text"]          = "全文",

    -- Settings
    ["Settings"]           = "设置",
    ["Settings · Cache %s"]= "设置 · 本地缓存 %s",
    ["Server Settings"]    = "服务器设置",
    ["Server URL *"]       = "服务器地址 *",
    ["Fallback URL (optional)"] = "备用地址 (可选，留空即可)",
    ["Advanced"]           = "高级",
    ["Advanced Server"]    = "高级服务器设置",
    ["Back"]               = "返回",
    ["Username (or blank for Token)"] = "用户名 (用 Token 可留空)",
    ["Password"]           = "密码",
    ["API Token (optional)"] = "API Token (可选，优先)",
    ["Test & Save"]        = "测试并保存",
    ["Connected: %s"]      = "连接成功: %s",
    ["Saved, test failed:\n"] = "已保存，但连接失败:\n",
    ["Images: "]           = "正文图片: ",
    ["Excerpt: "]          = "列表摘要: ",
    ["Auto Read: "]        = "打开即已读: ",
    ["Default Native: "]   = "默认原生阅读: ",
    ["Per Page: %d"]       = "每页条数: %d",
    ["Articles / Page"]    = "每页显示条数",
    ["Window: "]           = "同步范围: ",
    ["%d days"]            = "近 %d 天",
    ["Font Size: %d"]      = "正文字号: %d",
    ["Cache Imgs: "]       = "同步缓存图: ",
    ["Clear (%d · %.1fM)"] = "清缓存 (%d · %.1fM)",
    ["Clear Imgs (%d · %s)"] = "清图缓存 (%d · %s)",
    ["Language: "]         = "语言: ",
    ["Auto"]               = "自动",
}

function I18n.getLang()
    local cfg = Config.load()
    local pref = cfg.language or "auto"
    if pref == "zh" or pref == "en" then
        return pref
    end
    -- Auto-detect from KOReader's active gettext language or global setting
    local ok_g, gettext = pcall(require, "gettext")
    if ok_g and type(gettext) == "table" and type(gettext.current_lang) == "string"
        and gettext.current_lang:match("^zh") then
        return "zh"
    end
    if G_reader_settings and G_reader_settings.readSetting then
        local ok, sys_lang = pcall(G_reader_settings.readSetting, G_reader_settings, "language")
        if ok and type(sys_lang) == "string" and sys_lang:match("^zh") then
            return "zh"
        end
    end
    return "en"
end

function I18n.t(key)
    if I18n.getLang() == "zh" then
        return ZH[key] or key
    end
    if key == "Mark Read (Single)" then
        return "Mark Read"
    end
    return key
end

return I18n

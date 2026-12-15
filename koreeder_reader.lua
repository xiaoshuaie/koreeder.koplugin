-- KO Reeder: Clean Reeder-style Article Reader
-- Renders Miniflux HTML via KOReader's ScrollHtmlWidget with hardware page-turn
-- key support, on-demand server full-text fetch, star/read toggles, and QR link.

local Blitbuffer       = require("ffi/blitbuffer")
local Button           = require("ui/widget/button")
local ButtonDialog     = require("ui/widget/buttondialog")
local DataStorage      = require("datastorage")
local Device           = require("device")
local Font             = require("ui/font")
local FrameContainer   = require("ui/widget/container/framecontainer")
local Geom             = require("ui/geometry")
local GestureRange     = require("ui/gesturerange")
local HorizontalGroup  = require("ui/widget/horizontalgroup")
local InfoMessage      = require("ui/widget/infomessage")
local InputContainer   = require("ui/widget/container/inputcontainer")
local LineWidget       = require("ui/widget/linewidget")
local Menu             = require("ui/widget/menu")
local NetworkMgr       = require("ui/network/manager")
local Notification     = require("ui/widget/notification")
local QRMessage        = require("ui/widget/qrmessage")
local Screen           = require("device").screen
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local TitleBar         = require("ui/widget/titlebar")
local UIManager        = require("ui/uimanager")
local VerticalGroup    = require("ui/widget/verticalgroup")
local lfs              = require("libs/libkoreader-lfs")

local Config   = require("koreeder_config")
local API      = require("koreeder_api")
local Store    = require("koreeder_store")
local ImgCache = require("koreeder_imgcache")
local T        = require("koreeder_i18n").t

local ArticleReader = InputContainer:extend{
    entries      = nil,
    index        = 1,
    state        = nil,
    resume_view  = nil,
    on_update    = nil,
    on_back_home = nil,
    on_close_all = nil,
}

local function formatShortDate(iso)
    if not iso or iso == "" then return "" end
    local m, d, H, M = iso:match("^%d%d%d%d-(%d%d)-(%d%d)T(%d%d):(%d%d)")
    if m then
        return string.format("%s-%s %s:%s", m, d, H, M)
    end
    return iso:sub(1, 10)
end

local function buildSubtitle(entry)
    local parts = {}
    if entry.feed_title and entry.feed_title ~= "" then
        table.insert(parts, entry.feed_title)
    end
    if entry.author and entry.author ~= "" and entry.author ~= entry.feed_title then
        table.insert(parts, entry.author)
    end
    local dt = formatShortDate(entry.published_at)
    if dt ~= "" then
        table.insert(parts, dt)
    end
    return table.concat(parts, " · ")
end

local function escapeHtml(s)
    local out = (s or "")
        :gsub("&", "&amp;")
        :gsub("<", "&lt;")
        :gsub(">", "&gt;")
        :gsub('"', "&quot;")
    return out
end

local function buildHtml(entry, cfg)
    local raw_body = Store.getEntryContent(entry)
    local has_digest = ArticleReader.hasDigest(raw_body)
    local body = ArticleReader.applyDisplayMode(raw_body, cfg.bilingual_mode, {
        include_digest_lead = false,
    })
    if not cfg.show_images then
        body = body:gsub("<img[^>]*>", "")
        body = body:gsub("<picture.-</picture>", "")
        body = body:gsub("<figure.-</figure>", "")
    else
        local is_online = NetworkMgr:isOnline() and (cfg.bilingual_mode ~= "digest" or not has_digest)
        body = ImgCache.prepareHtml(body, cfg, {
            allow_network = is_online,
            max_images = 16,
            active_base_url = API.last_active_url,
        })
    end

    -- Show full title at top of page 1 if long enough to be truncated in TitleBar
    local title_block = ""
    if entry.title and #entry.title > 42 then
        title_block = "<h1>" .. escapeHtml(entry.title) .. "</h1><hr/>"
    end

    return table.concat({
        "<html><body>",
        title_block,
        "<div class='content'>", body, "</div>",
        "</body></html>",
    })
end

local function scanCustomFonts()
    local fonts = {}
    local seen = {}
    local function scanDir(dir)
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name ~= "." and name ~= ".." and not name:match("^%.") then
                local path = dir .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "file" then
                    local lower = name:lower()
                    if lower:match("%.ttf$") or lower:match("%.otf$") or lower:match("%.ttc$") then
                        local label = name:gsub("%.[^%.]+$", "")
                        if not seen[path] then
                            seen[path] = true
                            table.insert(fonts, { label = label, path = path })
                        end
                    end
                elseif attr and attr.mode == "directory" then
                    -- Scan 1 level deep (e.g. fonts/noto/...)
                    local ok2, iter2, state2 = pcall(lfs.dir, path)
                    if ok2 then
                        for sub in iter2, state2 do
                            if sub ~= "." and sub ~= ".." and not sub:match("^%.") then
                                local spath = path .. "/" .. sub
                                local sattr = lfs.attributes(spath)
                                local slower = sub:lower()
                                if sattr and sattr.mode == "file"
                                    and (slower:match("%.ttf$") or slower:match("%.otf$") or slower:match("%.ttc$")) then
                                    local slabel = sub:gsub("%.[^%.]+$", "")
                                    if not seen[spath] then
                                        seen[spath] = true
                                        table.insert(fonts, { label = slabel, path = spath })
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    scanDir(DataStorage:getDataDir() .. "/fonts")
    table.sort(fonts, function(a, b) return a.label:lower() < b.label:lower() end)
    return fonts
end

-- Copy the selected custom font into html_resource_directory so MuPDF's sandbox
-- loads it cleanly on FAT32/Android without symlinks.
local function stageCustomFont(font_path)
    if not font_path or font_path == "" or font_path == "default" or font_path == "sans" then
        return nil
    end
    local src_attr = lfs.attributes(font_path)
    if not src_attr or src_attr.mode ~= "file" then
        return nil
    end
    local ext = font_path:lower():match("(%.[^%.]+)$") or ".ttf"
    local dir = ImgCache.getCacheDir()
    local target_name = "_active_font" .. ext
    local target_path = dir .. "/" .. target_name

    -- Remove stale _active_font with a different extension
    for _, e in ipairs({ ".ttf", ".otf", ".ttc" }) do
        if e ~= ext then
            os.remove(dir .. "/_active_font" .. e)
        end
    end

    local dst_attr = lfs.attributes(target_path)
    if not dst_attr or dst_attr.size ~= src_attr.size then
        local src = io.open(font_path, "rb")
        if not src then return nil end
        local data = src:read("*a")
        src:close()
        local dst = io.open(target_path, "wb")
        if not dst then return nil end
        dst:write(data)
        dst:close()
    end
    return target_name
end

local function fontDisplayName(font_val)
    if not font_val or font_val == "" or font_val == "default" then
        return T("Default")
    elseif font_val == "sans" then
        return T("Sans")
    end
    local base = font_val:match("([^/]+)$") or font_val
    return (base:gsub("%.[^%.]+$", ""))
end

local function bilingualModeLabel(mode)
    if mode == "zh" then return T("Chinese Only") end
    if mode == "en" then return T("Original Only") end
    if mode == "digest" then return T("Digest") end
    return T("Bilingual")
end

local function nextBilingualMode(mode)
    if mode == "zh" then return "en" end
    if mode == "en" then return "digest" end
    if mode == "digest" then return "both" end
    return "zh"
end

function ArticleReader.bilingualModeLabel(mode)
    return bilingualModeLabel(mode)
end

function ArticleReader.nextBilingualMode(mode)
    return nextBilingualMode(mode)
end

local function cleanBrokenHtmlJunk(html)
    if not html or html == "" then return "" end
    if not html:find("&lt;", 1, true) then return html end
    -- Protect <pre>...</pre> and <code>...</code> blocks so security XSS / HTML
    -- code examples are never modified, then strip escaped raw HTML tag paragraphs.
    local saved = {}
    local function stash(blk)
        table.insert(saved, blk)
        return "\0KO_CODE_" .. tostring(#saved) .. "\0"
    end
    local out = html:gsub("<[Pp][Rr][Ee][^>]*>.-</[Pp][Rr][Ee]>", stash)
    out = out:gsub("<[Cc][Oo][Dd][Ee][^>]*>.-</[Cc][Oo][Dd][Ee]>", stash)
    -- Strip any paragraph consisting solely of escaped raw HTML tag(s) like
    -- "<p>&lt; img id=... &gt;</p>" or "<p>&lt;div class=...&gt;</p>"
    out = out:gsub("<p[^>]*>%s*&lt;%s*/?[A-Za-z][A-Za-z0-9_%-]*%s+[^<]-&gt;%s*</p>", "")
    -- Restore protected code blocks
    out = out:gsub("%zKO_CODE_(%d+)%z", function(idx)
        return saved[tonumber(idx)] or ""
    end)
    return out
end

local function countLangChars(s)
    local plain = (s or "")
        :gsub("<[^>]+>", " ")
        :gsub("&lt;.-&gt;", " ")
        :gsub("https?://%S+", " ")
    local latin = 0
    for _ in plain:gmatch("[A-Za-z]") do latin = latin + 1 end
    local cjk = 0
    for _ in plain:gmatch("[\228-\233][\128-\191][\128-\191]") do cjk = cjk + 1 end
    local words = 0
    for _ in plain:gmatch("[A-Za-z]+") do words = words + 1 end
    return cjk, latin, words
end

local function isMostlyEnglish(s)
    local cjk, latin, words = countLangChars(s)
    -- Strict threshold for untagged bilingual detection (avoids false positives on Chinese articles)
    return latin >= 18 and words >= 4 and (cjk * 4) < latin
end

local function isMostlyChinese(s)
    local cjk, latin = countLangChars(s)
    return cjk >= 4 and (cjk * 3) >= latin
end

-- Relaxed pair matchers used ONLY inside applyDisplayMode on consecutive identical tags
-- (<tag>EN</tag><tag>ZH</tag>) so short headings ("2.1 Task Construction" / "目录")
-- and tech/author sentences ("感谢 Trevor Blackwell、Maria Daniels") switch cleanly.
local function isPairEnglish(s)
    local cjk, latin = countLangChars(s)
    return (cjk == 0 and latin >= 4) or (latin >= 12 and (cjk * 4) < latin)
end

local function isPairChinese(s)
    local cjk = countLangChars(s)
    return cjk >= 2
end

-- Extract optional digest block (<aside>提炼导读...</aside> or <section class="ko-digest">...)
-- and transform interleaved English/Chinese paragraphs cleanly according to mode.
-- Works even after Miniflux's HTML sanitizer strips class/data-* attributes!
function ArticleReader.extractDigest(html)
    if not html or html == "" then return nil, html or "" end
    -- 1. <aside>...提炼导读...</aside><hr/>
    local aside, rest = html:match("^%s*(<aside>.-提炼导读.-</aside>)%s*<hr%s*/?>%s*(.*)$")
    if aside then return aside, rest end
    aside, rest = html:match("^%s*(<aside>.-提炼导读.-</aside>)%s*(.*)$")
    if aside then return aside, rest end
    -- 2. Legacy <section class="ko-digest">...</section>
    local sec, rest2 = html:match('^%s*(<section[^>]-ko%-digest[^>]*>.-</section>)%s*(.*)$')
    if sec then return sec, rest2 end
    -- 3. Sanitized legacy digest without wrapper ("提炼导读 · ...</ul>" followed by body)
    if html:match("^%s*提炼导读%s*·") then
        -- Find end of digest: last </ul> before body starts after "金句与行动启发" / "落地参考" / "风险点" / "影响边界"
        local d_end = nil
        for _, marker in ipairs({ "金句与行动启发", "落地参考与边界", "风险点与观察指标", "影响边界与局限" }) do
            local mpos = html:find(marker, 1, true)
            if mpos then
                local _, uend = html:find("</ul>", mpos, true)
                if uend then
                    d_end = uend
                    break
                end
            end
        end
        if d_end then
            local raw_d = html:sub(1, d_end)
            local raw_b = html:sub(d_end + 1)
            raw_d = raw_d:gsub("^(%s*提炼导读%s*·[^<]+)", "<h2>%1</h2>", 1)
            return "<aside>" .. raw_d .. "</aside>", raw_b
        end
    end
    return nil, html
end

function ArticleReader.hasDigest(html)
    local d = ArticleReader.extractDigest(html)
    return d ~= nil
end

local BILINGUAL_TAGS = { p = true, h2 = true, h3 = true, h4 = true, li = true, blockquote = true }

-- Collect leaf bilingual blocks in document order so sliding-window pairing
-- advances by 1 on non-pairs (e.g. a lone "<p>November 2022</p>" header never
-- desynchronizes all subsequent EN/ZH pairs!).
local function scanBilingualBlocks(body)
    local blocks = {}
    local pos = 1
    local len = #body
    while pos <= len do
        local s, open_end, tag, attr = body:find("<([%a%d]+)([^>]*)>", pos)
        if not s then break end
        local ltag = tag:lower()
        if BILINGUAL_TAGS[ltag] and not attr:match("/%s*$") then
            local close_s, close_e = body:find("</" .. tag .. "%s*>", open_end + 1)
            if not close_s then
                close_s, close_e = body:find("</" .. ltag .. "%s*>", open_end + 1)
            end
            if close_s then
                local inner = body:sub(open_end + 1, close_s - 1)
                -- Only collect leaf blocks; if a container (e.g. <blockquote><p>...</p></blockquote>)
                -- wraps nested blocks, step inside so inner <p> pairs are matched cleanly!
                if inner:find("<[pPhH][234%s>]", 1) or inner:find("<[lL][iI][%s>]", 1) or inner:find("<[bB][lL][oO][cC][kK][qQ][uU][oO][tT][eE][%s>]", 1) then
                    pos = open_end + 1
                else
                    table.insert(blocks, {
                        s = s,
                        e = close_e,
                        tag = ltag,
                        attr = attr,
                        inner = inner,
                        full = body:sub(s, close_e),
                    })
                    pos = close_e + 1
                end
            else
                pos = open_end + 1
            end
        else
            pos = open_end + 1
        end
    end
    return blocks
end

function ArticleReader.hasBilingual(html)
    if not html or html == "" then return false end
    local _, body = ArticleReader.extractDigest(html)
    body = cleanBrokenHtmlJunk(body)
    local total_p = 0
    for _ in body:gmatch("<p[^>]*>") do total_p = total_p + 1 end
    local blocks = scanBilingualBlocks(body)
    local pair_count = 0
    local i = 1
    while i < #blocks do
        local b1, b2 = blocks[i], blocks[i + 1]
        if b1.tag == b2.tag
            and body:sub(b1.e + 1, b2.s - 1):match("^%s*$")
            and isMostlyEnglish(b1.inner)
            and isMostlyChinese(b2.inner) then
            pair_count = pair_count + 1
            i = i + 2
        else
            i = i + 1
        end
    end
    -- Require >= 3 EN/ZH pairs on normal-length articles (prevents false positives
    -- when a Chinese article has 1 stray English quote); allow >= 1 on very short notes.
    if total_p <= 4 then
        return pair_count >= 1
    end
    return pair_count >= 3
end

local function entryHasTag(entry, tag)
    if not entry or type(entry.tags) ~= "table" then return false end
    for _, t in ipairs(entry.tags) do
        if t == tag then return true end
    end
    return false
end

function ArticleReader.entryHasDigest(entry, raw_body)
    if entryHasTag(entry, "koreeder:digest") then
        return true
    end
    return ArticleReader.hasDigest(raw_body)
end

function ArticleReader.entryHasBilingual(entry, raw_body)
    if entryHasTag(entry, "koreeder:bilingual") then
        return true
    end
    -- If server explicitly tagged digest-only (processed by bilingual pipeline without
    -- emitting koreeder:bilingual), trust the explicit metadata to avoid false positives.
    if entryHasTag(entry, "koreeder:digest") then
        return false
    end
    return ArticleReader.hasBilingual(raw_body)
end

function ArticleReader.applyDisplayMode(html, mode, opts)
    if not html or html == "" then return "" end
    mode = mode or "both"
    local include_digest_lead = opts and opts.include_digest_lead == true
    local digest, body = ArticleReader.extractDigest(html)
    body = cleanBrokenHtmlJunk(body)

    if mode == "digest" then
        if digest then
            return '<div class="ko-digest-only">' .. digest .. "</div>"
        end
        -- Short article without digest: fall back to full body
        mode = "both"
    end

    -- Sliding-window transformation of consecutive EN/ZH leaf block pairs
    -- (advances by 1 on non-pairs so lone date/image <p> never shifts phase)
    local blocks = scanBilingualBlocks(body)
    if #blocks >= 2 then
        local out = {}
        local cursor = 1
        local i = 1
        while i <= #blocks do
            local b1 = blocks[i]
            local b2 = blocks[i + 1]
            if b2
                and b1.tag == b2.tag
                and body:sub(b1.e + 1, b2.s - 1):match("^%s*$")
                and isPairEnglish(b1.inner)
                and isPairChinese(b2.inner) then
                table.insert(out, body:sub(cursor, b1.s - 1))
                if mode == "zh" then
                    table.insert(out, "<" .. b2.tag .. b2.attr .. ">" .. b2.inner .. "</" .. b2.tag .. ">")
                elseif mode == "en" then
                    table.insert(out, b1.full)
                else
                    table.insert(out, "<" .. b1.tag .. b1.attr .. ' class="ko-en">' .. b1.inner .. "</" .. b1.tag .. ">")
                    table.insert(out, "<" .. b2.tag .. b2.attr .. ' class="ko-zh">' .. b2.inner .. "</" .. b2.tag .. ">")
                end
                cursor = b2.e + 1
                i = i + 2
            else
                i = i + 1
            end
        end
        table.insert(out, body:sub(cursor))
        body = table.concat(out)
    end

    -- Native Reader (no top tab bar): place executive digest on Page 1 followed
    -- by a page break so flipping 1 page flows right into full text.
    -- Built-in Reader (has dedicated top 导读 tab): start directly at paragraph 1!
    if digest and include_digest_lead then
        return '<div class="ko-digest-lead">' .. digest .. '</div><div class="ko-article-body">' .. body .. "</div>"
    end
    return body
end

function ArticleReader.bilingualCss(mode, has_digest)
    local digest_style = [[
        .ko-digest-lead {
            page-break-after: always;
            break-after: page;
            margin: 0 0 1em 0;
            padding: 0.4em 0.7em;
            border-left: 3px solid #333;
            background: #f5f5f5;
        }
        .ko-digest-only aside, .ko-digest-lead aside {
            margin: 0;
            padding: 0;
        }
        .ko-digest-only h2, .ko-digest-lead h2 {
            font-size: 1.05em;
            margin: 0 0 0.4em 0;
            border-bottom: 1px solid #bbb;
            padding-bottom: 0.25em;
        }
        .ko-digest-only h3, .ko-digest-lead h3 {
            font-size: 0.98em;
            margin: 0.55em 0 0.2em 0;
        }
        .ko-digest-only ul, .ko-digest-lead ul {
            margin: 0.2em 0 0.4em 0;
            padding-left: 1.2em;
        }
        .ko-digest-only li, .ko-digest-lead li {
            margin: 0.25em 0;
        }
    ]]
    if mode == "digest" and has_digest then
        return digest_style
    end
    if mode == "zh" then
        return digest_style .. [[
        .ko-en { display: none !important; }
        .ko-zh { margin: 0.65em 0; padding-left: 0; border-left: none; color: #000; }
        ]]
    elseif mode == "en" then
        return digest_style .. [[
        .ko-zh { display: none !important; }
        ]]
    end
    return digest_style .. [[
        .ko-zh {
            color: #222;
            margin: -0.2em 0 0.85em 0;
            padding-left: 0.65em;
            border-left: 2px solid #888;
        }
        li .ko-zh {
            margin: 0.25em 0 0.45em 0;
        }
    ]]
end

local function buildCss(cfg, has_digest)
    local fs = tonumber(cfg.reader_font_size) or 22
    local lh = tonumber(cfg.reader_line_height) or 1.55
    local font_val = cfg.reader_font_family or "default"
    local font_face_rule = ""
    local ff = "serif"

    if font_val == "sans" then
        ff = "sans-serif"
    elseif font_val ~= "default" and font_val ~= "" then
        local staged = stageCustomFont(font_val)
        if staged then
            font_face_rule = string.format(
                '@font-face { font-family: "KOReederCustom"; src: url("%s"); }\n',
                staged
            )
            ff = '"KOReederCustom", serif'
        end
    end

    return string.format([[
        %s@page { margin: 0; }
        body {
            font-family: %s;
            font-size: %dpx;
            line-height: %.2f;
            margin: 0;
            padding: 0 8px 16px 8px;
            color: #000;
        }
        h1 {
            font-size: 1.35em;
            line-height: 1.3;
            margin: 0.2em 0 0.4em 0;
        }
        .meta {
            font-size: 0.78em;
            color: #444;
            margin-bottom: 0.6em;
        }
        hr {
            border: 0;
            border-top: 1px solid #999;
            margin: 0.5em 0 0.8em 0;
        }
        p {
            margin: 0.65em 0;
            text-align: justify;
        }
        img {
            max-width: 100%%;
            height: auto;
            display: block;
            margin: 0.6em auto;
        }
        pre, code {
            font-size: 0.85em;
            background: #eee;
        }
        blockquote {
            margin: 0.6em 0;
            padding-left: 0.8em;
            border-left: 3px solid #666;
            color: #333;
        }
        a {
            color: #000;
            text-decoration: underline;
        }
        %s
    ]], font_face_rule, ff, fs, lh, ArticleReader.bilingualCss(cfg.bilingual_mode, has_digest))
end

function ArticleReader:init()
    self.cfg = Config.load()
    self.dimen = Geom:new{
        x = 0, y = 0,
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }

    if Device:hasKeys() then
        local group = Device.input and Device.input.group
        self.key_events = {
            NextPage = group and { { group.PgFwd }, { "Right" } } or { { "RPgFwd" }, { "LPgFwd" }, { "Right" } },
            PrevPage = group and { { group.PgBack }, { "Left" } } or { { "RPgBack" }, { "LPgBack" }, { "Left" } },
            Close    = group and { { group.Back } } or { { "Back" } },
        }
    end

    self.ges_events = {
        Swipe = {
            GestureRange:new{
                ges = "swipe",
                range = self.dimen,
            },
        },
    }

    self:_openCurrent()
end

function ArticleReader:_currentEntry()
    if not self.entries or #self.entries == 0 then return nil end
    return self.entries[self.index]
end

function ArticleReader:_finalizeCurrentProgress()
    local entry = self:_currentEntry()
    if not entry then return end

    local hb = self.html_widget and self.html_widget.htmlbox_widget
    local total = math.max(1, (hb and hb.page_count) or 1)
    local seen = math.max(self.max_page_seen or 1, (hb and hb.page_number) or 1)
    local pct = (total <= 1 or seen >= total) and 100 or math.floor((seen / total) * 100 + 0.5)
    if self.state and Store.recordProgress then
        pcall(Store.recordProgress, self.state, entry.id, pct)
    end

    if not self.cfg.mark_read_on_open or entry.status == "read" then return end

    if total <= 1 or seen >= total or entry.starred then
        -- 100% finished (or starred): true "Read" (interested)
        Store.setEntryStatus(self.state, entry.id, "read")
        self:_flushIfOnline()
    else
        -- Exited early (e.g. only 10% read, unstarred): "Archive / Skipped" (not interested)
        Store.markEntriesSkipped(self.state, { entry.id })
    end
    if self.on_update then self.on_update() end
end

function ArticleReader:_openCurrent()
    local entry = self:_currentEntry()
    if not entry then
        UIManager:close(self)
        return
    end

    self.max_page_seen = 1
    self._end_confirm_ts = nil
    self:_buildLayout()

    -- If single-page article (100% visible immediately), mark as true Read right away
    local hb = self.html_widget and self.html_widget.htmlbox_widget
    local total = (hb and hb.page_count) or 1
    if self.cfg.mark_read_on_open and total <= 1 and entry.status ~= "read" then
        Store.setEntryStatus(self.state, entry.id, "read")
        if self.on_update then self.on_update() end
    end

    UIManager:setDirty(self, "full")
end

function ArticleReader:_buildLayout(restore_ratio)
    local entry = self:_currentEntry()
    local w = Screen:getWidth()
    local h = Screen:getHeight()
    local pad = Screen:scaleBySize(12)

    local title_bar = TitleBar:new{
        width = w,
        title = entry.title or T("Article"),
        subtitle = buildSubtitle(entry),
        title_shrink_font_to_fit = true,
        subtitle_truncate_left = false,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function()
            self:showArticleMenu()
        end,
        close_callback = function()
            self:onClose()
        end,
    }
    self.title_bar = title_bar

    local btn_w = math.floor(w / 5)
    local icon_sz = Screen:scaleBySize(26)
    self.star_btn = Button:new{
        icon = entry.starred and "star.full" or "star.empty",
        icon_width = icon_sz,
        icon_height = icon_sz,
        width = btn_w,
        bordersize = 0,
        callback = function() self:toggleStar() end,
    }
    local footer_buttons = HorizontalGroup:new{
        align = "center",
        Button:new{
            icon = "chevron.left",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            enabled = self.index > 1,
            callback = function() self:goPrevArticle() end,
        },
        self.star_btn,
        Button:new{
            icon = "appbar.textsize",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            callback = function() self:showTypographyDialog() end,
        },
        Button:new{
            icon = "book.opened",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = btn_w,
            bordersize = 0,
            callback = function() self:openInNativeReader() end,
        },
        Button:new{
            icon = "chevron.right",
            icon_width = icon_sz,
            icon_height = icon_sz,
            width = w - btn_w * 4,
            bordersize = 0,
            enabled = self.index < #self.entries,
            callback = function() self:goNextArticle() end,
        },
    }

    local sep_h = Screen:scaleBySize(1)
    local footer_h = footer_buttons:getSize().h + Screen:scaleBySize(10)

    -- Smart auto-showing mode tab bar right below TitleBar:
    -- only shown when the article actually has bilingual content or a digest.
    local raw_body = Store.getEntryContent(entry)
    local has_bilingual = ArticleReader.entryHasBilingual(entry, raw_body)
    local has_digest = ArticleReader.entryHasDigest(entry, raw_body)
    local mode_tabs = nil
    if has_bilingual and has_digest then
        mode_tabs = {
            { mode = "both",   label = T("Both") },
            { mode = "zh",     label = T("ZH") },
            { mode = "en",     label = T("EN") },
            { mode = "digest", label = T("Sum") },
        }
    elseif has_bilingual then
        mode_tabs = {
            { mode = "both", label = T("Both") },
            { mode = "zh",   label = T("ZH") },
            { mode = "en",   label = T("EN") },
        }
    elseif has_digest then
        mode_tabs = {
            { mode = "both",   label = T("Full Text") },
            { mode = "digest", label = T("Sum") },
        }
    end

    local mode_bar = nil
    local mode_bar_h = 0
    if mode_tabs then
        local cur_mode = self.cfg.bilingual_mode or "both"
        if (not has_bilingual) and (cur_mode == "zh" or cur_mode == "en") then
            cur_mode = "both"
        elseif (not has_digest) and cur_mode == "digest" then
            cur_mode = "both"
        end
        local tab_row = HorizontalGroup:new{ align = "center" }
        local n_tabs = #mode_tabs
        local tab_w = math.floor(w / n_tabs)
        for i, tb in ipairs(mode_tabs) do
            local is_active = (cur_mode == tb.mode)
            local this_w = (i == n_tabs) and (w - tab_w * (n_tabs - 1)) or tab_w
            local target_mode = tb.mode
            table.insert(tab_row, Button:new{
                text = (is_active and "● " or "") .. tb.label,
                text_font_size = 16,
                text_font_bold = is_active,
                width = this_w,
                bordersize = 0,
                padding_v = Screen:scaleBySize(4),
                callback = function()
                    if (self.cfg.bilingual_mode or "both") == target_mode then return end
                    local ratio = (target_mode == "digest" or cur_mode == "digest") and 0 or self:_currentScrollRatio()
                    self.cfg = Config.set("bilingual_mode", target_mode)
                    self:_buildLayout(ratio)
                    UIManager:setDirty(self, "full")
                end,
            })
        end
        mode_bar = VerticalGroup:new{
            align = "center",
            tab_row,
            LineWidget:new{
                dimen = Geom:new{ w = w, h = sep_h },
                background = Blitbuffer.COLOR_GRAY_E,
            },
        }
        mode_bar_h = mode_bar:getSize().h
    end
    self.mode_bar = mode_bar
    self.mode_tabs = mode_tabs

    local html_h = h - title_bar:getHeight() - mode_bar_h - footer_h - sep_h - pad

    local rendered_html = buildHtml(entry, self.cfg)
    self.html_widget = ScrollHtmlWidget:new{
        html_body = rendered_html,
        css = buildCss(self.cfg, ArticleReader.hasDigest(rendered_html)),
        html_resource_directory = ImgCache.getCacheDir(),
        default_font_size = tonumber(self.cfg.reader_font_size) or 22,
        width = w - pad * 2,
        height = html_h,
        dialog = self,
        html_link_tapped_callback = function(link)
            self:handleHtmlLinkTap(link)
        end,
    }

    -- Respect KOReader's global "Disable tap page turns" setting (prevents
    -- accidental thumb-edge taps firing a second turn alongside Voyage side keys).
    if G_reader_settings and G_reader_settings:isTrue("page_turns_disable_tap") then
        if self.html_widget.setTapScrollEnabled then
            self.html_widget:setTapScrollEnabled(false)
        else
            self.html_widget.ignore_taps = true
        end
    end

    -- Hook ScrollHtmlWidget boundary handlers so side keys, tap, and vertical
    -- swipe all advance cleanly to next/prev article at the top/bottom edge,
    -- while tracking max_page_seen for 100% Read vs. early-exit Archive.
    local orig_scroll = self.html_widget.scrollText
    self.html_widget.onScrollDown = function(hw)
        if Config.shouldDebouncePageTurn(self) then return true end
        local hb = hw.htmlbox_widget
        if hb and hb.page_count and hb.page_number >= hb.page_count then
            self.max_page_seen = hb.page_count
            local cur_e = self:_currentEntry()
            if cur_e and self.cfg.mark_read_on_open and cur_e.status ~= "read" then
                Store.setEntryStatus(self.state, cur_e.id, "read")
                if self.on_update then self.on_update() end
            end
            if self.index < #self.entries then
                local now = Config.nowSec()
                local win = Config.END_CONFIRM_WINDOW_SEC or 4.0
                if self._end_confirm_ts and (now - self._end_confirm_ts) >= 0 and (now - self._end_confirm_ts) <= win then
                    self._end_confirm_ts = nil
                    self:goNextArticle()
                else
                    self._end_confirm_ts = now
                    UIManager:show(Notification:new{
                        text = T("End of article · Press again for next"),
                        timeout = 2,
                    })
                end
            else
                self._end_confirm_ts = nil
                UIManager:show(Notification:new{ text = T("Last article") })
            end
            return true
        end
        self._end_confirm_ts = nil
        if orig_scroll then orig_scroll(hw, 1) end
        if hb and hb.page_number then
            self.max_page_seen = math.max(self.max_page_seen or 1, hb.page_number)
            if hb.page_count and self.max_page_seen >= hb.page_count then
                local cur_e = self:_currentEntry()
                if cur_e and self.cfg.mark_read_on_open and cur_e.status ~= "read" then
                    Store.setEntryStatus(self.state, cur_e.id, "read")
                    if self.on_update then self.on_update() end
                end
            end
        end
        return true
    end
    self.html_widget.onScrollUp = function(hw)
        if Config.shouldDebouncePageTurn(self) then return true end
        self._end_confirm_ts = nil
        local hb = hw.htmlbox_widget
        if hb and hb.page_number and hb.page_number <= 1 then
            self:goPrevArticle()
            return true
        end
        if orig_scroll then orig_scroll(hw, -1) end
        return true
    end
    if orig_scroll then
        self.html_widget.scrollText = function(hw, direction)
            if direction > 0 then
                hw:onScrollDown()
            elseif direction < 0 then
                hw:onScrollUp()
            end
        end
    end

    if restore_ratio and restore_ratio > 0 and self.html_widget.scrollToRatio then
        pcall(self.html_widget.scrollToRatio, self.html_widget, restore_ratio)
    end

    local page_col = VerticalGroup:new{
        align = "center",
        title_bar,
    }
    if mode_bar then
        table.insert(page_col, mode_bar)
    end
    table.insert(page_col, FrameContainer:new{
        bordersize = 0,
        padding_left = pad,
        padding_right = pad,
        padding_top = math.floor(pad / 2),
        padding_bottom = math.floor(pad / 2),
        self.html_widget,
    })
    table.insert(page_col, LineWidget:new{
        dimen = Geom:new{ w = w, h = sep_h },
        background = Blitbuffer.COLOR_GRAY,
    })
    table.insert(page_col, FrameContainer:new{
        bordersize = 0,
        padding_top = Screen:scaleBySize(4),
        padding_bottom = Screen:scaleBySize(4),
        footer_buttons,
    })

    self[1] = FrameContainer:new{
        width = w,
        height = h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        page_col,
    }
end

function ArticleReader:onKeyRepeat()
    -- Ignore OS key-repeat so holding Kindle Voyage FSR pressure sensors
    -- slightly too long never fires a second page turn.
    return true
end

function ArticleReader:onScrollDown()
    return self:onNextPage()
end

function ArticleReader:onScrollUp()
    return self:onPrevPage()
end

function ArticleReader:onNextPage()
    if self.html_widget and self.html_widget.onScrollDown then
        return self.html_widget:onScrollDown()
    end
    self:goNextArticle()
    return true
end

function ArticleReader:onPrevPage()
    if self.html_widget and self.html_widget.onScrollUp then
        return self.html_widget:onScrollUp()
    end
    self:goPrevArticle()
    return true
end

function ArticleReader:onSwipe(_, ges)
    if ges.direction == "west" then
        self:goNextArticle()
        return true
    elseif ges.direction == "east" then
        self:goPrevArticle()
        return true
    elseif ges.direction == "north" then
        return self:onNextPage()
    elseif ges.direction == "south" then
        return self:onPrevPage()
    end
    return false
end

function ArticleReader:goNextArticle()
    self:_finalizeCurrentProgress()
    if self.index < #self.entries then
        self.index = self.index + 1
        self:_openCurrent()
    else
        UIManager:show(Notification:new{ text = T("Last article") })
    end
end

function ArticleReader:goPrevArticle()
    self:_finalizeCurrentProgress()
    if self.index > 1 then
        self.index = self.index - 1
        self:_openCurrent()
    else
        UIManager:show(Notification:new{ text = T("First article") })
    end
end

function ArticleReader:_currentScrollRatio()
    if self.html_widget and self.html_widget.getCurrentRatio then
        local ok, r = pcall(self.html_widget.getCurrentRatio, self.html_widget)
        if ok and type(r) == "number" then return r end
    end
    return 0
end

-- Silently push queued read/star mutations if Wi-Fi is ALREADY online
-- (never wakes Wi-Fi when offline, keeps iPhone Reeder & Miniflux in sync immediately).
function ArticleReader:_flushIfOnline()
    if not self.state or Store.countPending(self.state) == 0 then return end
    if not NetworkMgr:isOnline() then return end
    if not Config.isConfigured(self.cfg) then return end
    local ok = pcall(Store.flushPending, self.state, API, self.cfg)
    if ok and self.on_update then
        self.on_update()
    end
end

function ArticleReader:toggleStar()
    local entry = self:_currentEntry()
    if not entry then return end
    local starred = Store.toggleEntryStar(self.state, entry.id)
    if self.on_update then self.on_update() end
    -- Update star icon in place without resetting reading scroll position!
    if self.star_btn and self.star_btn.setIcon then
        self.star_btn:setIcon(starred and "star.full" or "star.empty", self.star_btn.width)
        UIManager:setDirty(self, "ui")
    else
        local ratio = self:_currentScrollRatio()
        self:_buildLayout(ratio)
        UIManager:setDirty(self, "ui")
    end
    local synced = false
    if NetworkMgr:isOnline() and Config.isConfigured(self.cfg) then
        local ok, flush_ok = pcall(Store.flushPending, self.state, API, self.cfg)
        synced = ok and flush_ok
        if synced and self.on_update then self.on_update() end
    end
    UIManager:show(Notification:new{
        text = starred
            and (synced and T("Starred (synced)") or T("Starred (pending)"))
            or  (synced and T("Unstarred (synced)") or T("Unstarred (pending)")),
    })
end

function ArticleReader:toggleRead()
    local entry = self:_currentEntry()
    if not entry then return end
    local next_status = (entry.status == "read") and "unread" or "read"
    Store.setEntryStatus(self.state, entry.id, next_status)
    self:_flushIfOnline()
    if self.on_update then self.on_update() end
    UIManager:show(Notification:new{
        text = (next_status == "read") and T("Marked read") or T("Marked unread"),
    })
end

function ArticleReader:fetchFullText()
    local entry = self:_currentEntry()
    if not entry then return end
    NetworkMgr:runWhenOnline(function()
        local msg = InfoMessage:new{ text = T("Fetching full text…") }
        UIManager:show(msg)
        UIManager:forceRePaint()
        local res, err = API.fetchOriginalContent(self.cfg, entry.id)
        UIManager:close(msg)
        if res and res.content and res.content ~= "" then
            Store.updateEntryContent(self.state, entry.id, res.content)
            self:_buildLayout()
            UIManager:setDirty(self, "full")
        else
            UIManager:show(InfoMessage:new{
                text = T("Full-text failed:\n") .. tostring(err or "empty"),
                timeout = 3,
            })
        end
    end)
end

function ArticleReader.extractPlainShareText(entry, max_bytes)
    if not entry then return "" end
    local raw = Store.getEntryContent(entry) or ""
    local digest, body = ArticleReader.extractDigest(raw)
    local src = digest or ArticleReader.applyDisplayMode(body, "zh", { include_digest_lead = false })
    -- Strip HTML tags and any raw URLs so shared text contains pure prose only
    local txt = src
        :gsub("<br%s*/?>", "\n")
        :gsub("</p>", "\n")
        :gsub("</li>", "\n")
        :gsub("</h[1-6]>", "\n")
        :gsub("<[^>]+>", "")
        :gsub("https?://%S+", "")
        :gsub("&nbsp;", " ")
        :gsub("&amp;", "&")
        :gsub("&lt;", "<")
        :gsub("&gt;", ">")
        :gsub("&quot;", '"')
        :gsub("&#39;", "'")
        :gsub("\n%s*\n+", "\n")
        :gsub("^%s+", "")
        :gsub("%s+$", "")
    local title = (entry.title or ""):gsub("%s*|%s*.*$", "")
    local full = (title ~= "" and (title .. "\n\n" .. txt)) or txt
    if max_bytes and #full > max_bytes then
        -- Safe UTF-8 truncation so QR payload stays crisp and scannable offline
        local cut = max_bytes
        while cut > 1 and full:byte(cut) >= 0x80 and full:byte(cut) < 0xC0 do
            cut = cut - 1
        end
        full = full:sub(1, cut - 1) .. "…"
    end
    return full
end

function ArticleReader:sharePlainText()
    local entry = self:_currentEntry()
    if not entry then return end
    local w = Screen:getWidth()
    -- Only copy to system clipboard on Android (where WeChat lives on the same device).
    -- On Kindle / e-ink devices, always show an offline QR code for phone scanning!
    if Device.isAndroid and Device:isAndroid() and Device.hasClipboard and Device:hasClipboard()
        and Device.input and Device.input.setClipboardText then
        local text = ArticleReader.extractPlainShareText(entry)
        Device.input.setClipboardText(text)
        UIManager:show(Notification:new{ text = T("Copied plain text") })
        return
    end
    -- Offline QR code on Kindle (safe <= 420 bytes for fast phone scanning)
    local text = ArticleReader.extractPlainShareText(entry, 420)
    UIManager:show(QRMessage:new{
        text = text,
        width = math.floor(w * 0.78),
    })
end

function ArticleReader:_findLocalEntry(entry_id, url)
    local entries = self.state and self.state.entries
    if not entries then return nil end
    local target_num = entry_id and tonumber(entry_id) or nil
    for _, e in ipairs(entries) do
        if target_num and tonumber(e.id) == target_num then
            return e
        end
    end
    if url and url ~= "" then
        for _, e in ipairs(entries) do
            if e.url == url then
                return e
            end
        end
    end
    return nil
end

function ArticleReader:handleHtmlLinkTap(link)
    local url = type(link) == "table" and (link.uri or link.url) or tostring(link or "")
    if not url or url == "" then return end

    local eid = url:match("/entry/(%d+)") or url:match("koreeder://entry/(%d+)")
    local target = self:_findLocalEntry(eid, url)
    if target then
        UIManager:show(ArticleReader:new{
            entries      = { target },
            index        = 1,
            state        = self.state,
            on_update    = self.on_update,
            on_back_home = self.on_back_home,
            on_close_all = self.on_close_all,
        })
        return
    end

    if eid then
        UIManager:show(Notification:new{
            text = string.format("本地缓存未找到文章 #%s，请先同步", tostring(eid)),
            timeout = 2.5,
        })
        return
    end

    if url:match("^https?://") then
        local w = Screen:getWidth()
        UIManager:show(QRMessage:new{
            text = url,
            width = math.floor(w * 0.75),
        })
    end
end

function ArticleReader:showShareMenu()
    local entry = self:_currentEntry()
    if not entry then return end
    local w = Screen:getWidth()
    local dlg
    dlg = ButtonDialog:new{
        title = T("Share"),
        buttons = {
            {
                {
                    text = T("Plain Text (No URL)"),
                    callback = function()
                        UIManager:close(dlg)
                        self:sharePlainText()
                    end,
                },
            },
            {
                {
                    text = T("Original URL (QR)"),
                    enabled = entry.url ~= nil and entry.url ~= "",
                    callback = function()
                        UIManager:close(dlg)
                        UIManager:show(QRMessage:new{
                            text = entry.url,
                            width = math.floor(w * 0.75),
                        })
                    end,
                },
            },
            {
                {
                    text = T("Cancel"),
                    callback = function() UIManager:close(dlg) end,
                },
            },
        },
    }
    UIManager:show(dlg)
end

function ArticleReader:showArticleMenu()
    local entry = self:_currentEntry()
    if not entry then return end
    local w = Screen:getWidth()
    local dialog
    dialog = ButtonDialog:new{
        title = entry.feed_title or T("Article"),
        buttons = {
            {
                {
                    text = T("Back to Folders"),
                    callback = function()
                        UIManager:close(dialog)
                        self:_flushIfOnline()
                        if self.on_back_home then
                            self.on_back_home()
                        else
                            UIManager:close(self)
                        end
                    end,
                },
                {
                    text = T("Native Reader"),
                    callback = function()
                        UIManager:close(dialog)
                        self:openInNativeReader()
                    end,
                },
            },
            {
                {
                    text = (entry.status == "read") and T("Mark Unread") or T("Mark Read (Single)"),
                    callback = function()
                        UIManager:close(dialog)
                        self:toggleRead()
                    end,
                },
                {
                    text = entry.starred and T("Unstar") or T("Star"),
                    callback = function()
                        UIManager:close(dialog)
                        self:toggleStar()
                    end,
                },
            },
            {
                {
                    text = T("Fetch Full Text"),
                    callback = function()
                        UIManager:close(dialog)
                        self:fetchFullText()
                    end,
                },
                {
                    text = T("Share"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showShareMenu()
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function ArticleReader:showFontPicker()
    local cur = self.cfg.reader_font_family or "default"
    local items = {
        { text = T("Default"), value = "default", mandatory = (cur == "default") and "✓" or "" },
        { text = T("Sans"),    value = "sans",    mandatory = (cur == "sans") and "✓" or "" },
    }
    for _, f in ipairs(scanCustomFonts()) do
        table.insert(items, {
            text = f.label,
            value = f.path,
            mandatory = (cur == f.path) and "✓" or "",
        })
    end

    local picker
    picker = Menu:new{
        title = T("Select Font"),
        item_table = items,
        onMenuSelect = function(_, item)
            UIManager:close(picker)
            local ratio = self:_currentScrollRatio()
            Config.set("reader_font_family", item.value)
            self.cfg = Config.load()
            self:_buildLayout(ratio)
            UIManager:setDirty(self, "ui")
        end,
    }
    UIManager:show(picker)
end

function ArticleReader:showTypographyDialog()
    local cfg = Config.load()
    self.cfg = cfg
    local fs = tonumber(cfg.reader_font_size) or 22
    local lh = tonumber(cfg.reader_line_height) or 1.55
    local ff = cfg.reader_font_family or "default"

    local dialog
    local function applyAndReopen()
        UIManager:close(dialog)
        local ratio = self:_currentScrollRatio()
        self.cfg = Config.load()
        self:_buildLayout(ratio)
        UIManager:setDirty(self, "ui")
        self:showTypographyDialog()
    end

    dialog = ButtonDialog:new{
        title = T("Typography"),
        buttons = {
            {
                {
                    text = "A-",
                    enabled = fs > 14,
                    callback = function()
                        Config.set("reader_font_size", math.max(14, fs - 2))
                        applyAndReopen()
                    end,
                },
                {
                    text = string.format(T("Size: %d"), fs),
                    enabled = false,
                },
                {
                    text = "A+",
                    enabled = fs < 36,
                    callback = function()
                        Config.set("reader_font_size", math.min(36, fs + 2))
                        applyAndReopen()
                    end,
                },
            },
            {
                {
                    text = T("Tighter"),
                    enabled = lh > 1.25,
                    callback = function()
                        local next_lh = math.max(1.25, math.floor((lh - 0.1) * 100 + 0.5) / 100)
                        Config.set("reader_line_height", next_lh)
                        applyAndReopen()
                    end,
                },
                {
                    text = string.format(T("Line: %.2f"), lh),
                    enabled = false,
                },
                {
                    text = T("Wider"),
                    enabled = lh < 2.05,
                    callback = function()
                        local next_lh = math.min(2.05, math.floor((lh + 0.1) * 100 + 0.5) / 100)
                        Config.set("reader_line_height", next_lh)
                        applyAndReopen()
                    end,
                },
            },
            {
                {
                    text = T("Font: ") .. fontDisplayName(ff),
                    callback = function()
                        UIManager:close(dialog)
                        self:showFontPicker()
                    end,
                },
            },
            {
                {
                    text = ((self.cfg.bilingual_mode or "both") == "both" and "✓ " or "") .. T("Both"),
                    callback = function()
                        Config.set("bilingual_mode", "both")
                        applyAndReopen()
                    end,
                },
                {
                    text = (self.cfg.bilingual_mode == "zh" and "✓ " or "") .. T("ZH"),
                    callback = function()
                        Config.set("bilingual_mode", "zh")
                        applyAndReopen()
                    end,
                },
                {
                    text = (self.cfg.bilingual_mode == "en" and "✓ " or "") .. T("EN"),
                    callback = function()
                        Config.set("bilingual_mode", "en")
                        applyAndReopen()
                    end,
                },
                {
                    text = (self.cfg.bilingual_mode == "digest" and "✓ " or "") .. T("Sum"),
                    callback = function()
                        Config.set("bilingual_mode", "digest")
                        applyAndReopen()
                    end,
                },
            },
            {
                {
                    text = T("Done"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

local function pruneExportedArticles(dir, keep_max)
    keep_max = keep_max or 30
    local files = {}
    for name in lfs.dir(dir) do
        if name:match("%.html$") then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "file" then
                -- Preserve any article that has a KOReader .sdr sidecar (highlights/notes)
                local sdr_path = path:gsub("%.html$", ".sdr")
                local sdr_attr = lfs.attributes(sdr_path)
                if not (sdr_attr and sdr_attr.mode == "directory") then
                    table.insert(files, { path = path, mtime = attr.modification or 0 })
                end
            end
        end
    end
    if #files <= keep_max then return end
    table.sort(files, function(a, b) return a.mtime > b.mtime end)
    for i = keep_max + 1, #files do
        os.remove(files[i].path)
    end
end

-- Export an article to a standalone UTF-8 HTML file under koreeder/articles/.
function ArticleReader.exportEntryToHtml(entry, cfg)
    if not entry then return nil end
    cfg = cfg or Config.load()

    local articles_dir = Config.getBaseDir() .. "/articles"
    lfs.mkdir(articles_dir)
    pcall(pruneExportedArticles, articles_dir, 30)

    local raw_body = Store.getEntryContent(entry)
    local has_digest = ArticleReader.hasDigest(raw_body)
    local body = ArticleReader.applyDisplayMode(raw_body, cfg.bilingual_mode, {
        include_digest_lead = true,
    })
    if not cfg.show_images then
        body = body:gsub("<img[^>]*>", "")
        body = body:gsub("<picture.-</picture>", "")
        body = body:gsub("<figure.-</figure>", "")
    else
        local is_online = NetworkMgr:isOnline() and (cfg.bilingual_mode ~= "digest" or not has_digest)
        body = ImgCache.prepareHtml(body, cfg, {
            allow_network = is_online,
            max_images = 16,
            active_base_url = API.last_active_url,
        })
        -- Resolve cached images relative to koreeder/articles/ -> koreeder/img_cache/
        body = body:gsub('<img src="([^"]+)"', '<img src="../img_cache/%1"')
    end

    local meta_parts = {}
    if entry.feed_title and entry.feed_title ~= "" then
        table.insert(meta_parts, escapeHtml(entry.feed_title))
    end
    if entry.author and entry.author ~= "" then
        table.insert(meta_parts, escapeHtml(entry.author))
    end
    local dt = formatShortDate(entry.published_at)
    if dt ~= "" then table.insert(meta_parts, dt) end
    if entry.reading_time and entry.reading_time > 0 then
        table.insert(meta_parts, string.format("%d min", entry.reading_time))
    end

    local html = table.concat({
        '<!DOCTYPE html><html><head><meta charset="utf-8"/>',
        "<title>", escapeHtml(entry.title), "</title>",
        "<style>",
        "body { margin: 0; padding: 0; }",
        "h1 { font-size: 1.35em; line-height: 1.3; margin: 0.4em 0; }",
        ".meta { font-size: 0.8em; color: #555; margin-bottom: 0.8em; }",
        "hr { border: 0; border-top: 1px solid #999; margin: 0.6em 0 1em 0; }",
        "img { max-width: 100%; height: auto; display: block; margin: 0.6em auto; }",
        "blockquote { margin: 0.6em 0; padding-left: 0.8em; border-left: 3px solid #666; }",
        "pre { white-space: pre-wrap; word-break: break-all; font-size: 0.82em; background: #f2f2f2; padding: 0.45em 0.6em; border: 1px solid #ccc; margin: 0.6em 0; }",
        "code { font-size: 0.86em; background: #f2f2f2; padding: 0 0.18em; }",
        "pre code { background: transparent; padding: 0; font-size: 1em; }",
        "table { border-collapse: collapse; width: 100%; font-size: 0.85em; margin: 0.6em 0; }",
        "th, td { border: 1px solid #999; padding: 0.25em 0.4em; text-align: left; }",
        "th { background: #eee; font-weight: bold; }",
        ArticleReader.bilingualCss(cfg.bilingual_mode, ArticleReader.hasDigest(body)),
        "</style></head><body>",
        "<h1>", escapeHtml(entry.title), "</h1>",
        '<div class="meta">', table.concat(meta_parts, " · "), "</div>",
        "<hr/>",
        body,
        "</body></html>",
    })

    local html_path = string.format("%s/article_%s.html", articles_dir, tostring(entry.id or os.time()))
    local f = io.open(html_path, "wb")
    if not f then
        return nil
    end
    f:write(html)
    f:close()
    return html_path
end

-- Export & open an article in KOReader's native crengine ReaderUI (unlocks
-- highlights, notes, offline dictionaries, LocalSend, AI plugins, and native
-- fonts). Keeps session state so EndOfBook double-press advances to next article
-- and QuickMenu -> KO Reeder returns straight to the article list.
function ArticleReader.openEntryInNativeReader(entry, opts)
    opts = opts or {}
    local cfg = opts.cfg or Config.load()
    local html_path = ArticleReader.exportEntryToHtml(entry, cfg)
    if not html_path then
        UIManager:show(InfoMessage:new{ text = T("Failed to export HTML.") })
        return false
    end

    -- Opening in native KOReader Reader is a strong interest signal -> mark as true Read
    if opts.state and cfg.mark_read_on_open and entry.status ~= "read" then
        Store.setEntryStatus(opts.state, entry.id, "read")
        if opts.on_update then opts.on_update() end
    end

    -- Persist list resume context & native reading session (for EndOfBook next article)
    if opts.resume_view then
        Config._resume_view = opts.resume_view
    end
    if opts.entries and opts.index then
        Config._native_session = {
            entries     = opts.entries,
            index       = opts.index,
            state       = opts.state,
            resume_view = opts.resume_view or Config._resume_view,
        }
    end

    -- Silently push queued mutations if Wi-Fi is already connected
    if opts.state and Store.countPending(opts.state) > 0
        and NetworkMgr:isOnline() and Config.isConfigured(cfg) then
        pcall(Store.flushPending, opts.state, API, cfg)
    end

    Config._switching_native = true

    if opts.close_ui then
        opts.close_ui()
    end

    local show_hint = opts.show_hint ~= false
    UIManager:scheduleIn(0.1, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance and ReaderUI.instance.switchDocument then
            ReaderUI.instance:switchDocument(html_path)
        else
            ReaderUI:showReader(html_path)
        end
        UIManager:scheduleIn(0.6, function()
            Config._switching_native = false
        end)
        if show_hint then
            UIManager:scheduleIn(0.3, function()
                UIManager:show(Notification:new{
                    text = T("Top edge to exit · Hold top-left → KO Reeder"),
                    timeout = 3,
                })
            end)
        end
    end)
    return true
end

function ArticleReader:openInNativeReader()
    local entry = self:_currentEntry()
    if not entry then return end
    ArticleReader.openEntryInNativeReader(entry, {
        cfg         = self.cfg,
        entries     = self.entries,
        index       = self.index,
        state       = self.state,
        resume_view = self.resume_view,
        on_update   = self.on_update,
        close_ui    = function()
            if self.on_close_all then
                self.on_close_all()
            else
                UIManager:close(self)
            end
        end,
    })
end

function ArticleReader:onClose()
    self:_finalizeCurrentProgress()
    self:_flushIfOnline()
    UIManager:close(self)
    return true
end

return ArticleReader

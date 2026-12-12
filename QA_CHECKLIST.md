# KO Reeder QA & UX Continuity Checklist

Run both `luajit tests/run_tests.lua` and real KOReader end-to-end verification before every release.

## A. Navigation Hierarchy & Return Continuity
- [ ] Home → Folder List → Article → Close (`✕`) returns 1 level to Folder List; Close again returns to Home (never drops to KOReader FileManager unexpectedly)
- [ ] Article → `☰ → Back to Folders` jumps directly to Folder Home and refreshes unread counts
- [ ] Article → Native Reader (`📖`) or **Default Native Reader** (`默认原生阅读: 开`) stays cleanly in `ReaderUI` with zero `ReaderUI instance mismatch` warnings
- [ ] Native Reader → QuickMenu `KO Reeder` restores the exact Folder/Feed & page context (`Config._resume_view`) without stacking duplicate windows (singleton stack via `nextTick`)
- [ ] Long-press Folder → Feeds in Folder → Single Feed → Back updates counts cleanly
- [ ] QuickMenu → `KO Reeder` works reliably after device wake over `simpleui` homescreen (`active_widgets`)

## B. Reading, Paging, Anti-Double-Turn & State Preservation
- [ ] Hardware page-turn keys (`PgFwd` / `PgBack`) work on Home, FeedList, and ArticleReader; `onKeyRepeat` is swallowed and 280 ms debounce prevents double-turns on Kindle Voyage WhisperTouch FSR
- [ ] Global KOReader `page_turns_disable_tap = true` is respected in `ScrollHtmlWidget` (thumb-edge brush cannot double-fire with bezel keys)
- [ ] At end of article (both Built-in Reader and Native Reader via `ReaderStatus:onEndOfBook` wrapper): 1st Next-Page press shows confirmation toast (`已到文末 · 再按一次进入下一篇`), 2nd press within 4 s advances to next article; normal non-KO-Reeder books are completely untouched
- [ ] Toggling Star (`☆`/`★`), changing `Aa` font size/line height/font/display mode on Page 2+ NEVER resets scroll back to Page 1
- [ ] TitleBar shows article title (auto-shrink/ellipsis; long titles also shown in full at top of Page 1) + `Feed · Author · Date` subtitle with no redundant page counter
- [ ] Exported native HTML articles that have a `.sdr` sidecar directory (highlights/notes) are NEVER deleted by `pruneExportedArticles`

## C. Bilingual & Executive Digest 4-Mode Switching
- [ ] Reading-page `Aa` dialog, Native Reader menu (`双语显示`), Dispatcher action (`KO Reeder: Toggle Bilingual`), and Settings all cycle `双语对照` → `仅看中文` → `仅看原文` → `提炼导读`
- [ ] Works on unmodified Miniflux HTML after `sanitizer.Sanitize` strips `class` / `data-*` attributes (`<aside>` digest extraction + interleaved EN/ZH paragraph detection)
- [ ] In `双语对照` / `仅看中文` / `仅看原文` modes, the `<aside>` digest block is cleanly hidden; in `提炼导读` mode, ONLY the digest card renders (and short articles without a digest automatically fall back to full body, never blank)

## D. Multi-Select Archive, 100% Read Tracking & Offline Sync
- [ ] FeedList unified `●/○` button: tap toggles Unread/All; long-press enters Multi-Select Mode (`☐/☑`, persists across page turns, `全选本页 / 归档 (N) / 取消`)
- [ ] 100% finished articles (single-page, reached last page, starred, or opened in Native Reader) queue `pending_read`; early-exit unstarred articles and batch-archived entries queue `pending_skip` (`X-KOReeder-Action: skip`, gracefully ignored by stock Miniflux)
- [ ] Offline reading, starring, archiving write only lightweight `cache_state.lua` (`< 2 KB`) and survive offline KOReader restart
- [ ] When already online, starring/closing/archiving silently flushes pending mutations to Miniflux immediately
- [ ] Incremental Sync (`🔄`): uses `/v1/feeds/counters` + `after_entry_id`, respects `globally_visible=true` (skips `Hide entries globally` feeds), removes 1,000-entry hard cap (default last 10 days unlimited), uses 100-entry GC-safe batches (no 512 MB Kindle OOM)

## E. Network Fallback & Image Guardrails
- [ ] Home LAN primary URL syncs fast; away-from-home remote/Funnel URL fails over from private LAN IP within 3 s and sticks via `API.last_active_url`
- [ ] Miniflux `http://localhost/proxy/...` and inactive host `/proxy/...` URLs are rewritten to `active_base_url`; `X-KOReeder-No-WebP: 1` header sent for WebP→JPEG proxy transcoding
- [ ] Sync image prefetch (up to 40 articles / 6 images each / 100 MB cap) enforces an 18 s wall-clock budget with per-article progress; opening an article enforces a 4.5 s wall-clock budget (zero Android ANR / Kindle freeze); `提炼导读` skips body image fetches
- [ ] Offline cached images render via `html_resource_directory`; uncached remote images omitted cleanly offline; `> 2 MB`, WebP/SVG/BMP, and HTML 403 payloads rejected

## F. Layout, i18n & Stability
- [ ] Settings header shows real total local cache (`bodies + index + images`), Clear Imgs button shows accurate `KB`/`M`, and 100% of UI strings have `zh` translations (enforced by `run_tests.lua`)
- [ ] Bottom SVG icon bar stays strictly pinned at bottom in empty (0 folders / 0 entries) and populated states
- [ ] `crash.log` contains zero `koreeder` `ERROR`, `WARN`, `mupdf (7)`, or Lua `traceback` entries

## Backlog (Optional Ideas)
- [ ] Optional setting `row_swipe_actions` (default off): swipe left on an article row to archive/skip, swipe right to toggle star (for hardware-key users who don't use horizontal swipe paging)


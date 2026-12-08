# KO Reeder QA & UX Continuity Checklist

Run both `luajit tests/run_tests.lua` and real KOReader end-to-end verification before every release.

## A. Navigation Hierarchy & Return Continuity
- [ ] Home → Folder List → Article → Close (`✕`) returns 1 level to Folder List; Close again returns to Home (never drops to KOReader FileManager unexpectedly)
- [ ] Article → `☰ → Back to Folders` jumps directly to Folder Home and refreshes unread counts
- [ ] Article → Native Reader (`📖`) stays cleanly in `ReaderUI` with zero `ReaderUI instance mismatch` warnings
- [ ] Native Reader → Close document (or QuickMenu `KO Reeder`) restores the exact Folder/Feed & page context (`Config._resume_view`)
- [ ] Long-press Folder → Feeds in Folder → Single Feed → Back updates counts cleanly

## B. Reading, Paging & State Preservation
- [ ] Multi-page article paging via side keys, screen tap, and vertical swipe updates scrollbar cleanly
- [ ] At bottom of 1-page or multi-page article, next-page input seamlessly advances to next article and marks read locally
- [ ] At top of article, prev-page input returns to previous article; boundary toast shown at first/last article
- [ ] Toggling Star (`☆`/`★`), changing `Aa` font size/line height/font, or toggling read state on Page 2+ NEVER resets scroll back to Page 1
- [ ] TitleBar shows article title (auto-shrink/ellipsis; long titles also shown in full at top of Page 1) + `Feed · Author · Date` subtitle with no redundant page counter

## C. Offline Queue & Multi-Device Sync (Kindle ↔ Miniflux ↔ iOS Reeder)
- [ ] Offline reading, starring, mark-read/unread, and mark-folder-read write only lightweight `cache_state.lua` (`< 2 KB`)
- [ ] Restarting KOReader offline preserves local read/star overrides and pending sync count
- [ ] When already online, starring or closing an article silently flushes pending read/star mutations to Miniflux immediately (no manual Sync required for status sync)
- [ ] Full Sync (🔄) flushes remaining pending queue and pulls fresh 14-day (configurable) unread + starred entries
- [ ] Miniflux `crawler = true` feeds show full text; one-off summary articles expand via `☰ → Fetch Full Text`

## D. Network Fallback & Image Guardrails
- [ ] Home LAN primary URL syncs in ~1s
- [ ] Away-from-home remote/Funnel URL fails over from private LAN IP within 3s and sticks via `API.last_active_url`
- [ ] Offline cached images render via `html_resource_directory`; uncached remote images omitted cleanly offline; `> 2 MB` and non-image 403/HTML payloads rejected

## E. Layout & Stability
- [ ] Bottom SVG icon bar stays strictly pinned at bottom in empty (0 folders / 0 entries) and populated states
- [ ] `crash.log` contains zero `koreeder` `ERROR`, `WARN`, or Lua `traceback` entries

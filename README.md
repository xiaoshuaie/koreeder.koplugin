# KO Reeder (`koreeder.koplugin`)

English | [简体中文](./README_ZH.md)

A minimalist, Reeder-inspired **Miniflux** RSS client plugin for **KOReader** (Kindle, Kobo, Android, PocketBook).

Designed specifically for e-ink devices: let your self-hosted **Miniflux** server handle feed polling, full-text extraction, and image proxying while **KO Reeder** gives you a fast, clean, offline-first reading experience that stays in 2-way sync with **iOS Reeder** (via Miniflux's Google Reader API).

---

## Features

- **Reeder-Style Folder Hierarchy**: Start from a clean Home screen with Smart Views (**Unread**, **Starred**, **All**) and Miniflux Folders/Categories (with **Hide Empty Folders** enabled by default). Tap a folder to read; long-press to browse individual feeds or mark the folder read.
- **Minimalist E-Ink List & `● / ○` Unread Filter**: Clean left-aligned titles (bold black = unread, muted gray = read), optional 1-line plain-text excerpt, and a 1-tap Reeder-style **`● / ○`** unread-only toggle in the bottom bar.
- **Time-Window Sync & 3-Tier E-Ink Storage**: Sync by time window (**7 / 14 / 30 / 90 days / All**, paginated up to 1,000 entries) backed by:
  - `cache_index.lua` — compact metadata index (fast startup even with 1,000 entries)
  - `bodies/<id>.html` — lazy-loaded per-article HTML bodies with automatic orphan cleanup
  - `cache_state.lua` — `< 2 KB` read/star overrides & offline pending sync queue for instant writes
- **2-Way Sync (Online Instant Flush + Offline Queue)**:
  - When Wi-Fi is already connected, starring or finishing an article silently pushes read/star state to Miniflux immediately (no need to tap Sync).
  - When offline, actions queue locally without waking Wi-Fi and automatically flush on your next Sync.
- **Seamless Paging & Hardware Keys**: Native support for hardware page-turn buttons (`RPgFwd`/`RPgBack`/`LPgFwd`/`LPgBack`, e.g. Kindle Voyage), screen tap, and swipe. Paging past the bottom of an article automatically advances to the next article and records read state locally.
- **Live Typography (`Aa`) & Real Custom Fonts**: Adjust font size (`14–36`), line height (`1.25–2.05`), or pick any `.ttf`/`.otf`/`.ttc` font installed in `/koreader/fonts/` (staged via `@font-face` into `html_resource_directory` for MuPDF compatibility on FAT32 Kindle & Android) — without losing your current reading page.
- **One-Tap Native KOReader Reader (`📖`)**: Export any long or foreign-language article (with cached local images) to a standalone `.html` and open it directly in KOReader's native crengine reader to use offline StarDict dictionaries, highlights, and AI plugins. Closing the article automatically restores your exact folder & page in KO Reeder.
- **Offline Image Cache**: Automatically prefetches images for recent unread articles (`2 MB` per-image cap, magic-byte validation, tracking-pixel filter, 7-day / `40 MB` LRU auto-pruning). Pairs cleanly with Miniflux `MEDIA_PROXY_MODE=all`.
- **Built-in i18n**: Automatically follows KOReader's UI language (**Auto / 中文 / English**), switchable live in Settings.

---

## Installation

1. Download the latest `koreeder.koplugin.zip` from [Releases](https://github.com/xiaoshuaie/koreeder.koplugin/releases) and extract the `koreeder.koplugin` folder into your KOReader plugins directory:
   - **Kindle**: `/mnt/us/koreader/plugins/koreeder.koplugin`
   - **Kobo**: `.adds/koreader/plugins/koreeder.koplugin`
   - **Android**: `/sdcard/koreader/plugins/koreeder.koplugin`
   - **PocketBook**: `applications/koreader/plugins/koreeder.koplugin`
2. Restart KOReader.
3. Open **Search → KO Reeder** — or bind **`KO Reeder (Miniflux)`** (`open_koreeder`) to a gesture / QuickMenu in **Gesture Manager**.
4. Enter your Miniflux server URL and username/password (or `X-Auth-Token` API key), then tap **Test & Save**.

---

## Configuration

Open **`☰ → Server`** (auto-opens on first launch):

| Field | Required | Description |
| :--- | :---: | :--- |
| **Server URL** | Yes | Your Miniflux address (e.g. `https://miniflux.example.com` or `http://192.168.1.10:8080`). |
| **Fallback URL** | Optional (*Advanced*) | Under **Advanced**; leave blank if you only use one URL. Optional secondary address (e.g. remote HTTPS when away from Home LAN). |
| **Username & Password** | Either | Miniflux account credentials (leave blank if using API Token). |
| **API Token** | Either | Miniflux `X-Auth-Token` (recommended; overrides username/password if set). |

All settings are saved locally on your device under `<koreader data dir>/koreeder/config.lua`.

---

## Miniflux Compatibility & Optional Server Enhancements

**KO Reeder is 100% compatible with standard, unmodified Miniflux v2 out of the box.** All core features (incremental sync, folders/feeds, offline reading, read/unread/star 2-way sync, full-text fetch, built-in & native KOReader reader, custom fonts, image cache, multi-select archive) work without any server-side modifications.

Optional server-side enhancements are detected and enabled gracefully when present:

| Feature | On Standard Miniflux (Default) | With Optional Server Enhancement |
| :--- | :--- | :--- |
| **Bilingual Reading** (`Bilingual` / `Chinese Only` / `Original Only`) | Articles render normally as single-language HTML; the mode toggle is harmless. | Pre-translated entries using `class="ko-en"` / `class="ko-zh"` automatically get e-ink bilingual styling and instant 3-mode switching in the reader. |
| **Archive / Early-Exit Skip** (multi-select archive or exiting an article before 100%) | Extra `X-KOReeder-Action: skip` header is safely ignored; entries are simply marked `read`. | A patched Miniflux server reading `X-KOReeder-Action: skip` can additionally tag skipped entries (e.g. `koreeder:skipped`) to distinguish true reads from skipped items. |
| **Mute Noisy Feeds** (`Hide entries globally`) | Built-in Miniflux v2 feature (`globally_visible=true`); feeds marked *Hide entries globally* are automatically excluded from sync. | — |
| **Image Proxy** (`MEDIA_PROXY_MODE=all`) | Works directly against origin image hosts. | Miniflux proxies images centrally, improving e-ink reliability against hotlink protection or blocked hosts. |

### Recommended Miniflux Setup

- **2-Way Sync with iOS Reeder**: In Reeder, add a **Reader (Self-hosted, Google Reader API)** account using your Miniflux root URL (e.g. `https://miniflux.example.com`, without `/greader.php`).
- **Full-Text Feeds**: Enable *Fetch original content* (`crawler = true`) in Miniflux for summary-only feeds; for one-off articles, use **`☰ → Fetch Full Text`** inside KO Reeder.
- **Image Proxy**: Set `MEDIA_PROXY_MODE=all` and `MEDIA_PROXY_RESOURCE_TYPES=image` in Miniflux so e-ink devices never hit blocked or hotlink-protected image hosts directly.

---

## Development & Testing

Run the zero-dependency LuaJIT test suite locally:

```bash
luajit tests/run_tests.lua
```

See [QA_CHECKLIST.md](./QA_CHECKLIST.md) for the end-to-end navigation, paging, offline sync, and layout verification checklist.

## License

[MIT](./LICENSE)

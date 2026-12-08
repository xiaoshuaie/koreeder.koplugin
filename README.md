# KO Reeder (`koreeder.koplugin`)

A minimalist, Reeder-inspired **Miniflux** RSS client plugin for **KOReader** (Kindle / Kobo / Android / PocketBook).

## Why KO Reeder?

Fetching dozens of RSS feeds directly on an older e-ink device (like a Kindle Voyage) is slow and fragile. **KO Reeder** pairs a lightweight self-hosted **Miniflux** backend with a clean, text-first KOReader UI:

- **1-Second Sync**: Pulls pre-fetched articles from Miniflux over a single JSON REST request.
- **2-Way Sync with iOS Reeder**: Share one Miniflux server with Reeder (Google Reader API) — read/unread and starred states stay in sync across iPhone, iPad, Android, and Kindle.
- **Offline-First + Pending Queue**: Read offline with Wi-Fi off; read/unread/star actions are queued locally and automatically flushed on the next sync.
- **Smart Wi-Fi Handling**: Uses KOReader's `NetworkMgr:runWhenOnline` so slow e-ink Wi-Fi chips never race ahead and fail.
- **Reeder-Style Folder Hierarchy**: Start from a clean Home screen with Smart Views (`Unread`, `Starred`, `All Cached`) and Miniflux Folders/Categories (with optional **Hide Empty Folders**); tap a folder to read, long-press to browse individual feeds or mark read.
- **Minimalist E-Ink Article List**: Strict left-aligned titles (bold black = unread, muted gray = read), optional 1-line summary excerpt, and hardware page-turn button support (`RPgFwd`/`RPgBack`/`LPgFwd`/`LPgBack`).
- **Quick Typography (`Aa`) & Native KOReader Reader**: Adjust font size, line height, and CJK font presets directly inside the article view, or tap **`Reader`** to export a clean standalone `.html` (with local cached images) and open it in KOReader's native crengine reader for full dictionary lookup, highlights, and AI plugins.
- **Offline Image Cache + LRU Cleanup**: Automatically prefetches images for recent unread articles into local disk cache (`2 MB` per-image cap, magic-byte validation, 7-day / `40 MB` auto-pruning) and renders via `ScrollHtmlWidget`'s `html_resource_directory` so images work smoothly offline. Works seamlessly with Miniflux `MEDIA_PROXY_MODE=all`.
- **On-Demand Full-Text**: Tap `Full` in the article reader to invoke Miniflux's server-side Readability extractor (`GET /v1/entries/:id/fetch-content`).
- **Primary + Fallback URL**: Configure your own server on-device — automatically tries your primary URL first (e.g. `http://192.168.1.10:8080`) and falls back to a remote/Tailscale URL (e.g. `http://100.x.y.z:8080`).

## Installation

1. Copy the `koreeder.koplugin` folder into your KOReader plugins directory:
   - **Kindle**: `/mnt/us/koreader/plugins/koreeder.koplugin`
   - **Android**: `/sdcard/koreader/plugins/koreeder.koplugin`
   - **Kobo**: `.adds/koreader/plugins/koreeder.koplugin`
2. Restart KOReader.
3. Open **Search → KO Reeder** (or bind `KO Reeder (Miniflux)` in **Gesture Manager / QuickMenu**).
4. Enter your Miniflux server URL and username/password (or API Token) and tap **Test & Save**.

## License

MIT

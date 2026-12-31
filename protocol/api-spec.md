# AiOS — Antigravity iPhone Control Protocol (v1)

All endpoints are served by `aios-daemon` on TCP port `8765` (default), reachable over:
- **Wi-Fi LAN** (auto-advertised via Bonjour/mDNS `_aios._tcp.`)
- **USB Lightning** (forwarded via Windows `usbmuxd` on `127.0.0.1:27015` -> device port `8765`)

## Authentication
- Unauthenticated endpoints: `GET /health`, `POST /pair`
- All `/api/v1/*` endpoints require header: `Authorization: Bearer <token>`
- Token is issued via `POST /pair` using a 6-digit one-time PIN displayed in `AiOS.app` (valid 5 minutes).

## Coordinate Spaces
- `logical` (default): iOS logical points (`0..screenWidth`, `0..screenHeight`, e.g. `390x844` on iPhone 14).
- `normalized`: `0..1000` normalized screen coordinates (`0` = top/left, `1000` = bottom/right).

## M1 Endpoints
| Method | Path | Description |
| :--- | :--- | :--- |
| `GET` | `/health` | Basic liveness, device name, version, paired state |
| `POST` | `/pair` | Exchange 6-digit `pin` + `clientName` for persistent Bearer `token` |
| `GET` | `/api/v1/status` | Full telemetry (screen size, scale, battery, lock state, foreground app, emergency stop) |
| `POST` | `/api/v1/emergency-stop` | Toggle emergency stop kill-switch (`{ "stopped": true\|false }`) |
| `GET` | `/api/v1/screenshot` | Capture screen JPEG + optional Vision OCR + optional SoM annotation overlay |
| `GET` | `/api/v1/stream` | Live MJPEG stream (`multipart/x-mixed-replace`) for Web Monitor |
| `POST` | `/api/v1/ocr` | Run on-device Vision OCR (`zh-Hans` + `en-US`) returning boxes & tap centers |
| `POST` | `/api/v1/tap` | Inject single touch (`x`, `y`, `coordSpace`, `durationMs`) |
| `POST` | `/api/v1/tap-text` | Run OCR, match text (`query`, `matchMode`, `index`), tap its center |
| `POST` | `/api/v1/swipe` | Inject smooth interpolated drag (`fromX`, `fromY`, `toX`, `toY`, `coordSpace`, `durationMs`) |
| `POST` | `/api/v1/type` | Inject UTF-8/Chinese text via Pasteboard + HID `Cmd+V` (`text`, `submit`, `clearFirst`) |
| `POST` | `/api/v1/key` | Inject hardware/keyboard key (`home`, `lock`, `volume_up`, `volume_down`, `enter`, `backspace`, `escape`, `tab`, `space`, `up`, `down`, `left`, `right`, `cmd_a`, `cmd_c`, `cmd_v`, `cmd_x`) |
| `GET` | `/api/v1/apps` | List installed apps (`?type=user\|system\|all`) |
| `POST` | `/api/v1/apps/open` | Launch app by `bundleId` or fuzzy `name` |
| `POST` | `/api/v1/apps/terminate` | Terminate app by `bundleId` |
| `GET` | `/api/v1/clipboard` | Read system clipboard string |
| `POST` | `/api/v1/clipboard` | Write system clipboard string (`{ "text": "..." }`) |
| `POST` | `/api/v1/wake` | Wake display if screen is locked/dimmed |
| `POST` | `/api/v1/notify` | Trigger lightweight local notification on iPhone (`{ "title", "body" }`) |
| `GET` | `/api/v1/actions` | Return recent daemon action ring buffer |

## M2 Endpoints (v0.2.0)
| Method | Path | Description |
| :--- | :--- | :--- |
| `GET` | `/api/v1/fs/list` | List directory entries (`?path=...&recursive=0&limit=500`) |
| `GET` | `/api/v1/fs/stat` | Stat file/directory metadata (`?path=...`) |
| `POST` | `/api/v1/fs/read` | Read UTF-8 or base64 file chunk (`path`, `encoding`, `offset`, `maxBytes`) |
| `POST` | `/api/v1/fs/write` | Write/append UTF-8 or base64 file (`path`, `content`, `encoding`, `append`, `createDirs`) |
| `POST` | `/api/v1/fs/delete` | Delete file or directory (`path`, system roots protected) |
| `POST` | `/api/v1/fs/move` | Move/rename file or directory (`from`, `to`, `overwrite`) |
| `POST` | `/api/v1/plist/read` | Decode XML or binary `.plist` into JSON (`path`) |
| `POST` | `/api/v1/sqlite/query` | Execute read-only SQLite `SELECT`/`PRAGMA` query (`path`, `sql`, `maxRows`) |
| `GET` | `/api/v1/photos` | List recent DCIM media newest-first (`?limit=30&mediaType=all\|image\|video`) |
| `POST` | `/api/v1/photos/pull` | Pull photo with optional resize & HEIC->JPEG conversion (`path`, `maxWidth`, `quality`) |
| `POST` | `/api/v1/photos/save` | Save base64 image to Photos Library (fallback `/var/mobile/Media/Downloads`) |
| `POST` | `/api/v1/open-url` | Open any URL/scheme via `LSApplicationWorkspace openSensitiveURL:withOptions:` |
| `POST` | `/api/v1/shortcut/run` | Trigger Apple Shortcut (`name`, `input`) |
| `GET` | `/api/v1/processes` | Enumerate running Darwin processes (`?filter=...&limit=250`) |
| `POST` | `/api/v1/update/install` | Open TrollStore install sheet via `apple-magnifier://install?url=...` |
| `POST` | `/api/v1/daemon/restart` | In-place restart `aios-daemon` from freshly upgraded `AiOS.app` bundle |

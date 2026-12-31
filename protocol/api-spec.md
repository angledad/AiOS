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

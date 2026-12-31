---
name: aios-controller
description: Best-practice workflow for controlling the user's iOS 16.3.1 TrollStore iPhone through the AiOS MCP server (screenshot + Vision OCR Set-of-Mark, tap, swipe, Chinese text input, app launch, unsandboxed files/Plist/SQLite/Photos, Shortcuts, TrollStore self-update, and tiered guardrails).
---

# AiOS iPhone Control Workflow

Use this workflow whenever driving the user's iPhone via the `aios` MCP tools.

## 1. Preflight Check
1. Call `iphone_status` first to verify connectivity (`wifi` or `usb`), version, `emergencyStopped`, and `locked`.
2. **Locked-screen capabilities**: Read-only data and system tools (`iphone_fs_list`, `iphone_fs_read`, `iphone_fs_pull`, `iphone_plist_read`, `iphone_sqlite_query`, `iphone_photos_list`, `iphone_photos_pull`, `iphone_processes`, `iphone_status`) work silently **even while the screen is locked**.
3. If `locked: true` and the task requires **UI interaction**:
   - Call `iphone_wake` and politely ask the user to unlock their iPhone with Face ID / passcode (never ask for or store the passcode).
   - Wait until unlocked before issuing UI taps/swipes.

## 2. Perceive → Act → Verify Loop (Local Flow & Native UI Tree First!)
1. **Batch predictable multi-step UI sequences with `iphone_run_flow`** — executes `open_app` → `wait_tap_ax` (80ms condition polling) → `assert_ax` (safety check) → `type` → `ui_tree` locally on the iPhone in **one single round-trip** (5–10× faster than step-by-step cloud loops!).
2. For single-step inspection or unfamiliar screens, call **`iphone_ui_tree`** (~50–200ms, zero screenshot tokens) and act with **`iphone_ax_action`** by `ref` or `query` (pass `useHid: true` if real `UITouch` injection is preferred over AX press).
3. For custom-drawn UIs with sparse accessibility nodes (games, canvas mini-programs, image galleries), fall back to `iphone_ocr` / `iphone_tap_text` or `iphone_screenshot(annotated: true, ocr: true)` + `iphone_tap`.
4. Always use `assert_ax` before irreversible actions inside a flow (e.g., verify chat header matches recipient before sending a message).
5. Use `iphone_ax_config(enabled: false)` whenever the user wants to disable iOS Accessibility Automation flags temporarily (e.g., before gaming).

## 3. Files, Data, Photos & Shortcuts (M2)
- Use `iphone_fs_list` / `iphone_fs_read` / `iphone_fs_pull` to browse or pull any file to Windows (e.g., `/var/mobile/Media/...`).
- Use `iphone_plist_read` for XML/binary `.plist` files and `iphone_sqlite_query` for read-only `SELECT`/`PRAGMA` queries.
- Use `iphone_photos_list` + `iphone_photos_pull` to inspect or export camera roll photos (HEIC is automatically converted to JPEG).
- Use `iphone_open_url` or `iphone_run_shortcut` to trigger deep links and Apple Shortcuts directly without manual UI navigation.

## 4. Self-Updating AiOS via TrollStore
1. Build or download the newest `AiOS.tipa` to `ios/build/AiOS.tipa`.
2. Call `iphone_update_app` — it briefly serves `AiOS.tipa` over a one-time LAN URL and triggers TrollStore's install sheet (`apple-magnifier://install?url=...`).
3. Screenshot TrollStore, tap **Install** (or confirm with the user), wait ~3 seconds, then call `iphone_restart_daemon` and verify the new version via `iphone_status`.

## 5. Guardrails & Human-in-the-Loop Safety
- Destructive file operations (`fs_write`, `fs_delete`, `fs_move`, `fs_push`), app termination, payment/banking apps, and high-risk keywords (付款/转账/删除) pause for confirmation in Web Monitor (`http://127.0.0.1:18765`).
- Never attempt to work around `emergencyStopped` or guardrail blocks.

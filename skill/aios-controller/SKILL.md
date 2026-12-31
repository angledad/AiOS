---
name: aios-controller
description: Best-practice workflow for controlling the user's iOS 16.3.1 TrollStore iPhone through the AiOS MCP server (screenshot + Vision OCR Set-of-Mark, tap, swipe, Chinese text input, app launch, and tiered guardrails).
---

# AiOS iPhone Control Workflow

Use this workflow whenever driving the user's iPhone via the `aios` MCP tools.

## 1. Preflight Check
1. Call `iphone_status` first to verify connectivity (`wifi` or `usb`), check `emergencyStopped`, and check `locked`.
2. If `locked: true` and the task requires UI interaction:
   - Call `iphone_wake` and politely ask the user to unlock their iPhone with Face ID / passcode (never ask for or store the passcode).
   - Wait until the user confirms unlocked before issuing UI taps/swipes.
3. If not paired yet, ask the user to open **AiOS** on their iPhone, tap **生成 6 位配对码**, and pass the PIN to `iphone_pair`.

## 2. Perceive → Act → Verify Loop
1. Always call `iphone_screenshot(annotated: true, ocr: true)` before acting on an unknown screen.
2. **Prefer `iphone_tap_text`** whenever the target is a text button or menu label — it uses Apple's on-device Vision OCR for pixel-accurate center tapping.
3. For icons or unlabeled elements, inspect the annotated screenshot and use `iphone_tap` with logical coordinates (or `coordSpace: "normalized"` on `0..1000`).
4. For Chinese or mixed-language text entry:
   - First tap the text input field to focus it.
   - Then call `iphone_type_text(text: "...", submit: true/false)`.
5. After every significant action (opening an app, submitting a search, tapping a button), take a fresh `iphone_screenshot` to confirm the screen actually transitioned as expected before proceeding.

## 3. Guardrails & Human-in-the-Loop Safety
- If an action triggers guardrail approval (payment/banking apps, high-risk buttons such as 付款/转账/删除, or app termination), tell the user clearly why it paused and remind them they can approve or reject in the local Web Monitor (`http://127.0.0.1:18765`).
- Never attempt to work around `emergencyStopped` or guardrail blocks.
- When finished with a multi-step task, report a concise summary of what happened on the device.

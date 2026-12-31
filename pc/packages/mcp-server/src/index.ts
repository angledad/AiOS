#!/usr/bin/env node
import path from "node:path";
import { fileURLToPath } from "node:url";
import { AiOSBridge, serveLocalTipaEphemerally } from "@aios/bridge-core";
import { WebMonitorServer } from "@aios/web-monitor";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DEFAULT_TIPA_PATH = path.resolve(__dirname, "../../../../ios/build/AiOS.tipa");

const bridge = new AiOSBridge();
bridge.startBackgroundDiscovery();

let monitorUrl: string | null = null;
let monitorServer: WebMonitorServer | null = null;

if (process.env.AIOS_DISABLE_WEB !== "1") {
  monitorServer = new WebMonitorServer(bridge);
  try {
    monitorUrl = await monitorServer.start();
    console.error(`[AiOS] Web Monitor listening at ${monitorUrl}`);
  } catch (err) {
    console.error(
      `[AiOS] Web Monitor port busy or unavailable (${err instanceof Error ? err.message : String(err)}); continuing MCP only.`,
    );
  }
}

const server = new McpServer({
  name: "aios-iphone-controller",
  version: "0.4.0",
});

function jsonText(obj: unknown) {
  return {
    content: [{ type: "text" as const, text: JSON.stringify(obj, null, 2) }],
  };
}

function errorResult(err: unknown) {
  const msg = err instanceof Error ? err.message : String(err);
  return {
    isError: true,
    content: [{ type: "text" as const, text: `Error: ${msg}` }],
  };
}

server.tool(
  "iphone_discover",
  "Discover reachable AiOS iPhones over LAN Wi-Fi (Bonjour/mDNS) and USB (Apple Mobile Device Service usbmuxd).",
  {},
  async () => {
    try {
      const devices = await bridge.discoverDevices();
      return jsonText({ devices, webMonitorUrl: monitorUrl });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_pair",
  "Pair this PC with the AiOS iPhone app using the 6-digit PIN displayed on the iPhone.",
  {
    pin: z.string().regex(/^\d{6}$/, "Must be a 6-digit pairing PIN"),
    host: z.string().optional().describe("Optional iPhone LAN IP address; omit to auto-discover over Wi-Fi or USB"),
    port: z.number().int().min(1024).max(65535).optional().describe("Daemon port (default 8765)"),
  },
  async ({ pin, host, port }) => {
    try {
      const res = await bridge.pair(pin, host, port);
      return jsonText({ ok: true, status: res.status, webMonitorUrl: monitorUrl });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_status",
  "Get live iPhone telemetry including transport (Wi-Fi/USB), screen size, battery, lock state, foreground app, and guardrail/emergency-stop status.",
  {},
  async () => {
    try {
      const status = await bridge.getStatus();
      return jsonText({ ...status, webMonitorUrl: monitorUrl });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_screenshot",
  "Capture the iPhone screen as a JPEG image and run on-device Apple Vision OCR (Chinese + English) with Set-of-Mark numbered bounding boxes.",
  {
    annotated: z.boolean().optional().default(true).describe("Overlay Set-of-Mark numbered OCR boxes on the image"),
    ocr: z.boolean().optional().default(true).describe("Return structured OCR text elements with exact tap centers"),
    scale: z.number().min(0.2).max(1.0).optional().default(0.5).describe("Image scale factor (default 0.5)"),
    quality: z.number().min(20).max(100).optional().default(75).describe("JPEG quality 20..100"),
  },
  async ({ annotated, ocr, scale, quality }) => {
    try {
      const res = await bridge.screenshot({ annotated, ocr, scale, quality, source: "mcp" });
      return {
        content: [
          {
            type: "image" as const,
            data: res.imageBase64,
            mimeType: "image/jpeg",
          },
          {
            type: "text" as const,
            text: JSON.stringify(
              {
                logicalWidth: res.logicalWidth,
                logicalHeight: res.logicalHeight,
                foregroundApp: res.foregroundApp || "SpringBoard",
                locked: res.locked,
                ocrCount: res.ocr.length,
                ocrError: res.ocrError,
                ocr: res.ocr,
              },
              null,
              2,
            ),
          },
        ],
      };
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_ocr",
  "Run fast on-device Vision OCR without returning an image, useful for verifying text or finding exact tap coordinates.",
  {
    accurate: z.boolean().optional().default(true),
  },
  async ({ accurate }) => {
    try {
      const res = await bridge.ocr(accurate, "mcp");
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_tap",
  "Tap at screen coordinates on the iPhone. Supports iOS logical points (default) or 0..1000 normalized coordinates.",
  {
    x: z.number().describe("X coordinate"),
    y: z.number().describe("Y coordinate"),
    coordSpace: z.enum(["logical", "normalized"]).optional().default("logical"),
    durationMs: z.number().int().min(30).max(5000).optional().default(55),
  },
  async ({ x, y, coordSpace, durationMs }) => {
    try {
      const res = await bridge.tap({ x, y, coordSpace, durationMs, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_tap_text",
  "Find visible text on the iPhone screen via on-device Vision OCR and tap its exact center. Preferred over raw coordinates for text buttons.",
  {
    query: z.string().min(1).describe("Chinese or English text to find and tap"),
    matchMode: z.enum(["contains", "exact"]).optional().default("contains"),
    index: z.number().int().min(0).optional().default(0).describe("0-based match index when multiple matches exist"),
  },
  async ({ query, matchMode, index }) => {
    try {
      const res = await bridge.tapText({ query, matchMode, index, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_long_press",
  "Long-press a coordinate on the iPhone screen (default 800ms).",
  {
    x: z.number(),
    y: z.number(),
    coordSpace: z.enum(["logical", "normalized"]).optional().default("logical"),
    durationMs: z.number().int().min(300).max(5000).optional().default(800),
  },
  async ({ x, y, coordSpace, durationMs }) => {
    try {
      const res = await bridge.tap({ x, y, coordSpace, durationMs, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_swipe",
  "Perform a smooth swipe/scroll gesture. Either specify a convenience direction (up/down/left/right) or explicit start/end coordinates.",
  {
    direction: z
      .enum(["up", "down", "left", "right"])
      .optional()
      .describe("Convenience swipe direction: 'up' scrolls content down, 'down' scrolls up/pulls refresh"),
    fromX: z.number().optional(),
    fromY: z.number().optional(),
    toX: z.number().optional(),
    toY: z.number().optional(),
    coordSpace: z.enum(["logical", "normalized"]).optional().default("normalized"),
    durationMs: z.number().int().min(80).max(4000).optional().default(320),
  },
  async ({ direction, fromX, fromY, toX, toY, coordSpace, durationMs }) => {
    try {
      let coords = { fromX, fromY, toX, toY, space: coordSpace };
      if (direction) {
        coords.space = "normalized";
        if (direction === "up") coords = { fromX: 500, fromY: 760, toX: 500, toY: 260, space: "normalized" };
        else if (direction === "down") coords = { fromX: 500, fromY: 260, toX: 500, toY: 760, space: "normalized" };
        else if (direction === "left") coords = { fromX: 820, fromY: 500, toX: 180, toY: 500, space: "normalized" };
        else if (direction === "right") coords = { fromX: 180, fromY: 500, toX: 820, toY: 500, space: "normalized" };
      }
      if (
        coords.fromX === undefined ||
        coords.fromY === undefined ||
        coords.toX === undefined ||
        coords.toY === undefined
      ) {
        throw new Error("Provide either 'direction' or all of fromX, fromY, toX, toY.");
      }
      const res = await bridge.swipe({
        fromX: coords.fromX,
        fromY: coords.fromY,
        toX: coords.toX,
        toY: coords.toY,
        coordSpace: coords.space,
        durationMs,
        source: "mcp",
      });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_type_text",
  "Input Chinese, English, or emoji text into the currently focused iOS text field (uses pasteboard + HID Cmd+V and restores prior clipboard).",
  {
    text: z.string().describe("UTF-8 text to input"),
    submit: z.boolean().optional().default(false).describe("Press Enter/Search after pasting"),
    clearFirst: z.boolean().optional().default(false).describe("Select all and delete existing text before pasting"),
  },
  async ({ text, submit, clearFirst }) => {
    try {
      const res = await bridge.typeText({ text, submit, clearFirst, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_press_key",
  "Press a hardware button or keyboard key on the iPhone.",
  {
    key: z.enum([
      "home",
      "lock",
      "volume_up",
      "volume_down",
      "app_switcher",
      "enter",
      "backspace",
      "escape",
      "tab",
      "space",
      "up",
      "down",
      "left",
      "right",
      "cmd_a",
      "cmd_c",
      "cmd_v",
      "cmd_x",
    ]),
  },
  async ({ key }) => {
    try {
      const res = await bridge.pressKey(key, "mcp");
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_list_apps",
  "List applications installed on the iPhone.",
  {
    type: z.enum(["user", "system", "all"]).optional().default("user"),
    search: z.string().optional().describe("Optional filter substring matching app name or bundleId"),
  },
  async ({ type, search }) => {
    try {
      let apps = await bridge.listApps(type);
      if (search) {
        const q = search.toLowerCase();
        apps = apps.filter(
          (a) => a.name.toLowerCase().includes(q) || a.bundleId.toLowerCase().includes(q),
        );
      }
      return jsonText({ count: apps.length, apps });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_open_app",
  "Launch an iPhone app by bundleId (e.g. com.tencent.xin) or localized display name (e.g. 微信, 设置).",
  {
    bundleId: z.string().optional(),
    name: z.string().optional(),
  },
  async ({ bundleId, name }) => {
    try {
      if (!bundleId && !name) {
        throw new Error("Provide either bundleId or name.");
      }
      const res = await bridge.openApp({ bundleId, name, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_terminate_app",
  "Force-terminate a running iPhone app by bundleId (subject to guardrail confirmation).",
  {
    bundleId: z.string().min(1),
  },
  async ({ bundleId }) => {
    try {
      const res = await bridge.terminateApp(bundleId, "mcp");
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_clipboard",
  "Read or write the iPhone system clipboard.",
  {
    action: z.enum(["get", "set"]),
    text: z.string().optional().describe("Required when action is 'set'"),
  },
  async ({ action, text }) => {
    try {
      if (action === "get") {
        const current = await bridge.getClipboard();
        return jsonText({ ok: true, text: current });
      }
      await bridge.setClipboard(text ?? "", "mcp");
      return jsonText({ ok: true });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_wake",
  "Wake the iPhone display if sleeping. If passcode-locked, prompt the user to unlock via Face ID or passcode.",
  {},
  async () => {
    try {
      await bridge.wake("mcp");
      const status = await bridge.getStatus();
      return jsonText({ ok: true, locked: status.locked, passcodeEnabled: status.passcodeEnabled });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_emergency_stop",
  "Activate or clear the AiOS emergency stop kill-switch.",
  {
    stopped: z.boolean(),
  },
  async ({ stopped }) => {
    try {
      await bridge.setEmergencyStop(stopped, "mcp");
      return jsonText({ ok: true, emergencyStopped: stopped });
    } catch (err) {
      return errorResult(err);
    }
  },
);

// --- M2 Unsandboxed Filesystem, Data, Photos, System & TrollStore Self-Update Tools ---

server.tool(
  "iphone_fs_list",
  "List files and directories anywhere on the iPhone filesystem (works silently even when screen is locked).",
  {
    path: z.string().optional().default("/var/mobile"),
    recursive: z.boolean().optional().default(false),
    limit: z.number().int().min(1).max(2000).optional().default(200),
  },
  async ({ path: remotePath, recursive, limit }) => {
    try {
      const res = await bridge.fsList({ path: remotePath, recursive, limit });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_fs_read",
  "Read a file on the iPhone as UTF-8 text or base64 (works silently even when locked).",
  {
    path: z.string().min(1),
    encoding: z.enum(["utf8", "base64"]).optional().default("utf8"),
    offset: z.number().int().min(0).optional().default(0),
    maxBytes: z.number().int().min(1).max(16 * 1024 * 1024).optional().default(256 * 1024),
  },
  async ({ path: remotePath, encoding, offset, maxBytes }) => {
    try {
      const res = await bridge.fsRead({ path: remotePath, encoding, offset, maxBytes });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_fs_write",
  "Write or append text/base64 content to a file on the iPhone (subject to guardrail confirmation).",
  {
    path: z.string().min(1),
    content: z.string(),
    encoding: z.enum(["utf8", "base64"]).optional().default("utf8"),
    append: z.boolean().optional().default(false),
    createDirs: z.boolean().optional().default(true),
  },
  async ({ path: remotePath, content, encoding, append, createDirs }) => {
    try {
      const res = await bridge.fsWrite({ path: remotePath, content, encoding, append, createDirs, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_fs_delete",
  "Delete a file or directory on the iPhone (subject to guardrail confirmation; critical system roots are always protected).",
  {
    path: z.string().min(1),
  },
  async ({ path: remotePath }) => {
    try {
      const res = await bridge.fsDelete(remotePath, "mcp");
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_fs_move",
  "Move or rename a file/directory on the iPhone (subject to guardrail confirmation).",
  {
    from: z.string().min(1),
    to: z.string().min(1),
    overwrite: z.boolean().optional().default(false),
  },
  async ({ from, to, overwrite }) => {
    try {
      const res = await bridge.fsMove({ from, to, overwrite, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_fs_pull",
  "Download any file from the iPhone to a local Windows path (supports chunked transfer for large files).",
  {
    remotePath: z.string().min(1),
    localPath: z.string().min(1),
  },
  async ({ remotePath, localPath }) => {
    try {
      const res = await bridge.fsPull(remotePath, localPath);
      return jsonText({ ok: true, ...res });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_fs_push",
  "Upload a local Windows file to the iPhone (subject to guardrail confirmation).",
  {
    localPath: z.string().min(1),
    remotePath: z.string().min(1),
  },
  async ({ localPath, remotePath }) => {
    try {
      const res = await bridge.fsPush(localPath, remotePath, "mcp");
      return jsonText({ ok: true, ...res });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_plist_read",
  "Parse an XML or binary iOS .plist file into JSON.",
  {
    path: z.string().min(1),
  },
  async ({ path: remotePath }) => {
    try {
      const res = await bridge.plistRead(remotePath);
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_sqlite_query",
  "Run a read-only SQLite SELECT/PRAGMA query against any accessible .sqlite/.db file on the iPhone.",
  {
    path: z.string().min(1),
    sql: z.string().min(1),
    maxRows: z.number().int().min(1).max(1000).optional().default(200),
  },
  async ({ path: remotePath, sql, maxRows }) => {
    try {
      const res = await bridge.sqliteQuery({ path: remotePath, sql, maxRows });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_photos_list",
  "List recent camera roll photos/videos directly from iPhone DCIM (newest first; works even while locked).",
  {
    limit: z.number().int().min(1).max(200).optional().default(20),
    mediaType: z.enum(["all", "image", "video"]).optional().default("all"),
  },
  async ({ limit, mediaType }) => {
    try {
      const res = await bridge.photosList(limit, mediaType);
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_photos_pull",
  "Fetch a photo from the iPhone (auto-converting HEIC to JPEG) for inline viewing and/or saving to Windows.",
  {
    path: z.string().min(1).describe("Full iPhone path returned by iphone_photos_list"),
    maxWidth: z.number().int().min(200).max(4096).optional().default(1280),
    quality: z.number().min(0.2).max(1.0).optional().default(0.85),
    saveToLocalPath: z.string().optional().describe("Optional Windows path to save the pulled image"),
    returnImage: z.boolean().optional().default(true).describe("Include the image inline in tool output"),
  },
  async ({ path: remotePath, maxWidth, quality, saveToLocalPath, returnImage }) => {
    try {
      const res = await bridge.photosPull({
        path: remotePath,
        maxWidth,
        quality,
        convertToJpg: true,
        saveToLocalPath,
      });
      const content: Array<
        | { type: "text"; text: string }
        | { type: "image"; data: string; mimeType: string }
      > = [];
      if (returnImage && res.mimeType.startsWith("image/")) {
        content.push({ type: "image", data: res.dataBase64, mimeType: res.mimeType });
      }
      content.push({
        type: "text",
        text: JSON.stringify(
          {
            ok: true,
            path: res.path,
            mimeType: res.mimeType,
            width: res.width,
            height: res.height,
            size: res.size,
            savedLocalPath: res.savedLocalPath,
          },
          null,
          2,
        ),
      });
      return { content };
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_photos_save",
  "Send a local Windows image file to the iPhone Photos library (falls back to /var/mobile/Media/Downloads if Photos permission is unavailable).",
  {
    localPath: z.string().min(1),
    filename: z.string().optional(),
  },
  async ({ localPath, filename }) => {
    try {
      const res = await bridge.photosSave({ localPath, filename, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_open_url",
  "Open any URL or iOS URL scheme (https://, shortcuts://, weixin://, prefs:root=..., apple-magnifier://) via LaunchServices.",
  {
    url: z.string().min(1),
  },
  async ({ url }) => {
    try {
      const res = await bridge.openUrl(url, "mcp");
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_run_shortcut",
  "Trigger an Apple Shortcut on the iPhone by name with optional text input.",
  {
    name: z.string().min(1),
    input: z.string().optional(),
  },
  async ({ name, input }) => {
    try {
      const res = await bridge.runShortcut(name, input, "mcp");
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_processes",
  "List running iOS processes via Darwin sysctl.",
  {
    filter: z.string().optional().describe("Optional substring filter on process name"),
    limit: z.number().int().min(1).max(1000).optional().default(150),
  },
  async ({ filter, limit }) => {
    try {
      const processes = await bridge.listProcesses(filter, limit);
      return jsonText({ count: processes.length, processes });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_update_app",
  "Serve a local AiOS.tipa briefly over LAN and trigger TrollStore's native install/upgrade sheet (apple-magnifier://install?url=...) on the iPhone.",
  {
    tipaPath: z.string().optional().describe("Path to local .tipa file (defaults to ios/build/AiOS.tipa)"),
    ttlSeconds: z.number().int().min(30).max(600).optional().default(180),
  },
  async ({ tipaPath, ttlSeconds }) => {
    try {
      const pkgPath = tipaPath || DEFAULT_TIPA_PATH;
      const cfg = bridge.getConfig();
      const srv = await serveLocalTipaEphemerally(pkgPath, {
        targetIphoneHost: cfg.host,
        ttlMs: ttlSeconds * 1000,
      });
      await bridge.triggerTrollStoreInstall(srv.downloadUrl);
      return jsonText({
        ok: true,
        downloadUrl: srv.downloadUrl,
        filePath: srv.filePath,
        fileSize: srv.fileSize,
        note: "TrollStore install sheet triggered on iPhone. After installation completes, call iphone_restart_daemon to activate the new daemon binary.",
      });
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_restart_daemon",
  "Restart aios-daemon in-place on the iPhone to pick up a freshly installed AiOS.tipa upgrade without losing pairing.",
  {},
  async () => {
    try {
      const res = await bridge.restartDaemon();
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

// --- M3 Native iOS Accessibility UI Tree (AXRuntime) Tools ---

server.tool(
  "iphone_ui_tree",
  "Read the live native iOS UI Accessibility Tree (like a browser DOM) directly from the foreground app via AXRuntime — zero screenshot required! Returns semantic roles (button/switch/textfield/search/header/link), icon labels, toggle states, values, and short refs (e1, e2, ...) for iphone_ax_action.",
  {
    onlyInteractive: z
      .boolean()
      .optional()
      .default(false)
      .describe("Return only clickable/editable/adjustable interactive controls"),
    query: z.string().optional().describe("Optional filter substring matching label, value, identifier, or role"),
    maxNodes: z.number().int().min(10).max(300).optional().default(120),
  },
  async ({ onlyInteractive, query, maxNodes }) => {
    try {
      const res = await bridge.getUiTree({ onlyInteractive, query, maxNodes });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_ax_action",
  "Perform a semantic UI action directly on an element from iphone_ui_tree by its ref (e.g. 'e5') or by label/identifier query — no coordinates or screenshots needed.",
  {
    action: z
      .enum(["press", "long_press", "type", "scroll_to_visible", "increment", "decrement"])
      .default("press"),
    ref: z.string().optional().describe("Element handle from the latest iphone_ui_tree (e.g. 'e4')"),
    query: z.string().optional().describe("Alternatively match an element directly by label or accessibilityIdentifier"),
    text: z.string().optional().describe("Text to input when action is 'type'"),
    submit: z.boolean().optional().default(false).describe("Press Enter/Search after typing"),
    useHid: z
      .boolean()
      .optional()
      .default(false)
      .describe("When true, inject a real HID touch at the element's center instead of AX semantic press"),
  },
  async ({ action, ref, query, text, submit, useHid }) => {
    try {
      if (!ref && !query) {
        throw new Error("Provide either 'ref' (from iphone_ui_tree) or 'query'.");
      }
      const res = await bridge.axAction({ action, ref, query, text, submit, useHid, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_ax_at",
  "Inspect the native iOS accessibility element located at a specific logical screen coordinate.",
  {
    x: z.number(),
    y: z.number(),
  },
  async ({ x, y }) => {
    try {
      const res = await bridge.getAxElementAt(x, y);
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "iphone_ax_config",
  "Enable or disable iOS Accessibility/Automation IPC flags on-demand (e.g., disable before playing anti-cheat games or using sensitive apps).",
  {
    enabled: z.boolean(),
  },
  async ({ enabled }) => {
    try {
      const res = await bridge.setAxEnabled(enabled);
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

const flowStepSchema = z.object({
  op: z.enum([
    "open_app",
    "open_url",
    "wait_ax",
    "assert_ax",
    "wait_tap_ax",
    "tap",
    "tap_text",
    "swipe",
    "type",
    "key",
    "sleep",
    "ui_tree",
  ]),
  bundleId: z.string().optional(),
  name: z.string().optional(),
  url: z.string().optional(),
  query: z.string().optional(),
  role: z.string().optional(),
  matchMode: z.enum(["contains", "exact"]).optional(),
  index: z.number().int().min(0).optional(),
  maxY: z.number().optional(),
  timeoutMs: z.number().int().min(100).max(15000).optional(),
  pollMs: z.number().int().min(50).max(500).optional(),
  useHid: z.boolean().optional(),
  x: z.number().optional(),
  y: z.number().optional(),
  coordSpace: z.enum(["logical", "normalized"]).optional(),
  durationMs: z.number().int().min(30).max(5000).optional(),
  direction: z.enum(["up", "down", "left", "right"]).optional(),
  fromX: z.number().optional(),
  fromY: z.number().optional(),
  toX: z.number().optional(),
  toY: z.number().optional(),
  text: z.string().optional(),
  submit: z.boolean().optional(),
  clearFirst: z.boolean().optional(),
  key: z.string().optional(),
  ms: z.number().int().min(10).max(10000).optional(),
  maxNodes: z.number().int().min(10).max(300).optional(),
  onlyInteractive: z.boolean().optional(),
  delayAfterMs: z.number().int().min(0).max(5000).optional(),
});

server.tool(
  "iphone_run_flow",
  "Execute a multi-step UI automation pipeline locally on the iPhone in ONE single fast call with 80ms condition polling (wait_tap_ax, assert_ax, open_app, type, swipe, tap). 5-10x faster than step-by-step cloud round-trips.",
  {
    steps: z.array(flowStepSchema).min(1).max(30),
    returnFinalTree: z.boolean().optional().default(true).describe("Include final AXRuntime UI tree snapshot in response"),
    stopOnError: z.boolean().optional().default(true),
  },
  async ({ steps, returnFinalTree, stopOnError }) => {
    try {
      const res = await bridge.runFlow({ steps, returnFinalTree, stopOnError, source: "mcp" });
      return jsonText(res);
    } catch (err) {
      return errorResult(err);
    }
  },
);

async function shutdown() {
  await monitorServer?.stop();
  await bridge.shutdown();
  process.exit(0);
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);

const transport = new StdioServerTransport();
await server.connect(transport);
console.error("[AiOS] MCP server connected via stdio.");

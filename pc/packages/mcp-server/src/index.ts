#!/usr/bin/env node
import { AiOSBridge } from "@aios/bridge-core";
import { WebMonitorServer } from "@aios/web-monitor";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";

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
  version: "0.1.0",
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

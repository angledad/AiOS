import http from "node:http";
import { Readable } from "node:stream";
import type { AiOSBridge } from "@aios/bridge-core";
import { WebSocketServer, type WebSocket } from "ws";
import { WEB_MONITOR_HTML } from "./ui.js";

export class WebMonitorServer {
  private readonly bridge: AiOSBridge;
  private readonly host: string;
  private readonly port: number;
  private server: http.Server | null = null;
  private wss: WebSocketServer | null = null;
  private clients = new Set<WebSocket>();

  constructor(bridge: AiOSBridge, options?: { host?: string; port?: number }) {
    this.bridge = bridge;
    this.host = options?.host || "127.0.0.1";
    this.port = options?.port || Number(process.env.AIOS_WEB_PORT) || 18765;

    this.bridge.on("action", (entry) => this.broadcast({ type: "action", data: entry }));
    this.bridge.on("status", (st) => this.broadcast({ type: "status", data: st }));
    this.bridge.on("approvalRequested", (req) => this.broadcast({ type: "approvalRequested", data: req }));
    this.bridge.on("approvalUpdated", (req) => this.broadcast({ type: "approvalUpdated", data: req }));
    this.bridge.on("emergencyStop", (stopped) => this.broadcast({ type: "emergencyStop", data: stopped }));
  }

  get url(): string {
    return `http://${this.host}:${this.port}`;
  }

  private broadcast(payload: unknown): void {
    const raw = JSON.stringify(payload);
    for (const ws of this.clients) {
      if (ws.readyState === ws.OPEN) {
        ws.send(raw);
      }
    }
  }

  private readJsonBody(req: http.IncomingMessage): Promise<Record<string, unknown>> {
    return new Promise((resolve) => {
      const chunks: Buffer[] = [];
      req.on("data", (c: Buffer) => chunks.push(c));
      req.on("end", () => {
        try {
          const text = Buffer.concat(chunks).toString("utf-8");
          resolve(text ? (JSON.parse(text) as Record<string, unknown>) : {});
        } catch {
          resolve({});
        }
      });
    });
  }

  private sendJson(res: http.ServerResponse, statusCode: number, data: unknown): void {
    res.statusCode = statusCode;
    res.setHeader("Content-Type", "application/json; charset=utf-8");
    res.end(JSON.stringify(data));
  }

  async start(): Promise<string> {
    if (this.server) return this.url;

    const srv = http.createServer(async (req, res) => {
      try {
        const parsedUrl = new URL(req.url || "/", `http://${this.host}:${this.port}`);
        const pathname = parsedUrl.pathname;
        const method = req.method || "GET";

        if (method === "GET" && pathname === "/") {
          res.statusCode = 200;
          res.setHeader("Content-Type", "text/html; charset=utf-8");
          res.end(WEB_MONITOR_HTML);
          return;
        }

        if (method === "GET" && pathname === "/api/state") {
          let status = null;
          try {
            status = await this.bridge.getStatus();
          } catch {
            // Device might not be paired or online yet.
          }
          const cfg = this.bridge.getConfig();
          this.sendJson(res, 200, {
            status,
            config: {
              host: cfg.host,
              port: cfg.port,
              paired: Boolean(cfg.token),
              guardrailsEnabled: cfg.guardrailsEnabled,
              preferTransport: cfg.preferTransport,
            },
            emergencyStopped: this.bridge.guardrails.isEmergencyStopped(),
            pendingApprovals: this.bridge.guardrails.getPendingApprovals(),
            logs: this.bridge.getActionLogs(),
          });
          return;
        }

        if (method === "GET" && pathname === "/api/discover") {
          const devices = await this.bridge.discoverDevices();
          this.sendJson(res, 200, { devices });
          return;
        }

        if (method === "POST" && pathname === "/api/pair") {
          const body = await this.readJsonBody(req);
          const result = await this.bridge.pair(
            String(body.pin || ""),
            typeof body.host === "string" && body.host ? body.host : undefined,
            typeof body.port === "number" ? body.port : undefined,
          );
          this.sendJson(res, 200, { ok: true, status: result.status });
          return;
        }

        if (method === "POST" && pathname === "/api/emergency-stop") {
          const body = await this.readJsonBody(req);
          await this.bridge.setEmergencyStop(Boolean(body.stopped), "web");
          this.sendJson(res, 200, { ok: true, stopped: this.bridge.guardrails.isEmergencyStopped() });
          return;
        }

        if (method === "GET" && pathname === "/api/snapshot") {
          const ocr = parsedUrl.searchParams.get("ocr") !== "0";
          const shot = await this.bridge.screenshot({
            ocr,
            annotated: false,
            scale: 0.5,
            quality: 75,
            source: "web",
          });
          this.sendJson(res, 200, shot);
          return;
        }

        if (method === "GET" && pathname === "/api/stream") {
          const { url, headers } = await this.bridge.getStreamUrlAndHeaders();
          const controller = new AbortController();
          req.on("close", () => controller.abort());
          const upstream = await fetch(url, { headers, signal: controller.signal });
          if (!upstream.ok || !upstream.body) {
            this.sendJson(res, 502, { error: "Failed to open iPhone stream" });
            return;
          }
          res.statusCode = 200;
          res.setHeader(
            "Content-Type",
            upstream.headers.get("content-type") || "multipart/x-mixed-replace; boundary=aiosframe",
          );
          res.setHeader("Cache-Control", "no-cache, no-store");
          const nodeStream = Readable.fromWeb(upstream.body as Parameters<typeof Readable.fromWeb>[0]);
          nodeStream.pipe(res);
          nodeStream.on("error", () => res.end());
          return;
        }

        if (method === "POST" && pathname === "/api/tap") {
          const body = await this.readJsonBody(req);
          const r = await this.bridge.tap({
            x: Number(body.x),
            y: Number(body.y),
            coordSpace: body.coordSpace === "normalized" ? "normalized" : "logical",
            durationMs: typeof body.durationMs === "number" ? body.durationMs : 55,
            source: "web",
          });
          this.sendJson(res, 200, r);
          return;
        }

        if (method === "POST" && pathname === "/api/swipe") {
          const body = await this.readJsonBody(req);
          const r = await this.bridge.swipe({
            fromX: Number(body.fromX),
            fromY: Number(body.fromY),
            toX: Number(body.toX),
            toY: Number(body.toY),
            coordSpace: body.coordSpace === "normalized" ? "normalized" : "logical",
            durationMs: typeof body.durationMs === "number" ? body.durationMs : 300,
            source: "web",
          });
          this.sendJson(res, 200, r);
          return;
        }

        if (method === "POST" && pathname === "/api/type") {
          const body = await this.readJsonBody(req);
          const r = await this.bridge.typeText({
            text: String(body.text || ""),
            submit: Boolean(body.submit),
            clearFirst: Boolean(body.clearFirst),
            source: "web",
          });
          this.sendJson(res, 200, r);
          return;
        }

        if (method === "POST" && pathname === "/api/key") {
          const body = await this.readJsonBody(req);
          const r = await this.bridge.pressKey(String(body.key || ""), "web");
          this.sendJson(res, 200, r);
          return;
        }

        if (method === "POST" && pathname === "/api/wake") {
          await this.bridge.wake("web");
          this.sendJson(res, 200, { ok: true });
          return;
        }

        if (method === "POST" && pathname.startsWith("/api/approvals/")) {
          const id = pathname.slice("/api/approvals/".length);
          const body = await this.readJsonBody(req);
          const ok = this.bridge.guardrails.resolveApproval(id, Boolean(body.approved));
          this.sendJson(res, ok ? 200 : 404, { ok });
          return;
        }

        this.sendJson(res, 404, { error: "not_found" });
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        this.sendJson(res, 500, { error: message });
      }
    });

    this.wss = new WebSocketServer({ server: srv, path: "/ws" });
    this.wss.on("connection", (ws) => {
      this.clients.add(ws);
      ws.on("close", () => this.clients.delete(ws));
    });

    await new Promise<void>((resolve, reject) => {
      srv.once("error", reject);
      srv.listen(this.port, this.host, () => resolve());
    });

    this.server = srv;
    return this.url;
  }

  async stop(): Promise<void> {
    for (const ws of this.clients) {
      ws.close();
    }
    this.clients.clear();
    if (this.wss) {
      await new Promise<void>((resolve) => this.wss!.close(() => resolve()));
      this.wss = null;
    }
    if (this.server) {
      const s = this.server;
      this.server = null;
      await new Promise<void>((resolve) => s.close(() => resolve()));
    }
  }
}

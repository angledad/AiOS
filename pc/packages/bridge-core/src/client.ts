import crypto from "node:crypto";
import { EventEmitter } from "node:events";
import { BridgeConfigStore, DEFAULT_PORT } from "./config.js";
import { DeviceDiscovery } from "./discovery.js";
import { GuardrailEngine } from "./guardrails.js";
import type {
  ActionLogEntry,
  AppInfo,
  BridgeConfigData,
  CoordSpace,
  DeviceStatus,
  DiscoveredDevice,
  OcrItem,
  ScreenshotResult,
  TransportKind,
} from "./types.js";
import { UsbPortForwarder } from "./usbmuxd.js";

export interface ActiveConnection {
  baseUrl: string;
  transport: TransportKind;
  host: string;
  port: number;
}

export class AiOSBridge extends EventEmitter {
  readonly configStore: BridgeConfigStore;
  readonly discovery: DeviceDiscovery;
  readonly guardrails: GuardrailEngine;

  private readonly usbForwarder: UsbPortForwarder;
  private activeConn: ActiveConnection | null = null;
  private lastStatus: DeviceStatus | null = null;
  private lastOcrItems: OcrItem[] = [];
  private actionLogs: ActionLogEntry[] = [];
  private readonly maxLogs = 200;

  constructor(options?: { configPath?: string; approvalTimeoutMs?: number }) {
    super();
    this.configStore = new BridgeConfigStore(options?.configPath);
    this.discovery = new DeviceDiscovery();
    this.guardrails = new GuardrailEngine(options?.approvalTimeoutMs ?? 60_000);
    this.usbForwarder = new UsbPortForwarder(this.configStore.get().port || DEFAULT_PORT);

    this.guardrails.on("approvalRequested", (req) => this.emit("approvalRequested", req));
    this.guardrails.on("approvalUpdated", (req) => this.emit("approvalUpdated", req));
    this.guardrails.on("emergencyStop", (stopped) => this.emit("emergencyStop", stopped));
  }

  startBackgroundDiscovery(): void {
    this.discovery.startLanWatch();
  }

  async shutdown(): Promise<void> {
    this.discovery.stop();
    await this.usbForwarder.stop();
  }

  getConfig(): BridgeConfigData {
    return this.configStore.get();
  }

  updateConfig(patch: Partial<BridgeConfigData>): BridgeConfigData {
    const updated = this.configStore.update(patch);
    if (patch.host || patch.port || patch.preferTransport) {
      this.activeConn = null;
    }
    return updated;
  }

  getActionLogs(): ActionLogEntry[] {
    return [...this.actionLogs];
  }

  getLastOcrItems(): OcrItem[] {
    return [...this.lastOcrItems];
  }

  getActiveConnection(): ActiveConnection | null {
    return this.activeConn ? { ...this.activeConn } : null;
  }

  private logAction(
    source: ActionLogEntry["source"],
    action: string,
    detail: string,
    status: ActionLogEntry["status"],
  ): ActionLogEntry {
    const entry: ActionLogEntry = {
      id: crypto.randomBytes(4).toString("hex"),
      timestamp: Date.now(),
      source,
      action,
      detail,
      status,
    };
    this.actionLogs.unshift(entry);
    if (this.actionLogs.length > this.maxLogs) {
      this.actionLogs.length = this.maxLogs;
    }
    this.emit("action", entry);
    return entry;
  }

  private async probeHealth(baseUrl: string, timeoutMs = 1500): Promise<boolean> {
    try {
      const resp = await fetch(`${baseUrl}/health`, {
        signal: AbortSignal.timeout(timeoutMs),
      });
      if (!resp.ok) return false;
      const body = (await resp.json()) as { ok?: boolean };
      return Boolean(body.ok);
    } catch {
      return false;
    }
  }

  /**
   * Resolves the best active transport (Wi-Fi LAN primary, USB usbmuxd automatic fallback).
   */
  async resolveConnection(forceRefresh = false): Promise<ActiveConnection> {
    if (this.activeConn && !forceRefresh) {
      if (await this.probeHealth(this.activeConn.baseUrl, 900)) {
        return this.activeConn;
      }
      this.activeConn = null;
    }

    const cfg = this.configStore.get();
    const candidates: Array<() => Promise<ActiveConnection | null>> = [];

    const tryConfiguredWifi = async (): Promise<ActiveConnection | null> => {
      if (!cfg.host) return null;
      const baseUrl = `http://${cfg.host}:${cfg.port}`;
      if (await this.probeHealth(baseUrl, 1500)) {
        return { baseUrl, transport: "wifi", host: cfg.host, port: cfg.port };
      }
      return null;
    };

    const tryDiscoveredWifi = async (): Promise<ActiveConnection | null> => {
      this.discovery.startLanWatch();
      let wifi = this.discovery.getCachedWifiDevices();
      if (wifi.length === 0) {
        const all = await this.discovery.discoverAll(cfg.port, 700);
        wifi = all.filter((d) => d.transport === "wifi");
      }
      for (const dev of wifi) {
        const baseUrl = `http://${dev.host}:${dev.port}`;
        if (await this.probeHealth(baseUrl, 1500)) {
          this.configStore.update({ host: dev.host, port: dev.port });
          return { baseUrl, transport: "wifi", host: dev.host, port: dev.port };
        }
      }
      return null;
    };

    const tryUsb = async (): Promise<ActiveConnection | null> => {
      const ep = await this.usbForwarder.ensureStarted();
      if (!ep) return null;
      const baseUrl = `http://${ep.host}:${ep.port}`;
      if (await this.probeHealth(baseUrl, 1800)) {
        return { baseUrl, transport: "usb", host: ep.host, port: ep.port };
      }
      return null;
    };

    if (cfg.preferTransport === "usb") {
      candidates.push(tryUsb, tryConfiguredWifi, tryDiscoveredWifi);
    } else if (cfg.preferTransport === "wifi") {
      candidates.push(tryConfiguredWifi, tryDiscoveredWifi, tryUsb);
    } else {
      // Auto: Wi-Fi LAN primary, USB automatic fallback (matches user preference).
      candidates.push(tryConfiguredWifi, tryDiscoveredWifi, tryUsb);
    }

    for (const attempt of candidates) {
      const conn = await attempt();
      if (conn) {
        this.activeConn = conn;
        return conn;
      }
    }

    throw new Error(
      "Could not reach AiOS daemon over Wi-Fi or USB. Ensure AiOS is running on your iPhone (same Wi-Fi or connected via Lightning USB).",
    );
  }

  private async requestJson<T>(
    method: "GET" | "POST",
    path: string,
    body?: unknown,
    options?: { unauthenticated?: boolean; timeoutMs?: number },
  ): Promise<T> {
    const conn = await this.resolveConnection();
    const cfg = this.configStore.get();
    const headers: Record<string, string> = {};
    if (!options?.unauthenticated) {
      if (!cfg.token) {
        throw new Error(
          "Not paired with iPhone yet. Generate a 6-digit PIN in the AiOS iPhone app and call iphone_pair (or pair in Web Monitor).",
        );
      }
      headers["Authorization"] = `Bearer ${cfg.token}`;
    }
    if (body !== undefined) {
      headers["Content-Type"] = "application/json";
    }

    let resp: Response;
    try {
      resp = await fetch(`${conn.baseUrl}${path}`, {
        method,
        headers,
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(options?.timeoutMs ?? 15_000),
      });
    } catch (err) {
      // Retry once after forcing transport re-resolution (seamless Wi-Fi <-> USB failover).
      this.activeConn = null;
      const retryConn = await this.resolveConnection(true);
      resp = await fetch(`${retryConn.baseUrl}${path}`, {
        method,
        headers,
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(options?.timeoutMs ?? 15_000),
      });
    }

    const text = await resp.text();
    let parsed: Record<string, unknown> = {};
    try {
      parsed = text ? (JSON.parse(text) as Record<string, unknown>) : {};
    } catch {
      parsed = { raw: text };
    }

    if (!resp.ok) {
      const msg =
        (typeof parsed.message === "string" && parsed.message) ||
        (typeof parsed.error === "string" && parsed.error) ||
        `HTTP ${resp.status}`;
      throw new Error(msg);
    }

    return parsed as T;
  }

  async discoverDevices(): Promise<DiscoveredDevice[]> {
    const cfg = this.configStore.get();
    return this.discovery.discoverAll(cfg.port, 800);
  }

  async pair(pin: string, host?: string, port?: number): Promise<{ token: string; status: DeviceStatus }> {
    if (host) {
      this.configStore.update({ host, port: port || this.configStore.get().port });
      this.activeConn = null;
    }
    const cfg = this.configStore.get();
    const res = await this.requestJson<{ ok: boolean; token: string; status: DeviceStatus }>(
      "POST",
      "/pair",
      { pin: pin.trim(), clientName: cfg.clientName },
      { unauthenticated: true },
    );
    this.configStore.update({ token: res.token });
    this.lastStatus = res.status;
    this.logAction("system", "pair", `Paired with ${res.status.deviceName}`, "ok");
    return { token: res.token, status: res.status };
  }

  async getStatus(): Promise<DeviceStatus> {
    const conn = await this.resolveConnection();
    const st = await this.requestJson<DeviceStatus>("GET", "/api/v1/status");
    st.transport = conn.transport;
    st.endpoint = conn.baseUrl;
    this.lastStatus = st;
    if (st.emergencyStopped !== this.guardrails.isEmergencyStopped()) {
      this.guardrails.setEmergencyStopped(st.emergencyStopped);
    }
    this.emit("status", st);
    return st;
  }

  async setEmergencyStop(stopped: boolean, source: ActionLogEntry["source"] = "web"): Promise<void> {
    this.guardrails.setEmergencyStopped(stopped);
    try {
      await this.requestJson("POST", "/api/v1/emergency-stop", { stopped });
    } catch {
      // Keep local emergency stop active even if phone is currently offline.
    }
    this.logAction(source, "emergency_stop", stopped ? "Activated" : "Cleared", "ok");
  }

  private async enforceGuardrail(params: {
    source: ActionLogEntry["source"];
    action: string;
    detail: string;
    foregroundApp?: string;
    targetText?: string;
    tapLogicalPoint?: { x: number; y: number };
    isDestructive?: boolean;
  }): Promise<void> {
    const cfg = this.configStore.get();
    // Refresh foreground app quickly if cached status is stale.
    let fg = params.foregroundApp ?? this.lastStatus?.foregroundApp;
    if (!fg && cfg.guardrailsEnabled) {
      try {
        const st = await this.getStatus();
        fg = st.foregroundApp;
      } catch {
        // Proceed with cached knowledge if status probe fails.
      }
    }

    const evalRes = this.guardrails.evaluateAction({
      action: params.action,
      config: cfg,
      foregroundApp: fg,
      targetText: params.targetText,
      tapLogicalPoint: params.tapLogicalPoint,
      lastOcrItems: this.lastOcrItems,
      isDestructive: params.isDestructive,
    });

    if (evalRes.allowed) return;

    if (!evalRes.requiresApproval) {
      this.logAction(params.source, params.action, evalRes.reason || "Blocked", "blocked");
      throw new Error(evalRes.reason || "Action blocked by guardrails");
    }

    this.logAction(params.source, params.action, `Waiting approval: ${evalRes.reason}`, "pending");
    const approved = await this.guardrails.requestApproval({
      action: params.action,
      reason: evalRes.reason || "High-risk action requires approval",
      detail: params.detail,
      foregroundApp: fg,
    });

    if (!approved) {
      this.logAction(params.source, params.action, `Rejected/expired: ${params.detail}`, "blocked");
      throw new Error(
        `Action "${params.action}" was rejected or timed out during confirmation (${evalRes.reason}).`,
      );
    }
  }

  async screenshot(options?: {
    scale?: number;
    quality?: number;
    ocr?: boolean;
    annotated?: boolean;
    source?: ActionLogEntry["source"];
  }): Promise<ScreenshotResult> {
    const scale = options?.scale ?? 0.5;
    const quality = options?.quality ?? 75;
    const ocr = options?.ocr ?? true;
    const annotated = options?.annotated ?? true;
    const qs = new URLSearchParams({
      scale: String(scale),
      quality: String(quality),
      ocr: ocr ? "1" : "0",
      annotated: annotated ? "1" : "0",
      format: "json",
    });
    const res = await this.requestJson<ScreenshotResult>("GET", `/api/v1/screenshot?${qs.toString()}`, undefined, {
      timeoutMs: 20_000,
    });
    if (Array.isArray(res.ocr)) {
      this.lastOcrItems = res.ocr;
    }
    if (this.lastStatus) {
      this.lastStatus.foregroundApp = res.foregroundApp;
      this.lastStatus.locked = res.locked;
    }
    this.logAction(
      options?.source ?? "mcp",
      "screenshot",
      `ocr=${res.ocr.length} app=${res.foregroundApp || "SpringBoard"}`,
      "ok",
    );
    return res;
  }

  async ocr(accurate = true, source: ActionLogEntry["source"] = "mcp"): Promise<{
    logicalWidth: number;
    logicalHeight: number;
    items: OcrItem[];
  }> {
    const res = await this.requestJson<{
      ok: boolean;
      logicalWidth: number;
      logicalHeight: number;
      items: OcrItem[];
    }>("POST", "/api/v1/ocr", { accurate });
    this.lastOcrItems = res.items || [];
    this.logAction(source, "ocr", `${this.lastOcrItems.length} elements`, "ok");
    return res;
  }

  async tap(params: {
    x: number;
    y: number;
    coordSpace?: CoordSpace;
    durationMs?: number;
    source?: ActionLogEntry["source"];
  }): Promise<{ ok: boolean; x: number; y: number }> {
    const source = params.source ?? "mcp";
    const coordSpace = params.coordSpace ?? "logical";
    let logicalPt = { x: params.x, y: params.y };
    if (coordSpace === "normalized" && this.lastStatus) {
      logicalPt = {
        x: (params.x / 1000) * this.lastStatus.screen.logicalWidth,
        y: (params.y / 1000) * this.lastStatus.screen.logicalHeight,
      };
    }

    if (source !== "web") {
      await this.enforceGuardrail({
        source,
        action: "tap",
        detail: `(${params.x}, ${params.y}) [${coordSpace}]`,
        tapLogicalPoint: logicalPt,
      });
    }

    const res = await this.requestJson<{ ok: boolean; x: number; y: number }>("POST", "/api/v1/tap", {
      x: params.x,
      y: params.y,
      coordSpace,
      durationMs: params.durationMs ?? 55,
    });
    this.logAction(source, "tap", `(${res.x.toFixed(1)}, ${res.y.toFixed(1)})`, "ok");
    return res;
  }

  async tapText(params: {
    query: string;
    matchMode?: "contains" | "exact";
    index?: number;
    source?: ActionLogEntry["source"];
  }): Promise<{ ok: boolean; matched: OcrItem; matchCount: number }> {
    const source = params.source ?? "mcp";
    if (source !== "web") {
      await this.enforceGuardrail({
        source,
        action: "tap_text",
        detail: `query="${params.query}"`,
        targetText: params.query,
      });
    }
    const res = await this.requestJson<{ ok: boolean; matched: OcrItem; matchCount: number }>(
      "POST",
      "/api/v1/tap-text",
      {
        query: params.query,
        matchMode: params.matchMode ?? "contains",
        index: params.index ?? 0,
      },
    );
    this.logAction(
      source,
      "tap_text",
      `"${res.matched.text}" -> (${res.matched.center.x}, ${res.matched.center.y})`,
      "ok",
    );
    return res;
  }

  async swipe(params: {
    fromX: number;
    fromY: number;
    toX: number;
    toY: number;
    coordSpace?: CoordSpace;
    durationMs?: number;
    source?: ActionLogEntry["source"];
  }): Promise<{ ok: boolean }> {
    const source = params.source ?? "mcp";
    if (source !== "web") {
      await this.enforceGuardrail({
        source,
        action: "swipe",
        detail: `(${params.fromX},${params.fromY})->(${params.toX},${params.toY})`,
      });
    }
    const res = await this.requestJson<{ ok: boolean }>("POST", "/api/v1/swipe", {
      fromX: params.fromX,
      fromY: params.fromY,
      toX: params.toX,
      toY: params.toY,
      coordSpace: params.coordSpace ?? "logical",
      durationMs: params.durationMs ?? 320,
    });
    this.logAction(
      source,
      "swipe",
      `(${params.fromX},${params.fromY})->(${params.toX},${params.toY})`,
      "ok",
    );
    return res;
  }

  async typeText(params: {
    text: string;
    submit?: boolean;
    clearFirst?: boolean;
    source?: ActionLogEntry["source"];
  }): Promise<{ ok: boolean }> {
    const source = params.source ?? "mcp";
    if (source !== "web") {
      await this.enforceGuardrail({
        source,
        action: "type_text",
        detail: `len=${params.text.length} submit=${Boolean(params.submit)}`,
      });
    }
    const res = await this.requestJson<{ ok: boolean }>("POST", "/api/v1/type", {
      text: params.text,
      submit: Boolean(params.submit),
      clearFirst: Boolean(params.clearFirst),
    });
    this.logAction(source, "type_text", `len=${params.text.length}`, "ok");
    return res;
  }

  async pressKey(key: string, source: ActionLogEntry["source"] = "mcp"): Promise<{ ok: boolean; key: string }> {
    if (source !== "web") {
      await this.enforceGuardrail({
        source,
        action: "press_key",
        detail: key,
      });
    }
    const res = await this.requestJson<{ ok: boolean; key: string }>("POST", "/api/v1/key", { key });
    this.logAction(source, "press_key", key, "ok");
    return res;
  }

  async listApps(type: "user" | "system" | "all" = "user"): Promise<AppInfo[]> {
    const res = await this.requestJson<{ ok: boolean; apps: AppInfo[] }>(
      "GET",
      `/api/v1/apps?type=${encodeURIComponent(type)}`,
    );
    return res.apps || [];
  }

  async openApp(params: {
    bundleId?: string;
    name?: string;
    source?: ActionLogEntry["source"];
  }): Promise<{ ok: boolean; bundleId: string }> {
    const source = params.source ?? "mcp";
    const cfg = this.configStore.get();
    if (source !== "web" && params.bundleId && cfg.guardrailsEnabled && cfg.sensitiveApps.includes(params.bundleId)) {
      await this.enforceGuardrail({
        source,
        action: "open_app",
        detail: params.bundleId,
        foregroundApp: params.bundleId,
      });
    }
    const res = await this.requestJson<{ ok: boolean; bundleId: string }>("POST", "/api/v1/apps/open", {
      bundleId: params.bundleId,
      name: params.name,
    });
    this.logAction(source, "open_app", res.bundleId, "ok");
    return res;
  }

  async terminateApp(bundleId: string, source: ActionLogEntry["source"] = "mcp"): Promise<{ ok: boolean }> {
    if (source !== "web") {
      await this.enforceGuardrail({
        source,
        action: "terminate_app",
        detail: bundleId,
        isDestructive: true,
      });
    }
    const res = await this.requestJson<{ ok: boolean }>("POST", "/api/v1/apps/terminate", { bundleId });
    this.logAction(source, "terminate_app", bundleId, "ok");
    return res;
  }

  async getClipboard(): Promise<string> {
    const res = await this.requestJson<{ ok: boolean; text: string }>("GET", "/api/v1/clipboard");
    return res.text || "";
  }

  async setClipboard(text: string, source: ActionLogEntry["source"] = "mcp"): Promise<void> {
    await this.requestJson("POST", "/api/v1/clipboard", { text });
    this.logAction(source, "set_clipboard", `len=${text.length}`, "ok");
  }

  async wake(source: ActionLogEntry["source"] = "mcp"): Promise<void> {
    await this.requestJson("POST", "/api/v1/wake", {});
    this.logAction(source, "wake", "Display wake pulse", "ok");
  }

  async notify(title: string, body: string): Promise<void> {
    await this.requestJson("POST", "/api/v1/notify", { title, body });
  }

  async getStreamUrlAndHeaders(): Promise<{ url: string; headers: Record<string, string> }> {
    const conn = await this.resolveConnection();
    const cfg = this.configStore.get();
    if (!cfg.token) {
      throw new Error("Not paired");
    }
    return {
      url: `${conn.baseUrl}/api/v1/stream?fps=5&scale=0.45&quality=65`,
      headers: { Authorization: `Bearer ${cfg.token}` },
    };
  }
}

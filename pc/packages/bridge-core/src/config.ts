import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import type { BridgeConfigData } from "./types.js";

export const DEFAULT_PORT = 8765;

export const DEFAULT_SENSITIVE_APPS: string[] = [
  "com.alipay.iphoneclient",
  "com.apple.Passbook",
  "com.icbc.iphoneclient",
  "com.ccb.ccbHome",
  "com.boc.BOCMBCI",
  "com.abchina.ebank",
  "com.cmbchina.MPB",
  "com.unionpay.chsp",
];

export const DEFAULT_HIGH_RISK_KEYWORDS: string[] = [
  "确认支付",
  "立即支付",
  "付款",
  "转账",
  "确认转账",
  "删除",
  "彻底删除",
  "清空",
  "卸载",
  "注销",
  "Confirm Payment",
  "Pay Now",
  "Transfer",
  "Delete",
  "Erase",
];

export function defaultConfigPath(): string {
  return process.env.AIOS_CONFIG_PATH || path.join(os.homedir(), ".aios", "config.json");
}

export class BridgeConfigStore {
  private readonly filePath: string;
  private data: BridgeConfigData;

  constructor(filePath?: string) {
    this.filePath = filePath || defaultConfigPath();
    this.data = this.load();
  }

  private defaultData(): BridgeConfigData {
    return {
      host: process.env.AIOS_HOST || undefined,
      port: Number(process.env.AIOS_PORT) || DEFAULT_PORT,
      token: process.env.AIOS_TOKEN || undefined,
      clientName: `Antigravity (${os.hostname()})`,
      preferTransport: "auto",
      guardrailsEnabled: true,
      sensitiveApps: [...DEFAULT_SENSITIVE_APPS],
      highRiskKeywords: [...DEFAULT_HIGH_RISK_KEYWORDS],
    };
  }

  load(): BridgeConfigData {
    const base = this.defaultData();
    try {
      if (fs.existsSync(this.filePath)) {
        const raw = fs.readFileSync(this.filePath, "utf-8");
        const parsed = JSON.parse(raw) as Partial<BridgeConfigData>;
        this.data = {
          ...base,
          ...parsed,
          host: process.env.AIOS_HOST || parsed.host || base.host,
          port: Number(process.env.AIOS_PORT) || parsed.port || base.port,
          token: process.env.AIOS_TOKEN || parsed.token || base.token,
          sensitiveApps: Array.isArray(parsed.sensitiveApps)
            ? parsed.sensitiveApps
            : base.sensitiveApps,
          highRiskKeywords: Array.isArray(parsed.highRiskKeywords)
            ? parsed.highRiskKeywords
            : base.highRiskKeywords,
        };
        return this.data;
      }
    } catch {
      // Fall back to defaults if config file is corrupted.
    }
    this.data = base;
    return this.data;
  }

  get(): BridgeConfigData {
    return { ...this.data };
  }

  update(patch: Partial<BridgeConfigData>): BridgeConfigData {
    this.data = { ...this.data, ...patch };
    this.save();
    return this.get();
  }

  save(): void {
    const dir = path.dirname(this.filePath);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(this.filePath, JSON.stringify(this.data, null, 2), "utf-8");
  }
}

import crypto from "node:crypto";
import { EventEmitter } from "node:events";
import type { ApprovalRequest, BridgeConfigData, OcrItem } from "./types.js";

export interface GuardrailEvaluation {
  allowed: boolean;
  requiresApproval: boolean;
  reason?: string;
}

interface PendingApprovalEntry {
  request: ApprovalRequest;
  resolve: (approved: boolean) => void;
  timer: NodeJS.Timeout;
}

export class GuardrailEngine extends EventEmitter {
  private emergencyStopped = false;
  private pending = new Map<string, PendingApprovalEntry>();
  private readonly approvalTimeoutMs: number;

  constructor(approvalTimeoutMs = 60_000) {
    super();
    this.approvalTimeoutMs = approvalTimeoutMs;
  }

  isEmergencyStopped(): boolean {
    return this.emergencyStopped;
  }

  setEmergencyStopped(stopped: boolean): void {
    this.emergencyStopped = stopped;
    if (stopped) {
      // Immediately reject all pending approvals when emergency stop engages.
      for (const id of [...this.pending.keys()]) {
        this.resolveApproval(id, false);
      }
    }
    this.emit("emergencyStop", stopped);
  }

  getPendingApprovals(): ApprovalRequest[] {
    return [...this.pending.values()].map((e) => ({ ...e.request }));
  }

  evaluateAction(params: {
    action: string;
    config: BridgeConfigData;
    foregroundApp?: string;
    targetText?: string;
    tapLogicalPoint?: { x: number; y: number };
    lastOcrItems?: OcrItem[];
    isDestructive?: boolean;
  }): GuardrailEvaluation {
    if (this.emergencyStopped) {
      return {
        allowed: false,
        requiresApproval: false,
        reason: "Emergency stop is active. Resume control in Web Monitor or AiOS iPhone app first.",
      };
    }

    if (!params.config.guardrailsEnabled) {
      return { allowed: true, requiresApproval: false };
    }

    // 1. Sensitive foreground app check (banking / payment / wallet)
    if (
      params.foregroundApp &&
      params.config.sensitiveApps.some(
        (b) => b.toLowerCase() === params.foregroundApp!.toLowerCase(),
      )
    ) {
      return {
        allowed: false,
        requiresApproval: true,
        reason: `Foreground app (${params.foregroundApp}) is marked as a sensitive payment/banking app.`,
      };
    }

    // 2. Explicit text match against high-risk keywords
    if (params.targetText) {
      const hit = this.findRiskyKeyword(params.targetText, params.config.highRiskKeywords);
      if (hit) {
        return {
          allowed: false,
          requiresApproval: true,
          reason: `Target text matches high-risk keyword "${hit}".`,
        };
      }
    }

    // 3. Coordinate proximity check against latest OCR labels
    if (params.tapLogicalPoint && params.lastOcrItems?.length) {
      const { x, y } = params.tapLogicalPoint;
      for (const item of params.lastOcrItems) {
        const pad = 16;
        const inBox =
          x >= item.box.x - pad &&
          x <= item.box.x + item.box.w + pad &&
          y >= item.box.y - pad &&
          y <= item.box.y + item.box.h + pad;
        if (inBox) {
          const hit = this.findRiskyKeyword(item.text, params.config.highRiskKeywords);
          if (hit) {
            return {
              allowed: false,
              requiresApproval: true,
              reason: `Tap lands near high-risk label "${item.text}" (matched "${hit}").`,
            };
          }
        }
      }
    }

    // 4. Destructive system / file actions
    if (params.isDestructive) {
      return {
        allowed: false,
        requiresApproval: true,
        reason: `Action "${params.action}" is marked destructive and requires confirmation.`,
      };
    }

    return { allowed: true, requiresApproval: false };
  }

  private findRiskyKeyword(text: string, keywords: string[]): string | null {
    const lower = text.toLowerCase();
    for (const kw of keywords) {
      if (kw && lower.includes(kw.toLowerCase())) {
        return kw;
      }
    }
    return null;
  }

  requestApproval(params: {
    action: string;
    reason: string;
    detail: string;
    foregroundApp?: string;
  }): Promise<boolean> {
    const id = crypto.randomBytes(6).toString("hex");
    const request: ApprovalRequest = {
      id,
      createdAt: Date.now(),
      action: params.action,
      reason: params.reason,
      detail: params.detail,
      foregroundApp: params.foregroundApp,
      status: "pending",
    };

    return new Promise<boolean>((resolve) => {
      const timer = setTimeout(() => {
        const entry = this.pending.get(id);
        if (entry) {
          entry.request.status = "expired";
          this.pending.delete(id);
          this.emit("approvalUpdated", { ...entry.request });
          resolve(false);
        }
      }, this.approvalTimeoutMs);

      this.pending.set(id, { request, resolve, timer });
      this.emit("approvalRequested", { ...request });
    });
  }

  resolveApproval(id: string, approved: boolean): boolean {
    const entry = this.pending.get(id);
    if (!entry) return false;
    clearTimeout(entry.timer);
    this.pending.delete(id);
    entry.request.status = approved ? "approved" : "rejected";
    this.emit("approvalUpdated", { ...entry.request });
    entry.resolve(approved);
    return true;
  }
}

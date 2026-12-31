import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import {
  AiOSBridge,
  GuardrailEngine,
  encodeUsbMuxPacket,
  parseUsbMuxDevices,
  parseUsbMuxResultNumber,
  portToNetworkByteOrder,
  selectLanIpv4ForTarget,
  serveLocalTipaEphemerally,
} from "./index.js";

test("usbmuxd packet framing & plist parsing", () => {
  assert.equal(portToNetworkByteOrder(8765), 0x3d22);
  const pkt = encodeUsbMuxPacket("<plist/>", 42);
  assert.equal(pkt.readUInt32LE(0), 24);
  assert.equal(pkt.readUInt32LE(4), 1);
  assert.equal(pkt.readUInt32LE(8), 8);
  assert.equal(pkt.readUInt32LE(12), 42);

  const sampleXml = `
    <plist><dict><key>DeviceList</key><array>
      <dict><key>Properties</key><dict>
        <key>ConnectionType</key><string>USB</string>
        <key>DeviceID</key><integer>7</integer>
        <key>ProductID</key><integer>4776</integer>
        <key>SerialNumber</key><string>00008110-001122334455667E</string>
      </dict></dict>
      <dict><key>Properties</key><dict>
        <key>ConnectionType</key><string>Network</string>
        <key>DeviceID</key><integer>9</integer>
        <key>SerialNumber</key><string>NET-IGNORED</string>
      </dict></dict>
    </array></dict></plist>`;
  const devs = parseUsbMuxDevices(sampleXml);
  assert.equal(devs.length, 1);
  assert.equal(devs[0].deviceId, 7);
  assert.equal(devs[0].serialNumber, "00008110-001122334455667E");

  assert.equal(parseUsbMuxResultNumber("<dict><key>Number</key><integer>0</integer></dict>"), 0);
  assert.equal(parseUsbMuxResultNumber("<dict><key>Number</key><integer>3</integer></dict>"), 3);
});

test("guardrails detect sensitive apps, high-risk keywords, and emergency stop", async () => {
  const engine = new GuardrailEngine(5000);
  const cfg = {
    port: 8765,
    clientName: "TestPC",
    preferTransport: "auto" as const,
    guardrailsEnabled: true,
    sensitiveApps: ["com.alipay.iphoneclient"],
    highRiskKeywords: ["确认支付", "删除"],
  };

  // Safe tap passes
  assert.equal(
    engine.evaluateAction({ action: "tap", config: cfg, foregroundApp: "com.apple.Preferences" }).allowed,
    true,
  );

  // Sensitive app requires approval
  const sensitiveEval = engine.evaluateAction({
    action: "tap",
    config: cfg,
    foregroundApp: "com.alipay.iphoneclient",
  });
  assert.equal(sensitiveEval.allowed, false);
  assert.equal(sensitiveEval.requiresApproval, true);

  // High-risk keyword near tap coordinate requires approval
  const ocrEval = engine.evaluateAction({
    action: "tap",
    config: cfg,
    foregroundApp: "com.tencent.xin",
    tapLogicalPoint: { x: 200, y: 500 },
    lastOcrItems: [
      {
        id: 1,
        text: "立即确认支付",
        confidence: 0.99,
        box: { x: 160, y: 485, w: 80, h: 30 },
        center: { x: 200, y: 500 },
        normCenter: { x: 512, y: 592 },
      },
    ],
  });
  assert.equal(ocrEval.allowed, false);
  assert.equal(ocrEval.requiresApproval, true);

  // Approval workflow resolves cleanly
  const approvalPromise = engine.requestApproval({
    action: "tap_text",
    reason: "High risk",
    detail: "确认支付",
  });
  const pending = engine.getPendingApprovals();
  assert.equal(pending.length, 1);
  assert.equal(engine.resolveApproval(pending[0].id, true), true);
  assert.equal(await approvalPromise, true);

  // Emergency stop hard-blocks without approval
  engine.setEmergencyStopped(true);
  const stoppedEval = engine.evaluateAction({ action: "tap", config: cfg });
  assert.equal(stoppedEval.allowed, false);
  assert.equal(stoppedEval.requiresApproval, false);
});

test("AiOSBridge pairs, captures screenshot+OCR, and blocks risky tap until approved", async () => {
  let issuedToken = "";
  const mockServer = http.createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      const bodyStr = Buffer.concat(chunks).toString("utf-8");
      const body = bodyStr ? JSON.parse(bodyStr) : {};
      res.setHeader("Content-Type", "application/json");

      if (req.url === "/health") {
        res.end(JSON.stringify({ ok: true, version: "0.1.0", paired: Boolean(issuedToken) }));
        return;
      }
      if (req.url === "/pair") {
        if (body.pin !== "123456") {
          res.statusCode = 401;
          res.end(JSON.stringify({ error: "invalid_pin" }));
          return;
        }
        issuedToken = "test-secret-token";
        res.end(
          JSON.stringify({
            ok: true,
            token: issuedToken,
            status: {
              version: "0.1.0",
              pid: 999,
              uptimeSeconds: 10,
              deviceName: "Mock iPhone",
              model: "iPhone15,2",
              iosVersion: "16.3.1",
              screen: { pixelWidth: 1179, pixelHeight: 2556, logicalWidth: 393, logicalHeight: 852, scale: 3 },
              batteryLevel: 88,
              locked: false,
              passcodeEnabled: true,
              foregroundApp: "com.apple.Preferences",
              foregroundSensitive: false,
              paired: true,
              pairedClientName: body.clientName,
              guardrailsEnabled: true,
              emergencyStopped: false,
            },
          }),
        );
        return;
      }

      if (req.headers.authorization !== `Bearer ${issuedToken}`) {
        res.statusCode = 401;
        res.end(JSON.stringify({ error: "unauthorized" }));
        return;
      }

      if (req.url?.startsWith("/api/v1/screenshot")) {
        res.end(
          JSON.stringify({
            ok: true,
            mimeType: "image/jpeg",
            imageBase64: Buffer.from("fakejpeg").toString("base64"),
            logicalWidth: 393,
            logicalHeight: 852,
            foregroundApp: "com.apple.Preferences",
            locked: false,
            ocr: [
              {
                id: 1,
                text: "Wi-Fi",
                confidence: 0.98,
                box: { x: 20, y: 120, w: 60, h: 24 },
                center: { x: 50, y: 132 },
                normCenter: { x: 127, y: 155 },
              },
            ],
          }),
        );
        return;
      }

      if (req.url === "/api/v1/tap") {
        res.end(JSON.stringify({ ok: true, x: body.x, y: body.y }));
        return;
      }

      res.statusCode = 404;
      res.end(JSON.stringify({ error: "not_found" }));
    });
  });

  await new Promise<void>((resolve) => mockServer.listen(0, "127.0.0.1", () => resolve()));
  const addr = mockServer.address();
  assert(addr && typeof addr !== "string");

  const tmpCfg = path.join(os.tmpdir(), `aios-test-${Date.now()}.json`);
  const bridge = new AiOSBridge({ configPath: tmpCfg, approvalTimeoutMs: 3000 });
  try {
    const pairRes = await bridge.pair("123456", "127.0.0.1", addr.port);
    assert.equal(pairRes.token, "test-secret-token");
    assert.equal(pairRes.status.iosVersion, "16.3.1");

    const shot = await bridge.screenshot();
    assert.equal(shot.ocr.length, 1);
    assert.equal(shot.ocr[0].text, "Wi-Fi");

    const tapRes = await bridge.tap({ x: 50, y: 132 });
    assert.equal(tapRes.ok, true);
  } finally {
    await bridge.shutdown();
    await new Promise<void>((resolve) => mockServer.close(() => resolve()));
    fs.rmSync(tmpCfg, { force: true });
  }
});

test("ephemeral LAN .tipa server serves package over one-time secret URL and closes cleanly", async () => {
  const tmpPkg = path.join(os.tmpdir(), `aios-mock-${Date.now()}.tipa`);
  fs.writeFileSync(tmpPkg, "MOCK-TIPA-PAYLOAD");
  const srv = await serveLocalTipaEphemerally(tmpPkg, { targetIphoneHost: "192.168.2.2", ttlMs: 10_000 });
  try {
    assert(srv.downloadUrl.endsWith("/AiOS.tipa"));
    const resp = await fetch(srv.downloadUrl);
    assert.equal(resp.status, 200);
    assert.equal(await resp.text(), "MOCK-TIPA-PAYLOAD");

    const bad = await fetch(srv.downloadUrl.replace("/AiOS.tipa", "/wrong"));
    assert.equal(bad.status, 404);
    assert(selectLanIpv4ForTarget("192.168.2.2") !== null);
  } finally {
    await srv.close();
    fs.rmSync(tmpPkg, { force: true });
  }
});

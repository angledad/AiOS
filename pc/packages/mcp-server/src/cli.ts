#!/usr/bin/env node
import { AiOSBridge } from "@aios/bridge-core";
import { WebMonitorServer } from "@aios/web-monitor";

const [, , cmd, ...args] = process.argv;
const bridge = new AiOSBridge();

async function main() {
  if (!cmd || cmd === "help" || cmd === "--help") {
    console.log(`AiOS CLI (v0.1.0)
Usage:
  aios-cli discover                Scan LAN Wi-Fi (mDNS) and USB (usbmuxd) devices
  aios-cli pair <6-digit-pin> [ip] Pair with iPhone AiOS daemon
  aios-cli status                  Print paired iPhone live telemetry
  aios-cli monitor [port]          Start standalone Web Monitor (default http://127.0.0.1:18765)
  aios-cli doctor                  Check local config, discovery, and connectivity
`);
    process.exit(0);
  }

  if (cmd === "discover") {
    const devices = await bridge.discoverDevices();
    console.log(JSON.stringify(devices, null, 2));
    await bridge.shutdown();
    return;
  }

  if (cmd === "pair") {
    const pin = args[0];
    const host = args[1];
    if (!pin || !/^\d{6}$/.test(pin)) {
      console.error("Usage: aios-cli pair <6-digit-pin> [optional-ip]");
      process.exit(1);
    }
    const res = await bridge.pair(pin, host);
    console.log("Paired successfully:", JSON.stringify(res.status, null, 2));
    await bridge.shutdown();
    return;
  }

  if (cmd === "status") {
    const st = await bridge.getStatus();
    console.log(JSON.stringify(st, null, 2));
    await bridge.shutdown();
    return;
  }

  if (cmd === "doctor") {
    const cfg = bridge.getConfig();
    const devices = await bridge.discoverDevices();
    let status = null;
    let connError = null;
    try {
      status = await bridge.getStatus();
    } catch (e) {
      connError = e instanceof Error ? e.message : String(e);
    }
    console.log(
      JSON.stringify(
        {
          config: { ...cfg, token: cfg.token ? "***configured***" : null },
          discoveredDevices: devices,
          status,
          connError,
        },
        null,
        2,
      ),
    );
    await bridge.shutdown();
    return;
  }

  if (cmd === "monitor") {
    bridge.startBackgroundDiscovery();
    const port = args[0] ? Number(args[0]) : undefined;
    const monitor = new WebMonitorServer(bridge, { port });
    const url = await monitor.start();
    console.log(`AiOS Web Monitor running at ${url}`);
    process.on("SIGINT", async () => {
      await monitor.stop();
      await bridge.shutdown();
      process.exit(0);
    });
    return;
  }

  console.error(`Unknown command: ${cmd}`);
  process.exit(1);
}

main().catch(async (err) => {
  console.error(err instanceof Error ? err.message : String(err));
  await bridge.shutdown();
  process.exit(1);
});

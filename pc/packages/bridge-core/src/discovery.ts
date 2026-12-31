import { Bonjour } from "bonjour-service";
import type { DiscoveredDevice } from "./types.js";
import { listUsbDevices } from "./usbmuxd.js";

export class DeviceDiscovery {
  private bonjour: Bonjour | null = null;
  private wifiDevices = new Map<string, DiscoveredDevice>();

  startLanWatch(): void {
    if (this.bonjour) return;
    try {
      this.bonjour = new Bonjour();
      const browser = this.bonjour.find({ type: "aios", protocol: "tcp" });
      browser.on("up", (service) => {
        const ipv4 =
          service.addresses?.find((a) => /^\d+\.\d+\.\d+\.\d+$/.test(a)) ||
          service.referer?.address ||
          service.host;
        if (!ipv4) return;
        const port = service.port || 8765;
        const id = `wifi:${ipv4}:${port}`;
        this.wifiDevices.set(id, {
          id,
          name: service.name || ipv4,
          host: ipv4,
          port,
          transport: "wifi",
        });
      });
      browser.on("down", (service) => {
        for (const [k, v] of this.wifiDevices.entries()) {
          if (v.name === service.name) {
            this.wifiDevices.delete(k);
          }
        }
      });
    } catch {
      // mDNS may be unavailable on restricted networks; direct IP & USB remain usable.
    }
  }

  stop(): void {
    if (this.bonjour) {
      try {
        this.bonjour.destroy();
      } catch {
        // Ignore cleanup errors.
      }
      this.bonjour = null;
    }
  }

  async discoverAll(devicePort = 8765, waitMs = 600): Promise<DiscoveredDevice[]> {
    this.startLanWatch();
    if (this.wifiDevices.size === 0 && waitMs > 0) {
      await new Promise((r) => setTimeout(r, waitMs));
    }

    const found: DiscoveredDevice[] = [...this.wifiDevices.values()];
    const usbList = await listUsbDevices();
    for (const dev of usbList) {
      found.push({
        id: `usb:${dev.serialNumber}`,
        name: `USB iPhone (${dev.serialNumber.slice(0, 8)}…)`,
        host: "127.0.0.1",
        port: devicePort,
        transport: "usb",
        serialNumber: dev.serialNumber,
        usbDeviceId: dev.deviceId,
      });
    }
    return found;
  }

  getCachedWifiDevices(): DiscoveredDevice[] {
    return [...this.wifiDevices.values()];
  }
}

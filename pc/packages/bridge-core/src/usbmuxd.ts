import net from "node:net";

export interface UsbMuxDevice {
  deviceId: number;
  serialNumber: string;
  productId: number;
  connectionType: string;
}

const USBMUX_HOST = "127.0.0.1";
const USBMUX_PORT = 27015;
const USBMUX_VERSION_PLIST = 1;
const USBMUX_MSG_PLIST = 8;

let globalTag = 1;

function nextTag(): number {
  globalTag = (globalTag % 0x7fffffff) + 1;
  return globalTag;
}

export function encodeUsbMuxPacket(xmlBody: string, tag: number): Buffer {
  const payload = Buffer.from(xmlBody, "utf-8");
  const totalLength = 16 + payload.length;
  const header = Buffer.alloc(16);
  header.writeUInt32LE(totalLength, 0);
  header.writeUInt32LE(USBMUX_VERSION_PLIST, 4);
  header.writeUInt32LE(USBMUX_MSG_PLIST, 8);
  header.writeUInt32LE(tag, 12);
  return Buffer.concat([header, payload]);
}

export function portToNetworkByteOrder(port: number): number {
  return ((port & 0xff) << 8) | ((port >> 8) & 0xff);
}

function buildPlistRequest(entries: Record<string, string | number>): string {
  const lines: string[] = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0"><dict>',
  ];
  for (const [k, v] of Object.entries(entries)) {
    lines.push(`<key>${k}</key>`);
    if (typeof v === "number") {
      lines.push(`<integer>${Math.trunc(v)}</integer>`);
    } else {
      lines.push(`<string>${v}</string>`);
    }
  }
  lines.push("</dict></plist>");
  return lines.join("");
}

/**
 * Minimal, dependency-free parser for Apple's usbmuxd XML plist responses.
 */
export function parseUsbMuxDevices(xml: string): UsbMuxDevice[] {
  const devices: UsbMuxDevice[] = [];
  const dictMatches = xml.match(/<dict>[\s\S]*?<\/dict>/g) || [];
  for (const block of dictMatches) {
    if (!block.includes("<key>SerialNumber</key>")) continue;
    const idMatch = block.match(/<key>DeviceID<\/key>\s*<integer>(\d+)<\/integer>/);
    const serialMatch = block.match(/<key>SerialNumber<\/key>\s*<string>([^<]+)<\/string>/);
    const prodMatch = block.match(/<key>ProductID<\/key>\s*<integer>(\d+)<\/integer>/);
    const connMatch = block.match(/<key>ConnectionType<\/key>\s*<string>([^<]+)<\/string>/);
    if (idMatch && serialMatch) {
      const connType = connMatch ? connMatch[1] : "USB";
      if (connType !== "USB") continue;
      devices.push({
        deviceId: Number(idMatch[1]),
        serialNumber: serialMatch[1],
        productId: prodMatch ? Number(prodMatch[1]) : 0,
        connectionType: connType,
      });
    }
  }
  return devices;
}

export function parseUsbMuxResultNumber(xml: string): number {
  const m = xml.match(/<key>Number<\/key>\s*<integer>(-?\d+)<\/integer>/);
  return m ? Number(m[1]) : -1;
}

function readOneUsbMuxPacket(socket: net.Socket, timeoutMs = 3000): Promise<{ xml: string; extra: Buffer }> {
  return new Promise((resolve, reject) => {
    let acc = Buffer.alloc(0);
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error("usbmuxd response timed out"));
    }, timeoutMs);

    const onData = (chunk: Buffer) => {
      acc = Buffer.concat([acc, chunk]);
      if (acc.length >= 4) {
        const expectedLen = acc.readUInt32LE(0);
        if (acc.length >= expectedLen) {
          const payload = acc.subarray(16, expectedLen).toString("utf-8");
          const extra = acc.subarray(expectedLen);
          cleanup();
          resolve({ xml: payload, extra });
        }
      }
    };

    const onError = (err: Error) => {
      cleanup();
      reject(err);
    };

    const onClose = () => {
      cleanup();
      reject(new Error("usbmuxd closed connection before responding"));
    };

    const cleanup = () => {
      clearTimeout(timer);
      socket.off("data", onData);
      socket.off("error", onError);
      socket.off("close", onClose);
    };

    socket.on("data", onData);
    socket.on("error", onError);
    socket.on("close", onClose);
  });
}

function connectUsbMuxSocket(timeoutMs = 2000): Promise<net.Socket> {
  return new Promise((resolve, reject) => {
    const socket = net.createConnection({ host: USBMUX_HOST, port: USBMUX_PORT });
    const timer = setTimeout(() => {
      socket.destroy();
      reject(new Error("Could not connect to Apple Mobile Device Service (127.0.0.1:27015)"));
    }, timeoutMs);
    socket.once("connect", () => {
      clearTimeout(timer);
      resolve(socket);
    });
    socket.once("error", (err) => {
      clearTimeout(timer);
      reject(err);
    });
  });
}

export async function listUsbDevices(): Promise<UsbMuxDevice[]> {
  let socket: net.Socket | undefined;
  try {
    socket = await connectUsbMuxSocket(1500);
    const xml = buildPlistRequest({
      MessageType: "ListDevices",
      ClientVersionString: "AiOS-Bridge-0.1.0",
      ProgName: "AiOS",
    });
    socket.write(encodeUsbMuxPacket(xml, nextTag()));
    const { xml: resp } = await readOneUsbMuxPacket(socket, 2000);
    return parseUsbMuxDevices(resp);
  } catch {
    return [];
  } finally {
    socket?.destroy();
  }
}

export async function openUsbDeviceTunnel(deviceId: number, devicePort: number): Promise<net.Socket> {
  const socket = await connectUsbMuxSocket(2000);
  const xml = buildPlistRequest({
    MessageType: "Connect",
    DeviceID: deviceId,
    PortNumber: portToNetworkByteOrder(devicePort),
    ClientVersionString: "AiOS-Bridge-0.1.0",
    ProgName: "AiOS",
  });
  socket.write(encodeUsbMuxPacket(xml, nextTag()));
  const { xml: resp, extra } = await readOneUsbMuxPacket(socket, 2500);
  const resultNum = parseUsbMuxResultNumber(resp);
  if (resultNum !== 0) {
    socket.destroy();
    throw new Error(`usbmuxd Connect failed with code ${resultNum}`);
  }
  if (extra.length > 0) {
    socket.unshift(extra);
  }
  return socket;
}

/**
 * Local TCP proxy that forwards 127.0.0.1:<localPort> -> connected USB iPhone:<devicePort>.
 */
export class UsbPortForwarder {
  private server: net.Server | null = null;
  private localPort = 0;
  private deviceId: number | null = null;
  private serialNumber: string | null = null;
  private readonly devicePort: number;

  constructor(devicePort: number) {
    this.devicePort = devicePort;
  }

  getLocalEndpoint(): { host: string; port: number; deviceId: number; serialNumber: string } | null {
    if (!this.server || !this.localPort || this.deviceId === null || !this.serialNumber) {
      return null;
    }
    return {
      host: "127.0.0.1",
      port: this.localPort,
      deviceId: this.deviceId,
      serialNumber: this.serialNumber,
    };
  }

  async ensureStarted(preferredSerial?: string): Promise<{ host: string; port: number; deviceId: number; serialNumber: string } | null> {
    const devices = await listUsbDevices();
    if (devices.length === 0) {
      await this.stop();
      return null;
    }

    const chosen = preferredSerial
      ? devices.find((d) => d.serialNumber === preferredSerial) || devices[0]
      : devices[0];

    if (this.server && this.deviceId === chosen.deviceId && this.localPort > 0) {
      return this.getLocalEndpoint();
    }

    await this.stop();
    this.deviceId = chosen.deviceId;
    this.serialNumber = chosen.serialNumber;

    const srv = net.createServer(async (clientSock) => {
      try {
        const targetId = this.deviceId;
        if (targetId === null) {
          clientSock.destroy();
          return;
        }
        const deviceSock = await openUsbDeviceTunnel(targetId, this.devicePort);
        clientSock.pipe(deviceSock);
        deviceSock.pipe(clientSock);
        const closeBoth = () => {
          clientSock.destroy();
          deviceSock.destroy();
        };
        clientSock.once("error", closeBoth);
        deviceSock.once("error", closeBoth);
        clientSock.once("close", () => deviceSock.destroy());
        deviceSock.once("close", () => clientSock.destroy());
      } catch {
        clientSock.destroy();
      }
    });

    await new Promise<void>((resolve, reject) => {
      srv.once("error", reject);
      srv.listen(0, "127.0.0.1", () => {
        const addr = srv.address();
        if (addr && typeof addr !== "string") {
          this.localPort = addr.port;
        }
        resolve();
      });
    });

    this.server = srv;
    return this.getLocalEndpoint();
  }

  async stop(): Promise<void> {
    if (this.server) {
      const s = this.server;
      this.server = null;
      this.localPort = 0;
      this.deviceId = null;
      this.serialNumber = null;
      await new Promise<void>((resolve) => s.close(() => resolve()));
    }
  }
}

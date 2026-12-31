import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";

export interface EphemeralPackageServer {
  downloadUrl: string;
  filePath: string;
  fileSize: number;
  expiresAt: number;
  close: () => Promise<void>;
}

/**
 * Selects the Windows host's LAN IPv4 address on the same subnet as `targetHost` if possible.
 */
export function selectLanIpv4ForTarget(targetHost?: string): string | null {
  const ifaces = os.networkInterfaces();
  const candidates: string[] = [];
  for (const entries of Object.values(ifaces)) {
    if (!entries) continue;
    for (const info of entries) {
      if (info.family !== "IPv4" || info.internal) continue;
      if (info.address.startsWith("169.254.")) continue;
      candidates.push(info.address);
    }
  }
  if (candidates.length === 0) return null;

  if (targetHost && /^\d+\.\d+\.\d+\.\d+$/.test(targetHost)) {
    const prefix3 = targetHost.split(".").slice(0, 3).join(".") + ".";
    const same24 = candidates.find((ip) => ip.startsWith(prefix3));
    if (same24) return same24;
    const prefix2 = targetHost.split(".").slice(0, 2).join(".") + ".";
    const same16 = candidates.find((ip) => ip.startsWith(prefix2));
    if (same16) return same16;
  }

  // Prefer RFC1918 private LAN addresses (192.168.*, 10.*, 172.16-31.*)
  const privateIp = candidates.find(
    (ip) => ip.startsWith("192.168.") || ip.startsWith("10.") || /^172\.(1[6-9]|2\d|3[01])\./.test(ip),
  );
  return privateIp || candidates[0];
}

/**
 * Temporarily serves a single local `.tipa` file over LAN with a random one-time URL path
 * so TrollStore on the iPhone can download and install/upgrade it cleanly.
 */
export async function serveLocalTipaEphemerally(
  filePath: string,
  options?: { targetIphoneHost?: string; ttlMs?: number },
): Promise<EphemeralPackageServer> {
  if (!fs.existsSync(filePath)) {
    throw new Error(`Package file not found: ${filePath}`);
  }
  const stat = fs.statSync(filePath);
  const lanIp = selectLanIpv4ForTarget(options?.targetIphoneHost);
  if (!lanIp) {
    throw new Error("Could not determine a LAN IPv4 address on this PC to serve AiOS.tipa.");
  }

  const secretPath = `/${crypto.randomBytes(10).toString("hex")}/AiOS.tipa`;
  const ttlMs = options?.ttlMs ?? 180_000;

  const server = http.createServer((req, res) => {
    if (req.url !== secretPath) {
      res.statusCode = 404;
      res.end("Not Found");
      return;
    }
    res.statusCode = 200;
    res.setHeader("Content-Type", "application/octet-stream");
    res.setHeader("Content-Length", String(stat.size));
    res.setHeader("Content-Disposition", 'attachment; filename="AiOS.tipa"');
    fs.createReadStream(filePath).pipe(res);
  });

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "0.0.0.0", () => resolve());
  });

  const addr = server.address();
  if (!addr || typeof addr === "string") {
    server.close();
    throw new Error("Failed to bind ephemeral LAN server port");
  }

  let closed = false;
  const close = async () => {
    if (closed) return;
    closed = true;
    clearTimeout(timer);
    await new Promise<void>((resolve) => server.close(() => resolve()));
  };

  const timer = setTimeout(() => {
    void close();
  }, ttlMs);
  timer.unref();

  return {
    downloadUrl: `http://${lanIp}:${addr.port}${secretPath}`,
    filePath,
    fileSize: stat.size,
    expiresAt: Date.now() + ttlMs,
    close,
  };
}

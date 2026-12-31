export type TransportKind = "wifi" | "usb";
export type CoordSpace = "logical" | "normalized";

export interface ScreenInfo {
  pixelWidth: number;
  pixelHeight: number;
  logicalWidth: number;
  logicalHeight: number;
  scale: number;
}

export interface DeviceStatus {
  version: string;
  pid: number;
  uptimeSeconds: number;
  deviceName: string;
  model: string;
  iosVersion: string;
  screen: ScreenInfo;
  batteryLevel: number;
  locked: boolean;
  passcodeEnabled: boolean;
  foregroundApp: string;
  foregroundSensitive: boolean;
  paired: boolean;
  pairedClientName: string;
  guardrailsEnabled: boolean;
  emergencyStopped: boolean;
  transport?: TransportKind;
  endpoint?: string;
}

export interface OcrBox {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface OcrItem {
  id: number;
  text: string;
  confidence: number;
  box: OcrBox;
  center: { x: number; y: number };
  normCenter: { x: number; y: number };
}

export interface ScreenshotResult {
  ok: boolean;
  mimeType: string;
  imageBase64: string;
  logicalWidth: number;
  logicalHeight: number;
  foregroundApp: string;
  locked: boolean;
  ocr: OcrItem[];
  ocrError?: string;
}

export interface FsEntry {
  name: string;
  path: string;
  isDir: boolean;
  isSymlink: boolean;
  size: number;
  mtime: number;
  mode: string;
}

export interface FsListResult {
  path: string;
  count: number;
  truncated: boolean;
  entries: FsEntry[];
}

export interface FsReadResult {
  path: string;
  encoding: "utf8" | "base64";
  totalSize: number;
  offset: number;
  bytesRead: number;
  eof: boolean;
  content: string;
}

export interface PlistReadResult {
  path: string;
  format: "xml" | "binary";
  data: unknown;
}

export interface SqliteQueryResult {
  path: string;
  columns: string[];
  rowCount: number;
  truncated: boolean;
  rows: Array<Record<string, unknown>>;
}

export interface PhotoItem {
  name: string;
  path: string;
  mediaType: "image" | "video";
  ext: string;
  size: number;
  mtime: number;
}

export interface PhotosListResult {
  totalFound: number;
  count: number;
  photos: PhotoItem[];
}

export interface PhotoPullResult {
  path: string;
  mimeType: string;
  width?: number;
  height?: number;
  size: number;
  dataBase64: string;
}

export interface ProcessInfo {
  pid: number;
  ppid: number;
  uid: number;
  name: string;
  startTime: number;
}

export interface AxElementNode {
  ref: string;
  role: string;
  label?: string;
  value?: string;
  hint?: string;
  identifier?: string;
  interactive: boolean;
  enabled: boolean;
  selected?: boolean;
  editable?: boolean;
  box: OcrBox;
  center: { x: number; y: number };
}

export interface AxTreeResult {
  ok: boolean;
  elapsedMs: number;
  axRuntimeLoaded: boolean;
  appAxEnabled: boolean;
  automationEnabled: boolean;
  strategy: string;
  foregroundApp: string;
  foregroundLabel: string;
  foregroundPid: number;
  activeApps: string[];
  logicalWidth: number;
  logicalHeight: number;
  rawCount: number;
  count: number;
  elements: AxElementNode[];
  error?: string;
}

export interface AxActionResult {
  ok: boolean;
  action?: string;
  method?: string;
  element?: AxElementNode;
  error?: string;
  detail?: string;
}

export interface FlowStep {
  op:
    | "open_app"
    | "open_url"
    | "wait_ax"
    | "assert_ax"
    | "wait_tap_ax"
    | "tap"
    | "tap_text"
    | "swipe"
    | "type"
    | "key"
    | "sleep"
    | "ui_tree";
  bundleId?: string;
  name?: string;
  url?: string;
  query?: string;
  role?: string;
  matchMode?: "contains" | "exact";
  index?: number;
  maxY?: number;
  timeoutMs?: number;
  pollMs?: number;
  useHid?: boolean;
  x?: number;
  y?: number;
  coordSpace?: CoordSpace;
  durationMs?: number;
  direction?: "up" | "down" | "left" | "right";
  fromX?: number;
  fromY?: number;
  toX?: number;
  toY?: number;
  text?: string;
  submit?: boolean;
  clearFirst?: boolean;
  key?: string;
  ms?: number;
  maxNodes?: number;
  onlyInteractive?: boolean;
  delayAfterMs?: number;
}

export interface FlowStepResult {
  index: number;
  op: string;
  ok: boolean;
  elapsedMs: number;
  error?: string;
  matched?: AxElementNode | OcrItem;
  method?: string;
  [k: string]: unknown;
}

export interface FlowResult {
  ok: boolean;
  elapsedMs: number;
  completedSteps: number;
  totalSteps: number;
  results: FlowStepResult[];
  finalTree?: AxTreeResult;
  error?: string;
  message?: string;
}

export interface AppInfo {
  bundleId: string;
  name: string;
  type: string;
  version: string;
}

export interface DiscoveredDevice {
  id: string;
  name: string;
  host: string;
  port: number;
  transport: TransportKind;
  serialNumber?: string;
  usbDeviceId?: number;
}

export interface ActionLogEntry {
  id: string;
  timestamp: number;
  source: "mcp" | "web" | "system";
  action: string;
  detail: string;
  status: "ok" | "blocked" | "pending" | "error";
}

export interface ApprovalRequest {
  id: string;
  createdAt: number;
  action: string;
  reason: string;
  detail: string;
  foregroundApp?: string;
  status: "pending" | "approved" | "rejected" | "expired";
}

export interface BridgeConfigData {
  host?: string;
  port: number;
  token?: string;
  clientName: string;
  preferTransport: "auto" | "wifi" | "usb";
  guardrailsEnabled: boolean;
  sensitiveApps: string[];
  highRiskKeywords: string[];
}

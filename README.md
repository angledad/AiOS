# AiOS — Antigravity iPhone Control (iOS 16.3.1 Pure TrollStore)

让 **Antigravity** 像控制本机一样控制你的 **iOS 16.3.1 纯巨魔（TrollStore）iPhone**：无需越狱，单一体化 `.tipa` 守护进程 + Windows 原生 MCP Server + 本地 Web 监视台（实时投屏、OCR 标注、人工接管、分层高危审批、一键急停）。

## 架构概览

- **`ios/`**：自研一体化巨魔应用 `AiOS.tipa`
  - `AiOS.app`：前台极简控制台（守护进程启停、6 位配对码、急停/护栏开关、控机本地通知）
  - `aios-daemon`：通过 `persona-mgmt` 拉起的脱离式后台守护进程（划掉 App 卡片仍保持运行），统一提供 HTTP + MJPEG 服务、Bonjour (`_aios._tcp`) 发现、`CARenderServer`/`IOSurface` 截屏、iOS 原生 `Vision` 神经引擎中英文 OCR（Set-of-Mark）、`IOHIDEvent` 触控/按键与剪贴板中文输入、App 启停与状态遥测
- **`pc/`**：Windows 端 TypeScript（Node 22 + pnpm）工作区
  - `@aios/bridge-core`：Wi-Fi mDNS 自动发现 + Windows `Apple Mobile Device Service` (`usbmuxd` `127.0.0.1:27015`) 零驱动 USB 自动兜底转发 + 分层安全护栏引擎
  - `@aios/web-monitor`：本地轻量 Web 监视台（默认 `http://127.0.0.1:18765`），支持实时流、鼠标点击/拖拽接管、OCR 框叠层、高危审批弹窗与一键急停
  - `@aios/mcp-server`：Antigravity 原生 stdio MCP Server + `aios-cli` 诊断/独立监视台命令
- **`.github/workflows/build-ios.yml`**：GitHub Actions `macos-15` 自动编译 arm64 二进制、`ldid` 注入巨魔权限并打包 `AiOS.tipa`

---

## 快速上手（M1）

### 1. 编译安装 PC 端

```powershell
cd pc
pnpm install
pnpm build
pnpm test
```

### 2. 云端构建并安装 `AiOS.tipa` 到 iPhone

1. 将本仓库推送到你的 GitHub 仓库（公开仓库免费无限 macOS 构建时长；私有仓库每月约 200 分钟 macOS 免费额度）。
2. 在 GitHub Actions 中运行 **`Build AiOS TrollStore (.tipa)`**，完成后下载产物 `AiOS-tipa` 中的 `AiOS.tipa`。
3. 将 `AiOS.tipa` 传到 iPhone，在 **TrollStore（巨魔）** 中安装并打开 `AiOS`。
4. 确认「守护进程状态」显示 **运行中**，点击 **生成 6 位配对码**。

### 3. 在 Antigravity 中接入 MCP

在 Antigravity 的 MCP 配置中添加（将路径替换为你本机实际绝对路径）：

```json
{
  "mcpServers": {
    "aios": {
      "command": "node",
      "args": [
        "f:/information/code/antigravity/ios/AiOS/pc/packages/mcp-server/dist/index.js"
      ]
    }
  }
}
```

> 启动后 Web 监视台会自动运行在 `http://127.0.0.1:18765`，你也可以单独运行 `pnpm --dir pc monitor` 打开监视台，或在终端用 `node pc/packages/mcp-server/dist/cli.js pair <6位配对码>` 完成首次配对。

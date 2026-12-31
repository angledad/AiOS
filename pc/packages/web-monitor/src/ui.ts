export const WEB_MONITOR_HTML = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>AiOS Monitor · Antigravity iPhone Control</title>
  <style>
    :root {
      --bg: #070b14;
      --panel: #101727;
      --panel-2: #151f34;
      --border: rgba(148, 163, 184, 0.16);
      --text: #e2e8f0;
      --muted: #94a3b8;
      --cyan: #22d3ee;
      --indigo: #818cf8;
      --green: #34d399;
      --amber: #fbbf24;
      --red: #f87171;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", sans-serif;
      background: radial-gradient(circle at 18% 0%, #13203d 0%, var(--bg) 52%);
      color: var(--text);
      min-height: 100vh;
    }
    header {
      display: flex;
      align-items: center;
      justify-content: space-between;
      padding: 14px 24px;
      border-bottom: 1px solid var(--border);
      background: rgba(7, 11, 20, 0.82);
      backdrop-filter: blur(12px);
      position: sticky;
      top: 0;
      z-index: 20;
    }
    .brand {
      display: flex;
      align-items: center;
      gap: 10px;
      font-weight: 700;
      letter-spacing: 0.3px;
    }
    .dot {
      width: 10px;
      height: 10px;
      border-radius: 999px;
      background: var(--amber);
      box-shadow: 0 0 12px var(--amber);
    }
    .dot.online { background: var(--green); box-shadow: 0 0 12px var(--green); }
    .dot.stopped { background: var(--red); box-shadow: 0 0 12px var(--red); }
    .header-actions { display: flex; align-items: center; gap: 10px; }
    .pill {
      font-size: 12px;
      padding: 5px 10px;
      border-radius: 999px;
      background: var(--panel-2);
      border: 1px solid var(--border);
      color: var(--muted);
    }
    button {
      cursor: pointer;
      border: 1px solid var(--border);
      background: var(--panel-2);
      color: var(--text);
      padding: 8px 14px;
      border-radius: 10px;
      font-size: 13px;
      font-weight: 600;
      transition: all 0.15s ease;
    }
    button:hover { border-color: rgba(34, 211, 238, 0.5); background: #1c2944; }
    button.primary {
      background: linear-gradient(135deg, #06b6d4, #6366f1);
      border: none;
      color: #fff;
    }
    button.danger {
      background: rgba(239, 68, 68, 0.18);
      border-color: rgba(248, 113, 113, 0.65);
      color: #fecaca;
    }
    button.danger.active {
      background: #dc2626;
      border-color: #ef4444;
      color: #fff;
      box-shadow: 0 0 18px rgba(239, 68, 68, 0.55);
    }
    button.success {
      background: rgba(16, 185, 129, 0.18);
      border-color: rgba(52, 211, 153, 0.6);
      color: #a7f3d0;
    }
    main {
      display: grid;
      grid-template-columns: 400px 1fr;
      gap: 20px;
      padding: 20px 24px;
      max-width: 1420px;
      margin: 0 auto;
    }
    @media (max-width: 960px) {
      main { grid-template-columns: 1fr; }
    }
    .card {
      background: var(--panel);
      border: 1px solid var(--border);
      border-radius: 16px;
      padding: 16px;
      margin-bottom: 16px;
    }
    .card h3 {
      margin: 0 0 12px 0;
      font-size: 14px;
      text-transform: uppercase;
      letter-spacing: 0.6px;
      color: var(--muted);
      display: flex;
      justify-content: space-between;
      align-items: center;
    }
    .phone-stage {
      position: relative;
      width: 100%;
      aspect-ratio: 9 / 19.5;
      background: #02040a;
      border-radius: 26px;
      border: 3px solid #23304d;
      overflow: hidden;
      user-select: none;
      touch-action: none;
    }
    .phone-stage img {
      width: 100%;
      height: 100%;
      object-fit: contain;
      display: block;
      -webkit-user-drag: none;
    }
    .ocr-layer {
      position: absolute;
      inset: 0;
      pointer-events: none;
    }
    .ocr-box {
      position: absolute;
      border: 1px solid rgba(34, 211, 238, 0.85);
      background: rgba(34, 211, 238, 0.08);
      font-size: 10px;
      color: #fff;
    }
    .ocr-tag {
      position: absolute;
      top: -14px;
      left: -1px;
      background: rgba(6, 182, 212, 0.92);
      color: #031520;
      font-weight: 700;
      padding: 0 4px;
      border-radius: 3px;
      line-height: 13px;
    }
    .stage-placeholder {
      position: absolute;
      inset: 0;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      color: var(--muted);
      font-size: 13px;
      padding: 24px;
      text-align: center;
      gap: 10px;
    }
    .hw-bar {
      display: grid;
      grid-template-columns: repeat(4, 1fr);
      gap: 8px;
      margin-top: 12px;
    }
    .input-row {
      display: flex;
      gap: 8px;
      margin-top: 10px;
    }
    input {
      flex: 1;
      background: #0a101d;
      border: 1px solid var(--border);
      color: var(--text);
      border-radius: 10px;
      padding: 8px 12px;
      font-size: 13px;
      outline: none;
    }
    input:focus { border-color: var(--cyan); }
    .kv-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(150px, 1fr));
      gap: 10px;
    }
    .kv {
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 10px 12px;
    }
    .kv .label { font-size: 11px; color: var(--muted); }
    .kv .val { font-size: 14px; font-weight: 600; margin-top: 3px; word-break: break-all; }
    .approval-card {
      background: rgba(251, 191, 36, 0.12);
      border: 1px solid rgba(251, 191, 36, 0.65);
      border-radius: 12px;
      padding: 12px;
      margin-bottom: 10px;
    }
    .approval-card .reason { font-size: 13px; color: #fde68a; margin: 6px 0 10px; }
    .log-list {
      max-height: 360px;
      overflow-y: auto;
      font-family: ui-monospace, SFMono-Regular, Consolas, monospace;
      font-size: 12px;
      display: flex;
      flex-direction: column;
      gap: 6px;
    }
    .log-item {
      display: grid;
      grid-template-columns: 68px 56px 110px 1fr;
      gap: 8px;
      padding: 6px 8px;
      border-radius: 8px;
      background: rgba(15, 23, 42, 0.65);
      border: 1px solid rgba(148, 163, 184, 0.08);
    }
    .log-item.blocked { border-color: rgba(248, 113, 113, 0.45); color: #fecaca; }
    .log-item.pending { border-color: rgba(251, 191, 36, 0.45); color: #fde68a; }
    .device-chip {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 5px 10px;
      border-radius: 8px;
      background: var(--panel-2);
      border: 1px solid var(--border);
      font-size: 12px;
      margin: 4px 6px 4px 0;
      cursor: pointer;
    }
    .device-chip:hover { border-color: var(--cyan); }
  </style>
</head>
<body>
  <header>
    <div class="brand">
      <span id="statusDot" class="dot"></span>
      <span>AiOS Monitor</span>
      <span id="transportBadge" class="pill">未连接</span>
    </div>
    <div class="header-actions">
      <button id="toggleOcrBtn" onclick="toggleOcrOverlay()">OCR 框: 关</button>
      <button id="refreshBtn" onclick="refreshAll()">刷新状态</button>
      <button id="emergencyBtn" class="danger" onclick="toggleEmergencyStop()">紧急停止 (急停)</button>
    </div>
  </header>

  <main>
    <section>
      <div class="card">
        <h3>
          <span>实时投屏 & 人工接管</span>
          <button style="padding:4px 9px;font-size:11px" onclick="toggleStream()" id="streamBtn">开启实时流</button>
        </h3>
        <div class="phone-stage" id="phoneStage">
          <img id="screenImg" alt="iPhone Screen" style="display:none" />
          <div class="ocr-layer" id="ocrLayer"></div>
          <div class="stage-placeholder" id="stagePlaceholder">
            <div>连接并配对 iPhone 后，点击「开启实时流」或单帧抓图</div>
            <button class="primary" onclick="grabSnapshot()">抓取单帧 + OCR</button>
          </div>
        </div>
        <div class="hw-bar">
          <button onclick="sendKey('home')">Home</button>
          <button onclick="sendKey('app_switcher')">多任务</button>
          <button onclick="sendWake()">唤醒</button>
          <button onclick="sendKey('lock')">锁屏</button>
        </div>
        <div class="input-row">
          <input id="typeInput" placeholder="输入中文或英文发送至当前焦点输入框..." />
          <button class="primary" onclick="sendType(false)">输入</button>
          <button onclick="sendType(true)">发送</button>
        </div>
      </div>
    </section>

    <section>
      <div id="approvalsContainer" class="card" style="display:none">
        <h3>待你确认的高危操作 (HITL)</h3>
        <div id="approvalsList"></div>
      </div>

      <div class="card">
        <h3>设备状态</h3>
        <div class="kv-grid">
          <div class="kv"><div class="label">设备名称</div><div class="val" id="kvDevice">-</div></div>
          <div class="kv"><div class="label">系统版本</div><div class="val" id="kvOs">-</div></div>
          <div class="kv"><div class="label">屏幕逻辑分辨率</div><div class="val" id="kvScreen">-</div></div>
          <div class="kv"><div class="label">电量 / 锁屏</div><div class="val" id="kvBattery">-</div></div>
          <div class="kv"><div class="label">当前前台 App</div><div class="val" id="kvFg">-</div></div>
          <div class="kv"><div class="label">安全护栏</div><div class="val" id="kvGuard">-</div></div>
        </div>
      </div>

      <div class="card">
        <h3>
          <span>连接与配对（Wi-Fi 自动发现 + USB 自动兜底）</span>
          <button style="padding:4px 10px;font-size:12px" onclick="discoverDevices()">扫描设备</button>
        </h3>
        <div id="discoveredList" style="margin-bottom:10px"></div>
        <div class="input-row">
          <input id="hostInput" placeholder="iPhone 局域网 IP（留空则自动发现 / USB）" />
          <input id="portInput" style="max-width:95px" value="8765" placeholder="端口" />
          <input id="pinInput" style="max-width:140px" placeholder="6 位配对码" />
          <button class="primary" onclick="doPair()">配对绑定</button>
        </div>
        <div id="pairMsg" style="font-size:12px;color:var(--muted);margin-top:8px"></div>
      </div>

      <div class="card">
        <h3>
          <span>实时操作审计日志</span>
          <span style="font-size:11px;color:var(--muted)">Antigravity MCP + 手动操作</span>
        </h3>
        <div id="logList" class="log-list"></div>
      </div>
    </section>
  </main>

  <script>
    let emergencyStopped = false;
    let streamActive = false;
    let showOcr = false;
    let lastLogicalSize = { w: 393, h: 852 };
    let lastOcr = [];
    let dragStart = null;

    async function api(method, path, body) {
      const resp = await fetch(path, {
        method,
        headers: body ? { 'Content-Type': 'application/json' } : {},
        body: body ? JSON.stringify(body) : undefined,
      });
      const data = await resp.json().catch(() => ({}));
      if (!resp.ok) throw new Error(data.error || ('HTTP ' + resp.status));
      return data;
    }

    function updateStatusUI(st) {
      if (!st) return;
      document.getElementById('kvDevice').textContent = st.deviceName || '-';
      document.getElementById('kvOs').textContent = (st.model || 'iPhone') + ' · iOS ' + (st.iosVersion || '?');
      if (st.screen) {
        lastLogicalSize = { w: st.screen.logicalWidth, h: st.screen.logicalHeight };
        document.getElementById('kvScreen').textContent = st.screen.logicalWidth + '×' + st.screen.logicalHeight + ' (@' + st.screen.scale + 'x)';
      }
      document.getElementById('kvBattery').textContent = (st.batteryLevel >= 0 ? st.batteryLevel + '%' : '-') + (st.locked ? ' · 已锁屏' : ' · 已解锁');
      document.getElementById('kvFg').textContent = st.foregroundApp || '主屏幕 (SpringBoard)';
      document.getElementById('kvGuard').textContent = st.guardrailsEnabled ? '已开启' : '已关闭';
      document.getElementById('transportBadge').textContent = (st.transport ? st.transport.toUpperCase() : 'ONLINE') + ' · ' + (st.endpoint || '');
      setEmergencyUI(Boolean(st.emergencyStopped), true);
    }

    function setEmergencyUI(stopped, isOnline) {
      emergencyStopped = stopped;
      const btn = document.getElementById('emergencyBtn');
      const dot = document.getElementById('statusDot');
      btn.textContent = stopped ? '已急停 · 点击恢复' : '紧急停止 (急停)';
      btn.classList.toggle('active', stopped);
      dot.className = 'dot ' + (stopped ? 'stopped' : (isOnline ? 'online' : ''));
    }

    async function refreshAll() {
      try {
        const res = await api('GET', '/api/state');
        if (res.config?.host) document.getElementById('hostInput').value = res.config.host;
        if (res.config?.port) document.getElementById('portInput').value = res.config.port;
        renderLogs(res.logs || []);
        renderApprovals(res.pendingApprovals || []);
        setEmergencyUI(Boolean(res.emergencyStopped), Boolean(res.status));
        if (res.status) updateStatusUI(res.status);
      } catch (e) {
        console.error(e);
      }
    }

    async function discoverDevices() {
      const box = document.getElementById('discoveredList');
      box.innerHTML = '<span style="font-size:12px;color:var(--muted)">正在扫描局域网 Wi-Fi 与 USB 设备...</span>';
      try {
        const res = await api('GET', '/api/discover');
        const list = res.devices || [];
        if (list.length === 0) {
          box.innerHTML = '<span style="font-size:12px;color:var(--muted)">未发现设备，请确认手机端 AiOS 守护进程已启动。</span>';
          return;
        }
        box.innerHTML = list.map(d =>
          '<span class="device-chip" onclick="selectHost(\\'' + d.host + '\\',' + d.port + ')">' +
          '<strong>' + d.transport.toUpperCase() + '</strong> ' + d.name + ' (' + d.host + ':' + d.port + ')</span>'
        ).join('');
      } catch (e) {
        box.textContent = '扫描失败: ' + e.message;
      }
    }

    function selectHost(host, port) {
      document.getElementById('hostInput').value = host === '127.0.0.1' ? '' : host;
      document.getElementById('portInput').value = port;
    }

    async function doPair() {
      const host = document.getElementById('hostInput').value.trim() || undefined;
      const port = Number(document.getElementById('portInput').value) || 8765;
      const pin = document.getElementById('pinInput').value.trim();
      const msg = document.getElementById('pairMsg');
      if (pin.length !== 6) {
        msg.textContent = '请输入手机端 AiOS 显示的 6 位配对码。';
        return;
      }
      msg.textContent = '正在配对...';
      try {
        const res = await api('POST', '/api/pair', { pin, host, port });
        msg.style.color = 'var(--green)';
        msg.textContent = '配对成功！已连接 ' + (res.status?.deviceName || 'iPhone');
        document.getElementById('pinInput').value = '';
        updateStatusUI(res.status);
      } catch (e) {
        msg.style.color = 'var(--red)';
        msg.textContent = '配对失败: ' + e.message;
      }
    }

    async function toggleEmergencyStop() {
      try {
        await api('POST', '/api/emergency-stop', { stopped: !emergencyStopped });
        setEmergencyUI(!emergencyStopped, true);
      } catch (e) {
        alert('操作失败: ' + e.message);
      }
    }

    async function grabSnapshot() {
      try {
        const res = await api('GET', '/api/snapshot?ocr=1');
        const img = document.getElementById('screenImg');
        img.src = 'data:image/jpeg;base64,' + res.imageBase64;
        img.style.display = 'block';
        document.getElementById('stagePlaceholder').style.display = 'none';
        lastLogicalSize = { w: res.logicalWidth, h: res.logicalHeight };
        lastOcr = res.ocr || [];
        renderOcrOverlay();
      } catch (e) {
        alert('抓图失败: ' + e.message);
      }
    }

    function toggleStream() {
      const img = document.getElementById('screenImg');
      const btn = document.getElementById('streamBtn');
      const ph = document.getElementById('stagePlaceholder');
      streamActive = !streamActive;
      if (streamActive) {
        img.src = '/api/stream?t=' + Date.now();
        img.style.display = 'block';
        ph.style.display = 'none';
        btn.textContent = '暂停实时流';
      } else {
        img.removeAttribute('src');
        img.style.display = 'none';
        ph.style.display = 'flex';
        btn.textContent = '开启实时流';
      }
    }

    function toggleOcrOverlay() {
      showOcr = !showOcr;
      document.getElementById('toggleOcrBtn').textContent = 'OCR 框: ' + (showOcr ? '开' : '关');
      if (showOcr && lastOcr.length === 0) grabSnapshot();
      renderOcrOverlay();
    }

    function renderOcrOverlay() {
      const layer = document.getElementById('ocrLayer');
      if (!showOcr) { layer.innerHTML = ''; return; }
      layer.innerHTML = lastOcr.map(item => {
        const left = (item.box.x / lastLogicalSize.w * 100).toFixed(2);
        const top = (item.box.y / lastLogicalSize.h * 100).toFixed(2);
        const width = (item.box.w / lastLogicalSize.w * 100).toFixed(2);
        const height = (item.box.h / lastLogicalSize.h * 100).toFixed(2);
        return '<div class="ocr-box" style="left:' + left + '%;top:' + top + '%;width:' + width + '%;height:' + height + '%">' +
          '<span class="ocr-tag">' + item.id + '</span></div>';
      }).join('');
    }

    async function sendKey(key) {
      try { await api('POST', '/api/key', { key }); } catch (e) { alert(e.message); }
    }
    async function sendWake() {
      try { await api('POST', '/api/wake', {}); } catch (e) { alert(e.message); }
    }
    async function sendType(submit) {
      const el = document.getElementById('typeInput');
      const text = el.value;
      if (!text) return;
      try {
        await api('POST', '/api/type', { text, submit });
        el.value = '';
      } catch (e) { alert(e.message); }
    }

    // Direct mouse click & drag takeover on phone stage
    const stage = document.getElementById('phoneStage');
    function stageToNorm(ev) {
      const rect = stage.getBoundingClientRect();
      return {
        x: Math.round(Math.min(1000, Math.max(0, (ev.clientX - rect.left) / rect.width * 1000))),
        y: Math.round(Math.min(1000, Math.max(0, (ev.clientY - rect.top) / rect.height * 1000))),
      };
    }
    stage.addEventListener('pointerdown', (ev) => {
      if (ev.target.tagName === 'BUTTON') return;
      dragStart = { ...stageToNorm(ev), time: Date.now() };
    });
    stage.addEventListener('pointerup', async (ev) => {
      if (!dragStart) return;
      const end = stageToNorm(ev);
      const dist = Math.hypot(end.x - dragStart.x, end.y - dragStart.y);
      const dt = Date.now() - dragStart.time;
      const start = dragStart;
      dragStart = null;
      try {
        if (dist < 22) {
          await api('POST', '/api/tap', { x: end.x, y: end.y, coordSpace: 'normalized', durationMs: dt > 450 ? dt : 55 });
        } else {
          await api('POST', '/api/swipe', { fromX: start.x, fromY: start.y, toX: end.x, toY: end.y, coordSpace: 'normalized', durationMs: Math.min(1200, Math.max(180, dt)) });
        }
      } catch (e) { console.error(e); }
    });

    function renderApprovals(list) {
      const wrap = document.getElementById('approvalsContainer');
      const box = document.getElementById('approvalsList');
      if (!list.length) { wrap.style.display = 'none'; box.innerHTML = ''; return; }
      wrap.style.display = 'block';
      box.innerHTML = list.map(req =>
        '<div class="approval-card">' +
          '<div><strong>' + req.action + '</strong> · ' + req.detail + '</div>' +
          '<div class="reason">' + req.reason + '</div>' +
          '<div style="display:flex;gap:8px">' +
            '<button class="success" onclick="decideApproval(\\'' + req.id + '\\', true)">批准放行</button>' +
            '<button class="danger" onclick="decideApproval(\\'' + req.id + '\\', false)">拒绝拦截</button>' +
          '</div>' +
        '</div>'
      ).join('');
    }

    async function decideApproval(id, approved) {
      await api('POST', '/api/approvals/' + id, { approved });
      refreshAll();
    }

    function renderLogs(logs) {
      const box = document.getElementById('logList');
      box.innerHTML = logs.slice(0, 60).map(item => {
        const t = new Date(item.timestamp).toLocaleTimeString('zh-CN', { hour12: false });
        return '<div class="log-item ' + item.status + '">' +
          '<span>' + t + '</span>' +
          '<span>' + item.source.toUpperCase() + '</span>' +
          '<span>' + item.action + '</span>' +
          '<span>' + item.detail + '</span></div>';
      }).join('');
    }

    function connectWS() {
      const ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws');
      ws.onmessage = (ev) => {
        const msg = JSON.parse(ev.data);
        if (msg.type === 'action' || msg.type === 'approvalRequested' || msg.type === 'approvalUpdated') {
          refreshAll();
        } else if (msg.type === 'status') {
          updateStatusUI(msg.data);
        } else if (msg.type === 'emergencyStop') {
          setEmergencyUI(Boolean(msg.data), true);
        }
      };
      ws.onclose = () => setTimeout(connectWS, 2000);
    }

    refreshAll();
    discoverDevices();
    connectWS();
  </script>
</body>
</html>
`;

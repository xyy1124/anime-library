'use strict';
// 对照测试用的旧版 Node 服务 oracle：
// 在离线模式下启动 legacy server.js（不联网、不调用 AI），可选执行一次扫描，
// 然后把 GET /api/library 的响应写到 outFile。
//
// 用法：node oracle_fetch.cjs <homeDir> <outFile> [--scan '<扫描参数 JSON>']
// 可用环境变量 ANIME_LIBRARY_LEGACY_SERVER 指定 server.js 路径。
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');

const [, , home, outFile, flag, scanJson] = process.argv;
if (!home || !outFile) {
  console.error('usage: node oracle_fetch.cjs <homeDir> <outFile> [--scan <json>]');
  process.exit(2);
}
const serverJs = process.env.ANIME_LIBRARY_LEGACY_SERVER || path.resolve(__dirname, '..', '..', 'legacy-node', 'server.js');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

(async () => {
  const port = 19000 + Math.floor(Math.random() * 900);
  const base = 'http://127.0.0.1:' + port;
  let log = '';
  const child = spawn(process.execPath, [serverJs], {
    cwd: path.dirname(serverJs),
    windowsHide: true,
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      ...process.env,
      ANIME_LIBRARY_HOME: home,
      ANIME_LIBRARY_PORT: String(port),
      ANIME_LIBRARY_OFFLINE: '1',
      AI_ENABLED: '0',
      DEEPSEEK_API_KEY: '',
      BANGUMI_TOKEN: '',
    },
  });
  child.stdout.on('data', (d) => (log += d));
  child.stderr.on('data', (d) => (log += d));
  try {
    let ready = false;
    for (let i = 0; i < 100 && !ready; i++) {
      try {
        ready = (await (await fetch(base + '/api/health')).json()).ok === true;
      } catch {}
      if (!ready) await sleep(60);
    }
    if (!ready) throw new Error('legacy server did not start: ' + log);

    if (flag === '--scan') {
      const opts = scanJson ? JSON.parse(scanJson) : {};
      const started = await (await fetch(base + '/api/scan', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(opts),
      })).json();
      if (!started.ok) throw new Error('scan not started: ' + JSON.stringify(started));
      let done = false;
      for (let i = 0; i < 1200 && !done; i++) {
        await sleep(50);
        const st = await (await fetch(base + '/api/status')).json();
        if (!st.scanning) {
          done = true;
          if (st.scanError) throw new Error('scan error: ' + st.scanError);
        }
      }
      if (!done) throw new Error('scan timed out: ' + log);
    }

    const res = await fetch(base + '/api/library', { headers: { 'Accept-Encoding': 'identity' } });
    const text = await res.text();
    JSON.parse(text); // 校验合法
    fs.writeFileSync(outFile, text);
    const lib = JSON.parse(text);
    console.log('ORACLE_OK shows=' + (lib.shows || []).length +
      ' episodes=' + (lib.shows || []).reduce((n, s) => n + (s.episodes || []).length, 0));
  } catch (e) {
    console.error('ORACLE_FAIL ' + (e && e.message));
    console.error(log.slice(-2000));
    process.exitCode = 1;
  } finally {
    try { child.kill(); } catch {}
  }
})();

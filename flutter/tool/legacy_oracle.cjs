'use strict';
// 对照测试用的旧版函数 oracle：在 vm 沙箱里加载 legacy server.js（把 HTTP 服务、播放器、
// 网络/AI 依赖替换成空桩），然后直接调用其中的原函数。所有 AI/网络入口在离线桩下不会发请求。
//
// 用法（每个进程只服务一个数据目录）：
//   node legacy_oracle.cjs library <homeDir> <outFile>
//   node legacy_oracle.cjs scan    <homeDir> <outFile> '<扫描参数 JSON>'
//   node legacy_oracle.cjs eval    <homeDir> <calls.json> <outFile>
// calls.json：{"calls":[{"fn":"similarity","args":["a","b"]}, ...]}，逐个调用并输出结果数组。
//
// 可用环境变量 ANIME_LIBRARY_LEGACY_SERVER 指定 server.js 路径。
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const EXPORTS = [
  'extractNum', 'classifyEpisode', 'detectVersion', 'sourceLabel', 'cleanTitle',
  'releaseTitleCandidates', 'moviePickBest', 'loadProgressCtx', 'getProgress',
  'computeShowStats', 'splitBySubdirs', 'splitByFileSeries', 'splitByKind',
  'mergeVersionShows', 'splitSeasons', 'enrichProgress', 'scanOptions', 'dedupeShows',
  'mergeSameBgmDuplicates', 'mergeOrphanKindSplits', 'writeLib', 'fileSignature',
  'validScan', 'cacheFresh', 'scanDirectory', 'scanWholeRoot', 'scanLibrary', 'buildShow',
  'levenshtein', 'longestCommonSubstring', 'similarity', 'buildQueries', 'seasonOf',
  'pickBest', 'moviePickBest', 'normKeepBang', 'normPlain', 'fileSearchTitle',
  'quarterForShow', 'buildLibraryResponse', 'patchLibraryPaths', 'tidySeasons', 'fixMatch',
  'migrateWatchLater', 'readJson', 'writeJson', 'md5up', 'sha1', 'CFG', 'SCAN',
];

function loadLegacy(home) {
  process.env.ANIME_LIBRARY_OFFLINE = '1';
  process.env.AI_ENABLED = '0';
  process.env.DEEPSEEK_API_KEY = '';
  process.env.BANGUMI_TOKEN = '';
  process.env.ANIME_LIBRARY_PORT = '0';

  const serverPath = process.env.ANIME_LIBRARY_LEGACY_SERVER || path.resolve(__dirname, '..', '..', 'legacy-node', 'server.js');
  // config.js 在 require 时读取 ANIME_LIBRARY_HOME。
  process.env.ANIME_LIBRARY_HOME = home;
  const code = fs.readFileSync(serverPath, 'utf8') + '\n;globalThis.__legacy = {' +
    EXPORTS.map((n) => JSON.stringify(n) + ': ' + n).join(', ') +
    ', get COLL() { return COLL; }, set COLL(v) { COLL = v; }, COLL_FILE, LIB_FILE, META_FILE, DATA_DIR, GROUPS' +
    '};\n';

  const offlineError = () => { throw new Error('offline oracle: network is disabled'); };
  const httpStub = {
    createServer: () => ({ on() {}, listen() {}, address() { return { port: 0 }; } }),
  };
  const childProcessStub = {
    spawn: () => ({ unref() {}, on() {}, kill() {} }),
    execFile: (_f, _a, _o, cb) => { const done = typeof _o === 'function' ? _o : cb; if (done) done(new Error('offline oracle')); },
  };
  const playerStub = () => ({
    status: async () => ({ ok: false, error: offlineError }),
    control: async () => ({ ok: false, error: offlineError }),
    play: async () => ({ ok: false, error: offlineError }),
    command: async () => { offlineError(); },
  });
  const aiStub = {
    setLogger() {}, classifyCached: () => null, enabled: () => false, stats: () => ({}),
    reloadConfig() {}, cacheStats: () => ({}),
  };
  const aiSettingsStub = { view: () => ({}), save: () => ({}) };
  const danmakuStub = {
    playlist: (_shows, file) => [file],
    prefetch: async () => ({ state: 'skip' }),
  };
  const customRequire = (id) => {
    if (id === 'http' || id === 'https') return httpStub;
    if (id === 'child_process') return childProcessStub;
    if (id === './ai') return aiStub;
    if (id === './ai-settings') return aiSettingsStub;
    if (id === './player') return playerStub;
    if (id === './mpv/danmaku') return danmakuStub;
    if (id.startsWith('.')) return require(path.resolve(path.dirname(serverPath), id));
    return require(id);
  };
  const sandbox = {
    require: customRequire,
    module: { exports: {} },
    exports: {},
    __dirname: path.dirname(serverPath),
    __filename: serverPath,
    process,
    console,
    Buffer,
    setTimeout, clearTimeout, setInterval, clearInterval, setImmediate,
    URL, URLSearchParams, TextDecoder, TextEncoder, AbortController,
    fetch: async () => { offlineError(); },
  };
  vm.createContext(sandbox);
  vm.runInContext(code, sandbox, { filename: serverPath });
  return sandbox.__legacy;
}

function primeCollections(legacy) {
  // 与 server.js 的 listening 回调一致：启动时把缓存的收藏读进 COLL。
  const cached = legacy.readJson(legacy.COLL_FILE, null);
  if (cached && cached.map) legacy.COLL = cached;
}

(async () => {
  const [, , cmd, home, a, b] = process.argv;
  if (!cmd || !home) {
    console.error('usage: node legacy_oracle.cjs <library|scan|eval> <homeDir> ...');
    process.exit(2);
  }
  try {
    const legacy = loadLegacy(home);
    if (cmd === 'library') {
      primeCollections(legacy);
      const lib = legacy.buildLibraryResponse();
      fs.writeFileSync(a, JSON.stringify(lib));
      console.log('ORACLE_OK shows=' + (lib.shows || []).length);
    } else if (cmd === 'scan') {
      primeCollections(legacy);
      const opts = a && a !== '-' ? JSON.parse(a) : {};
      // writeLib / scanLibrary 会用到 LIB_FILE 等路径（已由 ANIME_LIBRARY_HOME 决定）。
      const res = await legacy.scanLibrary(opts);
      if (res === null) throw new Error('scanLibrary returned null');
      const lib = legacy.buildLibraryResponse();
      fs.writeFileSync(b, JSON.stringify(lib));
      console.log('ORACLE_OK shows=' + (lib.shows || []).length);
    } else if (cmd === 'eval') {
      const input = JSON.parse(fs.readFileSync(a, 'utf8'));
      const results = [];
      for (const call of input.calls || []) {
        const fn = legacy[call.fn];
        if (typeof fn !== 'function') { results.push({ error: 'missing function ' + call.fn }); continue; }
        try {
          const value = await fn(...(call.args || []));
          results.push({ value });
        } catch (e) {
          results.push({ error: String((e && e.message) || e) });
        }
      }
      fs.writeFileSync(b, JSON.stringify({ results }));
      console.log('ORACLE_OK calls=' + results.length);
    } else {
      throw new Error('unknown command ' + cmd);
    }
  } catch (e) {
    console.error('ORACLE_FAIL ' + ((e && e.stack) || e));
    process.exitCode = 1;
  }
})();

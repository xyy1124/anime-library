#!/usr/bin/env node
/**
 * 番剧库 —— 本地动画媒体库小工具
 *
 * 功能：
 *  1. 扫描番剧目录（支持本地盘 / 115 网盘挂载等慢速目录，串行异步扫描）
 *  2. 读取 mpv 的观看进度（watch-later）+ 时长记录，显示“看到哪里”
 *  3. 网页界面浏览，点击一集即用你自己的 mpv-lazy 播放（自动续播）
 *  4. Bangumi：封面/评分/收藏状态（想看/在看/看过）同步，进度可推送到 Bangumi
 *  5. 匹配不上的条目可在网页上手动搜索修正，并自动重命名本地文件夹 / 改变分类
 *
 * 启动：双击「启动番剧库.bat」，或在本目录执行  node server.js
 */
'use strict';

const http = require('http');
const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const crypto = require('crypto');
const { spawn, execFile } = require('child_process');
const zlib = require('zlib');
const AI = require('./ai');
const AISettings = require('./ai-settings');
const Settings = require('./config');

// ================= 配置（要改路径就改这里） =================
const CFG = {
  port: 8788,
  ...Settings.load(),
  videoExts: ['.mkv', '.mp4', '.avi', '.ts', '.m2ts', '.webm', '.mov', '.flv', '.rmvb', '.wmv', '.m4v'],
  scanConcurrency: 1,        // Z 盘是 openlist 挂载的 115 网盘，并发会反噬，保持串行
  maxDepth: 3,
  // 智能扫描：直属文件与子目录名都没变就复用缓存；同一部番最多信任这么久，超期强制完整递归一次
  verifyMs: 7 * 24 * 3600 * 1000,
  danmakuApi: 'https://danmaku-api.152468.xyz',   // 弹弹play 兼容代理（兜底）
  // Bangumi 主机：第一个走本地代理（原站），其余为社区镜像（可直连、免代理；镜像域名会变，可在此增删）
  bgmHosts: ['https://api.bgm.tv', 'https://api.bangumi.vip'],
  bgmImgHost: 'lain.bangumi.vip',
  // 匹配阈值：>= auto 自动采用；>= confirm 采用但标记待确认；低于则视为未匹配
  matchAuto: 0.75,
  matchConfirm: 0.5,
};

const ROOT = Settings.ROOT;
const Player = require('./player')(ROOT, () => CFG);
const Danmaku = require('./mpv/danmaku');
const PUBLIC_DIR = path.join(__dirname, 'public');
const DATA_DIR = path.join(ROOT, 'data');
const COVERS_DIR = path.join(ROOT, 'covers');
const LIB_FILE = path.join(DATA_DIR, 'library.json');
const META_FILE = path.join(DATA_DIR, 'meta.json');
const COLL_FILE = path.join(DATA_DIR, 'bangumi-collections.json');
const LOG_FILE = path.join(DATA_DIR, 'actions-log.json');
// 字幕组/压制组数据库（可自行编辑补充：data/groups.json）
const GROUPS_FILE = path.join(DATA_DIR, 'groups.json');
let GROUPS = readJson(GROUPS_FILE, {});

for (const d of [DATA_DIR, COVERS_DIR]) fs.mkdirSync(d, { recursive: true });

// ================= 工具 =================
const log = (...a) => console.log(`[${new Date().toLocaleTimeString('zh-CN', { hour12: false })}]`, ...a);
AI.setLogger((...a) => log('[AI]', ...a));
const md5up = (s) => crypto.createHash('md5').update(s, 'utf8').digest('hex').toUpperCase();
const sha1 = (s) => crypto.createHash('sha1').update(s, 'utf8').digest('hex');

function readJson(file, dft) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return dft; }
}
let JSON_WRITE_SEQ = 0;
function writeJson(file, obj) {
  // meta.json 可能被封面任务和拆分匹配同时写：先合并磁盘上的最新内容，避免互相覆盖
  if (file === META_FILE) {
    try {
      const cur = JSON.parse(fs.readFileSync(file, 'utf8'));
      const merged = { ...cur, ...obj };
      // null 作为删除标记（去重时用），否则 merge 会把旧条目又加回来
      for (const [k, v] of Object.entries(obj)) if (v === null) delete merged[k];
      obj = merged;
    } catch {}
    for (const k of Object.keys(obj)) if (obj[k] === null) delete obj[k];
  }
  // 唯一临时文件名，避免并发 rename 冲突
  const tmp = file + '.' + process.pid + '.' + (++JSON_WRITE_SEQ) + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 1));
  fs.renameSync(tmp, file);
}
function appendLog(entry) {
  const list = readJson(LOG_FILE, []);
  list.push({ at: Date.now(), ...entry });
  writeJson(LOG_FILE, list.slice(-500));
}
const isVideo = (f) => CFG.videoExts.includes(path.extname(f).toLowerCase());

async function pool(items, limit, worker) {
  const results = new Array(items.length);
  let idx = 0;
  const runners = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (idx < items.length) { const i = idx++; results[i] = await worker(items[i], i); }
  });
  await Promise.all(runners);
  return results;
}

/** 从文件名提取集号（多重尝试；宁可返回 null 也不猜错） */
function extractNum(name) {
  const s = name.replace(/\.[^.]+$/, '');
  // 支持 12.5 / 4.5 这类小数点集号（OVA/总集篇常插在两集之间）
  const num = '(\\d{1,3}(?:\\.\\d{1,2})?)';
  const pats = [
    [new RegExp('[Ss](\\d{1,2})[Ee]' + num), 2],
    [new RegExp('[Ss]eason\\s*(\\d{1,2}).{0,12}?' + num, 'i'), 2],
    [new RegExp('第\\s*' + num + '\\s*[话集回]'), 1],
    [new RegExp('\\[' + num + '(?:[vV]\\d)?\\]'), 1],
    [new RegExp('[Ee][Pp]?' + num + '(?:[vV]\\d)?(?![a-z0-9])', 'i'), 1],
    [new RegExp('[-\\s_~]' + num + '(?:[vV]\\d)?(?=[\\]\\s._\\-~]|$)'), 1],
  ];
  for (const [re, g] of pats) {
    const m = s.match(re);
    if (m && m[g] !== undefined) {
      const n = parseFloat(m[g]);
      if (!Number.isNaN(n) && n > 0 && n < 2000) return n;
    }
  }
  return null;
}

/** 识别剧集内容类型：main 正片 / movie 剧场版 / ova OVA·SP·特典 / oped 片头片尾 / pv 预告 / extra 菜单与扫描件 */
function classifyEpisode(file, dirPath) {
  const n = String(file || '').toLowerCase();
  const d = path.basename(String(dirPath || '')).toLowerCase();
  // AI 已判定过歧义文件的类型 → 直接采用（只缓存置信度 >= 0.7 的结果）
  // 用完整父目录做 key，避免不同番里同名 01.mkv 在“特典”目录下互相串用分类结果
  const aiKind = AI.classifyCached(path.basename(String(file || '')), String(dirPath || ''));
  if (aiKind) return aiKind;

  // 文件名里有明确 TV 集号（第01話 / S01E01 / - 01 / EP01）时，
  // 目录名里的“剧场版 / 特典 / 菜单”不能污染整季正片。
  const hasEpNum = /第\s*\d{1,3}\s*[话話集]|[Ss]\d{1,2}\s*E\d{1,3}|(^|[\s_\-])E(?:P)?\d{1,3}(?=[\s_\-\[\]\.]|$)|(?:^|[\s_\-])-\s*\d{1,3}(?:v\d+)?(?=[\s_\-\[\]\.]|$)/i.test(n);
  const hit = (re) => re.test(n) || (!hasEpNum && re.test(d));

  // OP / ED（含 NCOP/NCED、Creditless OP/ED）
  if (hit(/nc(op|ed)|creditless\s*[-_ ]?\s*(op|ed)|ノンテロップ|ノンクレジット|non[-_\s]?credit|(^|[^a-z0-9])(op|ed)\d{1,2}(?![a-z0-9])|opening|ending|片头|片尾|主题曲/i)) return 'oped';
  // 蓝光菜单 / 扫描件 / 图集 / 小册子 / 无字幕正片 / Image Video / SPs 子目录 / Live Event / 纯 CD 编号文件
  if (hit(/creditless|\[?menu|メニュー|images?\]|\[images?|\[?scans?[\d_\]]|\bbooklet\b|spcd|\[\s*iv\s*\]|image[_\s-]?video|\bsps?\b|\biv\d{1,3}\b|live[_\s-]?event|concert|演唱会/i)) return 'extra';
  if (/^[a-z]{2,6}-?\d{3,5}\.(?:mkv|mp4|mka|flac|wav|ape)$/i.test(n)) return 'extra';
  // PV / CM / 预告（注意 CM_01、PV_01 这类下划线写法）
  if (hit(/(^|[^a-z0-9])(pv|cm)\d{0,2}(?![a-z0-9])|preview\d*|trailer|teaser|yokoku\d{0,3}|予告|预告|宣传/i)) return 'pv';
  // 剧场版：文件名本身明确是剧场版，或目录是剧场版且文件名没有明确 TV 集号。
  const movieRe = /剧场版|劇場版|映画|gekijouban|(^|[^a-z0-9])movie(?:\s*\d{1,3})?(?![a-z0-9])|the[_\s-]movie/i;
  if (movieRe.test(n) || (!hasEpNum && movieRe.test(d))) return 'movie';
  // OVA / OAD / SP / 特典 / 番外 / 短剧 / 总集篇
  if (hit(/(^|[^a-z0-9])(ova|oad|sp)(\d{0,2}|[^a-z0-9]|$)|特典|番外|特别篇|special|sp[_\s-]?anime|short[_\s-]?drama|短剧|外传|mini[_\s-]?anime|recap|总集篇|picture[_\s-]?drama|spin[_\s-]?off|after[_\s-]?(broadcasting|show)/i)) return 'ova';
  return 'main';
}

/** 识别片源版本：BD / WEB / TV */
function detectVersion(file, dirPath) {
  const s = String(dirPath || '') + ' ' + String(file || '');
  if (/\bbd(?:rip|box|remux)?\b|blu-?ray|bdmv|bd[_\s-]?rip/i.test(s)) return 'BD';
  if (/web-?rip|web-?dl|webdl|[_\[]amzn|cr[_\s-]?web|baha/i.test(s)) return 'WEB';
  if (/hdtv|tvrip/i.test(s)) return 'TV';
  return null;
}

/** 提取"来源版本"标签：发布组 + 季标识（同一目录混放多季/多版本时用来区分） */
function sourceLabel(file) {
  // file 可以是相对路径（含子目录）；季信息也常写在子目录名里
  const full = String(file || '');
  const base = path.basename(full);
  const lastDir = path.basename(path.dirname(full));
  // 只用“文件所在目录名 + 文件名”判断季，避免合集目录名里的多季字样干扰
  const hay = lastDir ? lastDir + ' ' + base : base;
  const m = base.match(/^\[([^\]]{1,40})\]/);
  let group = m ? m[1].trim() : '';
  // 过滤明显不是组名的（纯数字 / 分辨率等）
  if (group && (/^\d/.test(group) || /^\d+[pP]$/.test(group))) group = '';
  // 季标识：第X季 > 2nd Season > ×2 > S2
  let season = '';
  const s3 = hay.match(/第([一二三四五六七八九十\d]+)[季部]/);
  const s2 = hay.match(/(\d)(?:nd|rd|th)\s*[Ss]eason/i);
  // Durarara!!×2 Shou / Ten / Ketsu 这类"×2 + 章节名"的季标识
  // 只认真正的“×2”或“x2 + 章节名”，避免把编码 x265、标题里的 x2 误判
  const x2 = hay.match(/×\s*2(?![0-9])(?:\s*(Shou|Ten|Ketsu|承|轉|转|結|结))?/i)
    || hay.match(/[xX]\s*2\s*(Shou|Ten|Ketsu|承|轉|转|結|结)/i);
  const s1 = hay.match(/[Ss](\d)(?=[^0-9]|$)/);
  const CN = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10 };
  if (s3) season = 'S' + (CN[s3[1]] || s3[1]);
  else if (s2) season = 'S' + s2[1];
  else if (x2) {
    season = 'S2';
    const courier = String(x2[1] || '').toLowerCase();
    const COUR = { shou: '承', ten: '转', ketsu: '结', '承': '承', '轉': '转', '转': '转', '結': '结', '结': '结' };
    const cour = COUR[courier];
    if (cour) group = (group ? group + ' ' : '') + '×2 ' + cour;
  } else if (s1) season = 'S' + s1[1];
  if (!group && !season) return null;
  return { raw: group, season };
}

/** 清理文件夹名 → 番剧标题 */
function cleanTitle(dirName) {
  let t = dirName;
  t = t.replace(/^\s*[\[【〔][^\]】〕]*[\]】〕]\s*/, ' ');
  t = t.replace(/[\[【〔][^\]】〕]*[\]】〕]/g, ' ');
  t = t.replace(/\([^)]*\)/g, ' ');
  t = t.replace(/\b(2160p|1080[pi]|720p|480p|HEVC|AVC|H\.?264|H\.?265|x264|x265|AAC|FLAC|WebRip|WEB-DL|BDRip|BluRay|BD|10bit|8bit|Hi10P|CHS|CHT|GB|BIG5|JPSC|JPN|MP4|MKV|V2)\b/gi, ' ');
  t = t.replace(/\b\d{1,3}\s*[-~～]\s*\d{1,3}\b/g, ' ');
  t = t.replace(/[._]/g, ' ');
  t = t.replace(/\s+/g, ' ').trim();
  return t || dirName;
}

/** 从发布目录/文件名里提取片名候选：保留括号内标题，去掉压制参数、字幕信息、系列名与片号。
 *  剧场版目录（M25/M26）本身往往看不出片名，真正的标题在文件或子目录名里。 */
function releaseTitleCandidates(show) {
  const raw = new Set();
  for (const ep of (show && show.episodes) || []) {
    raw.add(ep.name || '');
    for (const seg of String(ep.file || ep.path || '').split(/[\\/]+/).slice(0, -1)) raw.add(seg);
  }
  if (show && show.subTitle) raw.add(show.subTitle);
  const seriesText = String((show && (show.seriesTitle || show.title)) || '')
    .replace(/[\[\]【】〔〕()（）]/g, ' ').replace(/[_./-]+/g, ' ');
  const seriesWords = (seriesText.toLowerCase().match(/[a-z]{4,}/g) || []);
  const noiseLatin = /\b(?:2160p|1080[pi]|720p|480p|576p|4k|uhd|sdr|hdr10?|hevc|avc|h\.?264|h\.?265|x264|x265|10bit|8bit|hi10p|aac|flac|ac3|eac3|dts(?:-hd)?|truehd|atmos|lpcm|opus|bdrip|bdremux|bluray|blu-?ray|webrip|web-?dl|webdl|remux|mp4|mkv|mka|chs|cht|big5|jpsc|jpn|gb|raws?|subs?|movie(?:\s*\d{1,3})?)\b/gi;
  // CJK 词没有 ASCII 词边界，\b 匹配不到，必须单独处理（剧场版/简体外挂等）
  const noiseCjk = /简体外挂|内嵌|外挂|简繁|字幕|剧场版|劇場版|gekijouban/gi;
  const seriesNames = ['名侦探柯南', '名探偵コナン', 'detective conan', 'conan', 'コナン'];
  const esc = (v) => v.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const out = [];
  const seen = new Set();
  for (const r of raw) {
    let t = String(r || '').replace(/\.[a-z0-9]{2,5}$/i, ' ');
    t = t.replace(/[\[\]【】〔〕()（）]/g, ' ').replace(/[_.]+/g, ' ').replace(/[-–—]+/g, ' ');
    t = t.replace(noiseLatin, ' ').replace(noiseCjk, ' ');
    for (const w of seriesNames) t = t.replace(new RegExp(esc(w), 'gi'), ' ');
    for (const w of seriesWords) if (w.length >= 4) t = t.replace(new RegExp('\\b' + esc(w) + '\\b', 'gi'), ' ');
    t = t.replace(/\b(?:第\s*)?\d{1,3}\s*(?:部|作|弹)?\b/gi, ' ');
    // 去掉纯发布组名（WMSUB/DBD，全大写）与 13th 这类无意义 token，只留有 CJK 或连续小写字母的词
    t = t.split(/\s+/)
      .filter((w) => w && (/[\u4e00-\u9fff\u3040-\u30ff]/.test(w) || /[a-z]{3,}/.test(w)))
      .filter((w, i, a) => a.findIndex((x) => x.toLowerCase() === w.toLowerCase()) === i)
      .join(' ');
    t = t.replace(/\s+/g, ' ').trim();
    if (!t) continue;
    const cjkLen = (t.match(/[\u4e00-\u9fff\u3040-\u30ff]/g) || []).length;
    if (cjkLen < 2 && !/[a-z]{4,}/i.test(t)) continue;
    const k = normPlain(t);
    if (!k || seen.has(k)) continue;
    seen.add(k);
    out.push(t);
  }
  return out.slice(0, 8);
}

/** 剧场版候选打分：中文主标题包含（万圣节的新娘 ⊂ 名侦探柯南 万圣节的新娘）优先。 */
function moviePickBest(query, list) {
  const q = String(query || '').trim();
  const qn = normPlain(q);
  const qCjk = (q.match(/[\u4e00-\u9fff\u3040-\u30ff]/g) || []).join('');
  const scored = [];
  for (const x of list || []) {
    const names = [x.name_cn, x.name].filter(Boolean).map(String);
    let sc = 0;
    for (const name of names) {
      const nn = normPlain(name);
      if (!nn) continue;
      if (qn && nn === qn) sc = Math.max(sc, 1);
      else if (qCjk.length >= 3 && name.includes(qCjk)) sc = Math.max(sc, 0.9);
      else if (qn && qn.length >= 4 && nn.includes(qn)) sc = Math.max(sc, 0.86);
      else if (qn && nn.length >= 4 && qn.includes(nn)) sc = Math.max(sc, 0.8);
      sc = Math.max(sc, similarity(q, name));
    }
    scored.push({ x, score: sc, names: names.join(' ') });
  }
  if (!scored.length) return null;
  scored.sort((a, b) => b.score - a.score);
  // 同一部作品有 TV 特别篇和剧场版两个条目（鲁邦三世VS名侦探柯南）：
  // 分数接近时优先标题里带“剧场版/映画/电影”的条目。分数太低时不做这个偏好，避免乱选。
  let best = scored[0];
  if (best.score >= 0.7) {
    const near = scored.filter((s) => s.score >= best.score - 0.15);
    const marked = near.filter((s) => /剧场版|劇場版|映画|电影/i.test(s.names));
    if (marked.length) best = marked[0];
  }
  return { x: best.x, score: best.score };
}

/** 列目录：用 Node 原生 readdir（不依赖 PowerShell——它读不了路径带尾部空格的目录，已实测）。
 *  只取名称与类型：本挂载的目录 mtime 在"新增文件"时不会变化，指纹一律按名字比对，时间/大小不参与判定。 */
let listingQueue = Promise.resolve();
function readScanDir(dir) {
  // 设置面板与扫描共用队列，任何时候都不并发访问挂载目录（并发会触发限流，实测更慢）。
  const run = () => fsp.readdir(dir, { withFileTypes: true }).then((entries) => entries
    .map((e) => ({ name: e.name, directory: e.isDirectory(), size: 0, mtimeMs: 0 }))
    .sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0)));
  const next = listingQueue.then(run, run);
  listingQueue = next.catch(() => {});
  return next;
}
const scanSubdir = (i) => i.directory && !i.name.startsWith('.') && i.name !== '$RECYCLE.BIN';

async function findVideos(dir, depth, listed, records) {
  let items;
  if (records) items = listed || await readScanDir(dir); // 读取失败必须上抛，不能把失败当成空目录删除旧数据
  else {
    try { items = await fsp.readdir(dir, { withFileTypes: true }); } catch { return []; }
  }
  const out = [];
  for (const it of items) if ((records ? !it.directory : it.isFile()) && isVideo(it.name)) {
    const file = path.join(dir, it.name);
    out.push(file);
    if (records) records.push({ path: file, size: it.size });
  }
  if (depth > 0) {
    for (const it of items) {
      if ((records ? it.directory : it.isDirectory()) && !it.name.startsWith('.') && it.name !== '$RECYCLE.BIN') {
        out.push(...(await findVideos(path.join(dir, it.name), depth - 1, null, records)));
      }
    }
  }
  return out;
}

// ================= 进度（多数据源） =================
// 优先级：
//   1. anime_library_progress.json —— 自建 tracker 记录的完整进度（位置/时长/看完/次数）
//   2. watch_later —— mpv 原生记录（历史数据；目录改名后会失效）
//   3. watch_history.jsonl —— mpv 官方播放历史（判断"播放过"，含次数与时间）
let PROG_CTX = null;

function loadProgressCtx() {
  const now = Date.now();
  if (PROG_CTX && now - PROG_CTX.at < 4000) return PROG_CTX;

  const tracker = readJson(CFG.legacyProgressFile, {});
  for (const [file, progress] of Object.entries(readJson(CFG.progressFile, {}))) {
    if (!tracker[file] || Number(progress.t || 0) >= Number(tracker[file].t || 0)) tracker[file] = progress;
  }
  const durations = { ...readJson(CFG.legacyDurations, {}), ...readJson(CFG.durations, {}) };

  // 官方播放历史（JSON Lines）
  const history = {};
  try {
    const raw = fs.readFileSync(CFG.watchHistory, 'utf8');
    for (const line of raw.split('\n')) {
      if (!line.trim()) continue;
      try {
        const j = JSON.parse(line);
        const f = j.filename || j.path || j.media_title;
        if (!f || typeof f !== 'string') continue;
        const key = path.normalize(f.replace(/^file:\/\//, ''));
        const h = history[key] || (history[key] = { count: 0, last: 0 });
        h.count++;
        const t = j.start_time || j.playback_start || j.time || 0;
        if (t > h.last) h.last = t;
      } catch {}
    }
  } catch {}

  // watch_later 文件清单（避免每集都 stat 目录）
  const wlSet = new Set();
  try { for (const f of fs.readdirSync(CFG.watchLater)) wlSet.add(f); } catch {}

  PROG_CTX = { at: now, tracker, durations, history, wlSet };
  return PROG_CTX;
}

function getProgress(videoPath, ctx) {
  ctx = ctx || loadProgressCtx();
  const res = { start: 0, duration: 0, percent: null, watched: false, finished: false, at: null, plays: 0, source: null };

  const t = ctx.tracker[videoPath];
  if (t && t.d > 0) {
    // 1) 自建记录（最完整）
    res.duration = t.d;
    res.start = t.p || 0;
    res.percent = Math.max(0, Math.min(100, (res.start / t.d) * 100));
    res.finished = !!t.done || res.start / t.d >= 0.92;
    res.watched = res.finished || res.start > 1;
    res.at = t.t ? t.t * 1000 : null;
    res.plays = t.plays || 0;
    res.source = 'tracker';
  } else {
    // 2) watch_later 兜底
    const h = md5up(videoPath);
    if (ctx.wlSet.has(h)) {
      try {
        const c = fs.readFileSync(path.join(CFG.watchLater, h), 'utf8');
        if (!c.startsWith('# redirect')) {
          const m = c.match(/start\s*=\s*([\d.]+)/);
          if (m) {
            res.start = parseFloat(m[1]);
            res.watched = res.start > 1;
            res.at = fs.statSync(path.join(CFG.watchLater, h)).mtimeMs;
            res.source = 'watch_later';
          }
        }
      } catch {}
    }
    const d = ctx.durations[videoPath];
    if (d && d > 0) res.duration = d;
    if (res.duration > 0) {
      res.percent = Math.max(0, Math.min(100, (res.start / res.duration) * 100));
      res.finished = res.start / res.duration >= 0.92;
    }
  }

  // 3) 官方播放历史补充（播放过但暂无位置记录的，如刚播放就被中断）
  const wh = ctx.history[videoPath];
  if (wh) {
    res.plays = Math.max(res.plays, wh.count);
    if (!res.watched) { res.watched = true; res.source = res.source || 'history'; }
    if (!res.at && wh.last) res.at = wh.last * 1000;
  }
  return res;
}

/** 读取库文件时实时刷新进度 */
/** 重算一个条目的统计（正片/特典数、已看、最近观看、接着看） */
function computeShowStats(s) {
  // 主内容：正片；纯剧场版目录（没有正片）时以剧场版为主内容
  let primary = s.episodes.filter((e) => e.kind === 'main');
  if (!primary.length) primary = s.episodes.filter((e) => e.kind === 'movie');
  if (!primary.length) primary = s.episodes;
  // 集号异常检测：正片全部提取到同一个集号（多为番名里的数字被误当集号）→ 全部视为无集号
  const numSet = new Set(primary.map((e) => e.num));
  if (primary.length > 3 && numSet.size === 1 && primary[0].num != null) {
    primary.forEach((e) => { e.num = null; });
  }
  s.primaryCount = primary.length;
  s.extraCount = s.episodes.length - primary.length;
  s.watchedCount = primary.filter((e) => e.watched).length;
  s.finishedCount = primary.filter((e) => e.finished).length;
  s.lastAt = Math.max(0, ...s.episodes.map((e) => e.at || 0));
  // “接着看”以最近观看的那一集为准（即使它已经看完），不能退回到更早的未看完集
  const watched = primary.filter((e) => e.watched);
  const latest = watched.filter((e) => e.at).sort((a, b) => (b.at || 0) - (a.at || 0))[0];
  if (latest) s.current = latest;
  else if (s.watchedCount > 0) s.current = primary.find((e) => !e.watched) || null;
  else s.current = null;
  return s;
}

const SEASON_CN = { S1: '第一季', S2: '第二季', S3: '第三季', S4: '第四季', S5: '第五季', S6: '第六季', S7: '第七季', S8: '第八季' };

/** 同一番剧目录下按一级子目录拆条目（物语系列/轻音少女/辉夜大小姐/高木同学等） */
function splitBySubdirs(shows) {
  const CN = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10 };
  const orderOf = (key) => {
    const cn = key.match(/第([一二三四五六七八九十\d]+)季/);
    if (cn) return CN[cn[1]] || Number(cn[1]) || 0;
    const sn = key.match(/[Ss](\d{1,2})(?![0-9])|Season\s*(\d{1,2})/i);
    if (sn) return Number(sn[1] || sn[2]) || 0;
    const lead = key.match(/^\((\d+)\)/);
    if (lead) return Number(lead[1]);
    // “Takagi-san 2” / “Steins;Gate 0” 这类标题尾部数字
    const tail = key.match(/(?:^|[\s_\-])(\d{1,2})(?=[\s_\-\[\]\.]|$)/);
    if (tail) return Number(tail[1]);
    return 0;
  };

  const out = [];
  for (const s of shows) {
    const groups = new Map();
    for (const ep of s.episodes || []) {
      const key = ep.subdir || '';
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(ep);
    }
    const mainCount = (eps) => eps.filter((e) => e.kind === 'main' || e.kind === 'movie').length;
    const mainGroups = [...groups.entries()]
      .filter(([, eps]) => mainCount(eps) >= 2 || eps.some((e) => e.kind === 'movie'))
      .sort(([a], [b]) => orderOf(a) - orderOf(b) || a.localeCompare(b, 'zh-CN', { numeric: true }));
    // 只有一个主内容子目录（其余是 SPs/CDs/字幕等）→ 不拆
    if (mainGroups.length < 2) { out.push(s); continue; }

    // 合并"同一部番的不同版本"子目录（同名/字幕组/合集），避免拆出重复卡片
    // 注意保留 ! ? + 等后缀：K-ON! 和 K-ON!! 是两个季度，不能合并
    const norm = (t) => String(t || '').toLowerCase()
      .replace(/[\s\-_·・，,。.：:；;／\/\\（）()\[\]【】《》<>「」『』]/g, '');
    const hasSeasonMark = (t) => /第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|Season\s*\d+|剧场版|劇場版/.test(t);
    const isCJK = (t) => /[\u4e00-\u9fff]/.test(t);
    const isMovieGroup = (eps) => eps.some((e) => e.kind === 'movie')
      && eps.every((e) => ['movie', 'extra', 'oped', 'pv', 'ova'].includes(e.kind));
    const clusters = [];
    for (const [key, eps] of mainGroups) {
      // 直属文件组用番剧标题，避免合集目录/版本目录的元数据文字变成条目名
      const clean = key ? cleanTitle(key) : s.title;
      const movie = isMovieGroup(eps);
      let target = clusters.find((c) => {
        if (c.movie !== movie) return false;
        if (!clean || !c.clean) return true;
        if (/字幕组|字幕社|压制组|招募|合集|全集|字幕/i.test(clean)) return true;
        if (norm(clean) === norm(c.clean)) return true;
        if (hasSeasonMark(clean) || hasSeasonMark(c.clean)) return false;
        // 中文标题 + 拉丁副标题（同义标题/版本目录），可以合并；
        // 两边都是拉丁标题时多半是续作（Zero no Tsukaima F / Takagi-san 2），不合并
        const extraOf = (longer, shorter) => longer.includes(shorter) ? longer.replace(shorter, '').trim() : '';
        const e1 = extraOf(clean, c.clean);
        const e2 = extraOf(c.clean, clean);
        if (e1 && isCJK(c.clean) && /[a-z]{3,}/i.test(e1)) return true;
        if (e2 && isCJK(clean) && /[a-z]{3,}/i.test(e2)) return true;
        return false;
      });
      if (!target) {
        target = { clean, movie, order: orderOf(key), isBase: !key || clean === s.title, episodes: [] };
        clusters.push(target);
      }
      target.episodes.push(...eps);
      if (!target.order && orderOf(key) > 0) target.order = orderOf(key);
      if (!target.clean || (clean && clean.length < target.clean.length)) target.clean = clean;
    }
    // 基础版（目录名=番剧名/直属文件）与其它版本集号高度重叠 → 合并版本
    const epNums = (c) => new Set(c.episodes.filter((e) => e.kind === 'main' && e.num != null).map((e) => e.num));
    const base = clusters.find((c) => c.isBase && !c.movie);
    if (base) {
      const bn = epNums(base);
      for (const c of clusters) {
        if (c === base || c.movie) continue;
        const cn = epNums(c);
        let inter = 0;
        for (const n of cn) if (bn.has(n)) inter++;
        const union = bn.size + cn.size - inter || 1;
        if (inter / union >= 0.7) {
          base.episodes.push(...c.episodes);
          c.removed = true;
        }
      }
    }
    const finalClusters = clusters.filter((c) => !c.removed);
    // 合并后只剩一部（只是不同版本）→ 保持原来的单条目
    if (finalClusters.length < 2) { out.push(s); continue; }
    const mainKeys = new Set(mainGroups.map(([k]) => k));

    // 合集目录里混着完全不同的番（如“虫师”目录下同时有 Hibike! Euphonium 和 Mushishi）：
    // 彼此标题无共同词、也没有季/剧场版关系 → 各自成为独立条目，不要强行标成第1部/第2部
    const cjkBigrams = (t) => {
      const set = new Set();
      for (const chunk of String(t || '').match(/[\u4e00-\u9fff]+/g) || []) {
        for (let i = 0; i + 1 < chunk.length; i++) set.add(chunk.slice(i, i + 2));
      }
      return set;
    };
    const latinTokens = (t) => new Set((String(t || '').toLowerCase().match(/[a-z0-9]{3,}/g) || [])
      .filter((w) => !['the', 'and', 'movie', 'season'].includes(w)));
    const genericGroup = (t) => /^(TV|SP|SPs|OVA|OAD|Movie|Movies|Specials?|Extras?|特典|剧场版|劇場版|合集|全集|正片|第[一二三四五六七八九十\d]+[季部]|[Ss]eason\s*\d+|[Ss]\d{1,2})$/i.test(String(t || '').trim());
    const relatedTitle = (a, b) => {
      const na = norm(a), nb = norm(b);
      if (!na || !nb) return true;
      if (genericGroup(a) || genericGroup(b)) return true;
      if (na === nb || na.includes(nb) || nb.includes(na)) return true;
      if (hasSeasonMark(a) && hasSeasonMark(b)) return true;
      const la = latinTokens(a), lb = latinTokens(b);
      for (const w of la) if (lb.has(w)) return true;
      const ca = cjkBigrams(a), cb = cjkBigrams(b);
      for (const w of ca) if (cb.has(w)) return true;
      return false;
    };
    const unrelatedAll = finalClusters.every((c, i) =>
      finalClusters.slice(0, i).every((o) => !relatedTitle(c.clean, o.clean)));
    if (unrelatedAll) {
      let firstIndependent = null;
      finalClusters.forEach((c, i) => {
        const sub = {
          ...s,
          id: s.id + '#I' + (i + 1),
          metaKey: null,
          inheritMetaKey: null,
          seasonLabel: null,
          seasonIndex: 0,
          orderLabel: '',
          subTitle: c.clean || null,
          seriesTitle: c.clean || s.title,
          subdirSplit: true,
          independent: true,
          title: c.clean || s.title,
          episodes: c.episodes,
        };
        computeShowStats(sub);
        out.push(sub);
        if (!firstIndependent) firstIndependent = sub;
      });
      const extras = s.episodes.filter((ep) => !mainKeys.has(ep.subdir || ''));
      if (firstIndependent && extras.length) {
        firstIndependent.episodes = [...firstIndependent.episodes, ...extras];
        computeShowStats(firstIndependent);
      }
      continue;
    }
    // 子目录名里有明确季标识→用“季”，否则用“部”（物语系列/轻音这类章节）
    const orderKind = mainGroups.some(([k]) => /第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|Season\s*\d+/.test(k)) ? '季' : '部';
    let first = null;
    let partSeq = 0;
    finalClusters.forEach((c, i) => {
      const clean = c.clean;
      let title = s.title;
      if (/招募|合集|全集|字幕组|字幕社|压制组/i.test(clean)) {
        title = s.title;   // 版本/合集目录名不进入卡片标题
      } else if (clean && clean !== s.title) {
        const rest = clean.startsWith(s.title) ? clean.slice(s.title.length).trim() : clean;
        title = rest ? `${s.title} ${rest}` : s.title;
      }
      let orderLabel = '';
      let seasonIndex = 0;
      if (c.movie) {
        orderLabel = '剧场版';
      } else if (orderKind === '季') {
        if (c.order > 0) { orderLabel = `第${c.order}季`; seasonIndex = c.order; }
      } else {
        partSeq++;
        orderLabel = `第${partSeq}部`;
        seasonIndex = partSeq;
      }
      const sub = {
        ...s,
        id: s.id + '#D' + (i + 1),
        metaKey: i === 0 ? s.id : null,
        inheritMetaKey: s.id,
        seasonLabel: clean || null,
        seasonIndex,
        orderLabel,
        subTitle: clean || null,
        seriesTitle: s.title,
        subdirSplit: true,
        title,
        episodes: c.episodes,
      };
      computeShowStats(sub);
      out.push(sub);
      if (!first) first = sub;
    });
    // 其他子目录里的特典/OP/ED 挂到第一个条目（相对路径仍基于父目录，播放不受影响）
    const extras = s.episodes.filter((ep) => !mainKeys.has(ep.subdir || ''));
    if (first && extras.length) {
      first.episodes = [...first.episodes, ...extras];
      computeShowStats(first);
    }
  }
  return out;
}

/** 同一个发布目录里混了两部不同的番（Yuru Camp 目录里还有 Heya Camp）：
 *  按文件名里的系列名再拆一层；同一系列的季/版本仍留给 splitSeasons 处理。 */
function splitByFileSeries(shows) {
  const fileTitle = (name) => {
    let t = String(name || '').replace(/\.[^.]+$/, '');
    t = t.replace(/^(?:\[[^\]]*\]\s*)+/, '');
    let m = t.match(/^(.+?)\s*\[(\d{1,3})(?:v\d+)?\]/);
    if (!m) m = t.match(/^(.+?)[\s._-]+(\d{1,3})(?:v\d+)?(?:\s|$)/);
    if (!m) return '';
    return m[1].replace(/\[[^\]]*\]/g, ' ').replace(/[._]/g, ' ')
      .replace(/\s+/g, ' ').replace(/[-–—~]+$/, '').trim();
  };
  const norm = (t) => String(t || '').toLowerCase()
    .replace(/[^a-z0-9\u3040-\u30ff\u4e00-\u9fff]/g, '');
  const sameSeries = (a, b) => {
    const na = norm(a), nb = norm(b);
    if (!na || !nb) return true;
    return na === nb || na.includes(nb) || nb.includes(na);
  };
  const out = [];
  for (const s of shows) {
    const mains = (s.episodes || []).filter((e) => e.kind === 'main' && e.num != null);
    if (mains.length < 4) { out.push(s); continue; }
    const groups = new Map();
    let titled = 0;
    for (const ep of mains) {
      const title = fileTitle(ep.name || '');
      if (!title) continue;
      titled++;
      const key = norm(title);
      if (!groups.has(key)) groups.set(key, { title, episodes: [] });
      groups.get(key).episodes.push(ep);
    }
    if (titled < mains.length * 0.8) { out.push(s); continue; }
    const clusters = [];
    const small = [];
    for (const g of groups.values()) {
      if (g.episodes.length < 2) { small.push(g); continue; }
      const target = clusters.find((c) => sameSeries(c.title, g.title));
      if (target) target.episodes.push(...g.episodes);
      else clusters.push({ title: g.title, episodes: [...g.episodes] });
    }
    if (clusters.length < 2) { out.push(s); continue; }
    // 只拆标题确实不同的组；同系列季名已经在上面的 sameSeries 合并
    const biggest = clusters.slice().sort((a, b) => b.episodes.length - a.episodes.length)[0];
    for (const g of small) biggest.episodes.push(...g.episodes);
    const parentSeries = String(s.seriesTitle || s.title || '').trim();
    const used = new Set(clusters.flatMap((c) => c.episodes.map((e) => e.path || e.file)));
    const extras = (s.episodes || []).filter((e) => !used.has(e.path || e.file));
    for (const c of clusters) {
      // 物语系列的章节（Nekomonogatari Kuro/Shiro）仍归到父系列，
      // 方便共用“物语系列 第二季”的封面；其他混装番（Heya Camp/Yuru Camp）保持独立
      const arcOfParent = /物语|monogatari/i.test(parentSeries) && /物语|monogatari/i.test(c.title);
      const sub = {
        ...s,
        id: s.id + '#F' + (clusters.indexOf(c) + 1),
        metaKey: null,
        inheritMetaKey: null,
        seasonLabel: null,
        seasonIndex: 0,
        orderLabel: '',
        subTitle: c.title,
        seriesTitle: arcOfParent ? parentSeries : c.title,
        subdirSplit: true,
        fileSplit: true,
        independent: true,
        title: c.title,
        episodes: [...c.episodes],
      };
      computeShowStats(sub);
      out.push(sub);
    }
    for (const ep of extras) {
      const key = norm(ep.name || '');
      const target = clusters.find((c) => key.includes(norm(c.title))) || biggest;
      const sub = out[out.length - clusters.length + clusters.indexOf(target)];
      sub.episodes.push(ep);
      computeShowStats(sub);
    }
  }
  return out;
}

/** TV 与剧场版/OVA 分开：同一部里有正片和剧场版/多个 OVA 时，拆成独立卡片 */
function splitByKind(shows) {
  const out = [];
  for (const s of shows) {
    const main = s.episodes.filter((e) => e.kind === 'main');
    const movies = s.episodes.filter((e) => e.kind === 'movie');
    const ovas = s.episodes.filter((e) => e.kind === 'ova');
    const rest = s.episodes.filter((e) => !['main', 'movie', 'ova'].includes(e.kind));
    if (main.length && movies.length) {
      const tv = { ...s, episodes: [...main, ...rest] };
      computeShowStats(tv);
      out.push(tv);
      const mv = {
        ...s, id: s.id + '#M', metaKey: null, inheritMetaKey: null, kindSplit: true, subdirSplit: false,
        title: (s.seriesTitle || s.title) + ' 剧场版', seriesTitle: s.seriesTitle || s.title,
        orderLabel: '剧场版', seasonLabel: null, episodes: movies,
      };
      computeShowStats(mv);
      out.push(mv);
      continue;
    }
    if (main.length && ovas.length >= 2) {
      const tv = { ...s, episodes: [...main, ...rest] };
      computeShowStats(tv);
      out.push(tv);
      const ov = {
        ...s, id: s.id + '#O', metaKey: null, inheritMetaKey: null, kindSplit: true, subdirSplit: false,
        title: (s.seriesTitle || s.title) + ' OVA/SP', seriesTitle: s.seriesTitle || s.title,
        orderLabel: 'OVA/SP', seasonLabel: null, episodes: ovas,
      };
      computeShowStats(ov);
      out.push(ov);
      continue;
    }
    out.push(s);
  }
  return out;
}

/** 同一系列、同一季的多个版本（字幕组/合集）按集号重叠合并成一张卡 */
function mergeVersionShows(shows) {
  const CN = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10 };
  const seasonNum = (s) => {
    if (s.seasonIndex > 0) return s.seasonIndex;
    const t = String(s.orderLabel || s.seasonLabel || '');
    const cn = t.match(/第\s*([一二三四五六七八九十\d]+)\s*[季部]/);
    if (cn) return CN[cn[1]] || Number(cn[1]) || 0;
    const sn = t.match(/[Ss](\d{1,2})(?![0-9])|Season\s*(\d{1,2})/i);
    if (sn) return Number(sn[1] || sn[2]) || 0;
    return 0;
  };
  const groups = new Map();
  for (const s of shows) {
    // 用“系列名 + 归一化季号”分组：第一季/第1季 视为同一季
    const key = [String(s.seriesTitle || s.title || '').trim(), seasonNum(s)].join('\u0001');
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(s);
  }
  const out = [];
  for (const arr of groups.values()) {
    if (arr.length < 2) { out.push(...arr); continue; }
    const merged = [];
    const versionish = /合集|全集|招募|字幕|Fin|Plus|TV\+?剧场版/i;
    for (const s of arr) {
      const nums = (show) => new Set(show.episodes.filter((e) => e.kind === 'main' && e.num != null).map((e) => e.num));
      const sn = nums(s);
      const normTitle = (t) => String(t || '')
        .replace(/剧场版|劇場版|OVA\/?SP/gi, '')
        .replace(/[\s\p{P}\p{S}]/gu, '').toLowerCase();
      let target = null;
      for (const m of merged) {
        const mn = nums(m);
        let inter = 0;
        for (const n of sn) if (mn.has(n)) inter++;
        const union = mn.size + sn.size - inter || 1;
        if (inter / union >= 0.6) {
          // 集号重叠不等于同一版本：猫物语（黑/白）都从 01 开始，不能合并
          const ta = normTitle(m.title), tb = normTitle(s.title);
          const sameOrVersion = !ta || !tb || ta === tb || ta.includes(tb) || tb.includes(ta)
            || versionish.test(String(m.title) + ' ' + String(s.title));
          if (!sameOrVersion) continue;
          target = m; break;
        }
        // 同名剧场版/OVA（例如同一部电影的两个版本）也合并
        if (m.orderLabel === s.orderLabel && /剧场版|OVA\/SP/.test(m.orderLabel || '')
          && normTitle(m.title) && normTitle(m.title) === normTitle(s.title)) {
          target = m; break;
        }
      }
      if (target) {
        target.episodes.push(...s.episodes);
        // 标题优先用更干净、更短的那个（避免“招募翻译/合集”长版本名）
        if (s.title.length < target.title.length && !/招募|合集|字幕组/i.test(s.title)) target.title = s.title;
        if (!target.metaKey && s.metaKey) { target.metaKey = s.metaKey; target.inheritMetaKey = s.inheritMetaKey; }
        computeShowStats(target);
      } else {
        merged.push({ ...s });
      }
    }
    out.push(...merged);
  }
  return out;
}

/** 按季拆分：同一目录里同时存在"第二季及以上"和第一季的文件时，拆成多个条目 */
function splitSeasons(shows) {
  const out = [];
  for (const s of shows) {
    // 标题本身已经带季（如“欢迎来到实力至上主义教室 第四季”“赛马娘 第二季”）
    // 不要再拆，否则会出现“第四季 第二季”这种叠加条目
    if (/(第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|\d(?:nd|rd|th)\s*[Ss]eason)/.test(s.title || '')) {
      out.push(s);
      continue;
    }
    // 按季标识分组（无标识视为第一季）
    const seasons = new Map();
    for (const ep of s.episodes) {
      const key = ep.season || 'S1';
      if (!seasons.has(key)) seasons.set(key, []);
      seasons.get(key).push(ep);
    }
    const mainCount = (eps) => eps.filter((e) => e.kind === 'main' || e.kind === 'movie').length;
    const valid = [...seasons.entries()].filter(([, eps]) => mainCount(eps) >= 2);
    const hasLater = valid.some(([k]) => /^S(\d+)$/.test(k) && +k.slice(1) >= 2);
    if (!hasLater || valid.length < 2) { out.push(s); continue; }

    // 拆分为多个条目：只有第一季继承父条目的元数据/封面，后续季单独匹配
    valid.sort(([a], [b]) => Number(String(a).replace(/\D/g, '')) - Number(String(b).replace(/\D/g, '')));
    for (let i = 0; i < valid.length; i++) {
      const [key, eps] = valid[i];
      const name = SEASON_CN[key] || key.replace('S', '第') + '季';
      const sub = {
        ...s,
        id: s.id + '#' + key,
        metaKey: i === 0 ? s.id : null,
        seasonLabel: name,
        seasonIndex: i + 1,
        orderLabel: name,
        subTitle: name,
        seriesTitle: s.seriesTitle || s.title,
        title: (/招募|合集|全集|字幕组|字幕社|压制组/i.test(s.title)
          ? (s.seriesTitle || s.title)
          : s.title) + ' ' + name,
        episodes: eps,
      };
      computeShowStats(sub);
      out.push(sub);
    }
    // 未归入任何有效季的零散文件（一般是没有季标识的特典）→ 附到第一个季的条目
    const usedKeys = new Set(valid.map(([k]) => k));
    const leftovers = s.episodes.filter((ep) => !usedKeys.has(ep.season || 'S1'));
    if (leftovers.length) {
      const firstKey = valid[0][0];
      const target = out.find((x) => x.id === s.id + '#' + firstKey);
      if (target) {
        target.episodes = [...target.episodes, ...leftovers];
        computeShowStats(target);
      }
    }
  }
  return out;
}

function enrichProgress(lib) {
  if (!lib || !Array.isArray(lib.shows)) return lib;
  const ctx = loadProgressCtx();
  for (const s of lib.shows) {
    // 每集：进度 + 内容类型 + 片源版本 + 来源版本标签（发布组 + 季）
    for (const ep of s.episodes) {
      Object.assign(ep, getProgress(ep.path, ctx));
      const fname = ep.name || path.basename(ep.file || '');
      ep.kind = classifyEpisode(fname, path.dirname(ep.path || ep.file || s.dir));
      ep.ver = detectVersion(fname, ep.file || s.dir);
      const lbl = sourceLabel(ep.file || fname);
      ep.src = lbl ? lbl.raw : null;
      ep.srcCn = lbl && lbl.raw ? ((GROUPS[lbl.raw] && GROUPS[lbl.raw].cn) || lbl.raw) : null;
      ep.season = lbl ? lbl.season : '';
      // 子目录名（用于把同一目录下的不同季/物语系列拆成独立条目）
      // 优先找带季标识的目录层级（如 .../全集/第一季/xx.mkv），否则用第一层目录
      const rel = String(ep.file || '');
      const dirs = rel.split(/[\\/]+/).slice(0, -1).filter(Boolean);
      // 取最深一层的季标识目录，避免合集目录名里的“第一季、第二季”干扰
      const seasonSeg = [...dirs].reverse().find((d) => /第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|Season\s*\d+|剧场版|劇場版/.test(d));
      ep.subdir = seasonSeg || dirs[0] || '';
    }
    computeShowStats(s);
  }
  // 同一目录下按一级子目录拆条目（物语系列/轻音少女/辉夜大小姐等）
  lib.shows = splitBySubdirs(lib.shows);
  // 同一发布目录里混了不同番（Yuru Camp + Heya Camp）时按文件名标题拆开
  lib.shows = splitByFileSeries(lib.shows);
  // 再按文件名里的季标识拆分（同一子目录内混放多季的情况）
  lib.shows = splitSeasons(lib.shows);
  // TV 与剧场版/OVA 分开
  lib.shows = splitByKind(lib.shows);
  // 同一季不同版本（字幕组/合集）合并回一张卡
  lib.shows = mergeVersionShows(lib.shows);
  // 标记"多季混放在同一目录"的条目（供前端显示「按季整理」按钮；按子目录拆的不用整理）
  const tidySet = new Set();
  for (const s of lib.shows) if (s.seasonLabel && !s.subdirSplit && !s.kindSplit) tidySet.add(s.metaKey || s.id);
  const seasonDirRe = /(^|[\\/])第[一二三四五六七八九十\d]+季([\\/]|$)/;
  for (const s of lib.shows) {
    const flagged = tidySet.has(s.id) || (s.metaKey ? tidySet.has(s.metaKey) : false);
    // 已经全部在「第一季/第二季」等子目录里的，不再提示整理
    const organized = s.episodes.length > 0 && s.episodes.every((ep) => seasonDirRe.test(ep.path || ''));
    s.canTidySeasons = flagged && !organized;
  }
  lib.shows.sort((a, b) => (b.lastAt || 0) - (a.lastAt || 0));
  lib.stats = {
    shows: lib.shows.length,
    episodes: lib.shows.reduce((n, x) => n + x.primaryCount, 0),
    extras: lib.shows.reduce((n, x) => n + (x.extraCount || 0), 0),
    watching: lib.shows.filter((x) => x.watchedCount > 0 && x.finishedCount < x.primaryCount).length,
  };
  return lib;
}

// ================= 扫描 =================
const SCAN = { running: false, done: 0, total: 0, current: '', lastDone: 0, mode: 'quick', targets: [], startedAt: 0, summary: null, error: null };

// SSE：播放进度/库变化时主动推给页面，页面就地增量更新（无需等 20 秒轮询）
const SSE_CLIENTS = new Set();
function broadcastSSE(event, data) {
  if (!SSE_CLIENTS.size) return;
  const payload = `event: ${event}\ndata: ${JSON.stringify(data || {})}\n\n`;
  for (const client of SSE_CLIENTS) {
    try { client.write(payload); } catch { SSE_CLIENTS.delete(client); }
  }
}
const dirKey = (dir) => path.resolve(dir).toLowerCase();
const withinDir = (dir, base) => dirKey(dir) === dirKey(base) || dirKey(dir).startsWith(dirKey(base) + path.sep);

function scanRootFor(dir) {
  if (typeof dir !== 'string' || !path.isAbsolute(dir) || dir.includes('\0')) return null;
  return CFG.roots.find((r) => withinDir(dir, r.path));
}

function scanOptions(opts = {}) {
  if (!opts || typeof opts !== 'object' || Array.isArray(opts)) throw new Error('扫描参数必须是对象');
  const mode = opts.mode === undefined ? 'quick' : opts.mode;
  if (!['quick', 'smart', 'deep'].includes(mode)) throw new Error('未知扫描模式');
  for (const key of ['roots', 'dirs']) {
    if (opts[key] !== undefined && (!Array.isArray(opts[key]) || opts[key].some((v) => typeof v !== 'string'))) throw new Error(key + ' 必须是字符串数组');
  }
  const all = opts.roots === undefined && opts.dirs === undefined;
  const roots = all ? [...CFG.roots] : [...new Set(opts.roots || [])].map((name) => {
    const root = CFG.roots.find((r) => r.name === name);
    if (!root) throw new Error('未知根目录：' + name);
    return root;
  });
  const dirs = [...new Map((opts.dirs || []).map((dir) => {
    if (!scanRootFor(dir)) throw new Error('目录不在允许的根目录内：' + dir);
    return [dirKey(dir), path.resolve(dir)];
  })).values()].filter((dir) => !roots.some((r) => withinDir(dir, r.path)));
  if (!roots.length && !dirs.length) throw new Error('请至少选择一个扫描目标');
  return { mode, roots, dirs };
}

/** 只按 id 去重；同标题/同目录的不同版本是合法条目，不能合并 */
function dedupeShows(shows) {
  const seenIds = new Set();
  const out = [];
  for (const s of shows || []) {
    if (!s) continue;
    const id = String(s.id || '');
    if (id && seenIds.has(id)) continue;
    if (id) seenIds.add(id);
    out.push(s);
  }
  return out;
}

/** 同一 Bangumi 条目下的重复版本（如 Steins;Gate 0 的合集目录 + 第二季目录）合并成一张卡。
 *  物语第二季多个章节共用封面、终物语上/下共用条目，集号不重叠或标题带上下部标记，不合并。 */
function mergeSameBgmDuplicates(shows, meta) {
  const groups = new Map();
  for (const s of shows || []) {
    if (!s) continue;
    const m = meta[s.id];
    if (!m || !m.bgmId) continue;
    const key = String(m.bgmId);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(s);
  }
  const removed = new Set();
  const numSet = (s) => new Set((s.episodes || [])
    .filter((e) => e.num != null).map((e) => Number(e.num)));
  const nameSet = (s) => new Set((s.episodes || [])
    .map((e) => String(e.name || '').toLowerCase().replace(/\[[^\]]*\]/g, '').trim()).filter(Boolean));
  const directional = (s) => /[上下前后]|第[一二三四五六七八九十\d]+[部章]|part\s*\d|[ⅠⅡⅢⅣ]|season\s*\d/i
    .test(String(s.subTitle || '') + ' ' + String(s.title || ''));
  for (const arr of groups.values()) {
    if (arr.length < 2) continue;
    for (let i = 0; i < arr.length; i++) {
      for (let j = i + 1; j < arr.length; j++) {
        const a = arr[i], b = arr[j];
        if (removed.has(a.id) || removed.has(b.id)) continue;
        let na = numSet(a), nb = numSet(b);
        if (!na.size || !nb.size) { na = nameSet(a); nb = nameSet(b); }
        if (!na.size || !nb.size) continue;
        let inter = 0;
        for (const n of na) if (nb.has(n)) inter++;
        const union = na.size + nb.size - inter || 1;
        // 同一 bgmId 下，短版本是长版本的真子集（6 集先行版 vs 12 集全集）：
        // Jaccard 只有 0.5，但仍然应该合并成一张卡。
        const subset = inter === Math.min(na.size, nb.size) && Math.min(na.size, nb.size) >= 2;
        if (inter / union < 0.7 && !subset) continue;
        const oa = String(a.orderLabel || '').trim();
        const ob = String(b.orderLabel || '').trim();
        const ta = normPlain(a.title), tb = normPlain(b.title);
        const versionWords = /合集|全集|招募|字幕|Fin|Plus|TV\+?剧场版/i.test(String(a.title) + ' ' + String(b.title));
        const commonBase = (() => {
          let i = 0;
          while (i < ta.length && i < tb.length && ta[i] === tb[i]) i++;
          return i >= 4;
        })();
        const chapterBlob = `${a.title || ''} ${b.title || ''} ${a.subTitle || ''} ${b.subTitle || ''}`;
        const specialChapter = /总集篇|総集編|recap|特别篇|特別篇|OVA|OAD|剧场版|劇場版/i.test(chapterBlob);
        // 黑/白、Kuro/Shiro、前后篇这类是不同章节，即使集号是子集也不能合并
        const chapterDiff = /黑|白|Kuro|Shiro|前篇|后篇|上篇|下篇|上卷|下卷|第[一二三四五六七八九十\d]+[部章]|part\s*\d/i.test(chapterBlob);
        const mergable = ta === tb || ta.includes(tb) || tb.includes(ta)
          || ((!oa && ob) || (!ob && oa)) && commonBase
          || versionWords
          || (subset && oa === ob && !specialChapter && !chapterDiff && !directional(a) && !directional(b));
        if (!mergable || (directional(a) && directional(b))) continue;
        let keep = (!oa && ob) ? b : a;
        // 同一条目下优先保留集数多的卡，避免标题/封面被 6 集先行版带走
        if (oa === ob && na.size < nb.size) keep = b;
        const drop = keep === a ? b : a;
        const epKey = (e) => {
          const kind = e.kind || '';
          if ((kind === 'main' || kind === 'ova') && e.num != null) return `${kind}:${e.num}`;
          return `${kind}:${String(e.name || e.file || '').toLowerCase()
            .replace(/\[[^\]]*\]/g, '').replace(/\s+/g, ' ').trim()}`;
        };
        // 只有“严格子集 + 来源不同”的先行版才保留双版本（6 集先行版 + 12 集全集）；
        // 两个完整同集号版本仍按 kind:num 去重，避免整库重复计数。
        const subsetStrict = subset && Math.min(na.size, nb.size) <= Math.max(na.size, nb.size) * 0.75;
        const srcOf = (s) => new Set((s.episodes || [])
          .filter((e) => e.kind === 'main' && e.src).map((e) => e.src));
        const sa = srcOf(a), sb = srcOf(b);
        const diffSrc = !sa.size || !sb.size
          || [...sa].some((x) => !sb.has(x)) || [...sb].some((x) => !sa.has(x));
        const keepBothVersions = subsetStrict && diffSrc;
        const seen = new Set((keep.episodes || []).map((e) => keepBothVersions
          ? (e.path || e.file || e.name)
          : epKey(e)));
        for (const e of drop.episodes || []) {
          const key = keepBothVersions ? (e.path || e.file || e.name) : epKey(e);
          if (key && !seen.has(key)) { keep.episodes.push(e); seen.add(key); }
        }
        computeShowStats(keep);
        removed.add(drop.id);
      }
    }
  }
  return (shows || []).filter((s) => s && !removed.has(s.id));
}

/** Bangumi 没有给 OVA/SP/剧场版单独立项时，把 kindSplit 卡并回 TV 正片。
 *  有独立 bgmId 的（游戏三人娘 OAD、摇曳露营剧场版）继续单独显示。 */
function mergeOrphanKindSplits(shows, meta) {
  const byId = new Map((shows || []).map((s) => [s.id, s]));
  const removed = new Set();
  for (const s of (shows || []).slice()) {
    if (!s.kindSplit || !/OVA\/SP|剧场版/.test(s.orderLabel || '')) continue;
    const baseId = String(s.id).replace(/#[OM]$/, '');
    const tv = byId.get(baseId);
    if (!tv || tv === s) continue;
    const mKind = meta[s.id];
    const mTv = meta[tv.id] || (tv.metaKey ? meta[tv.metaKey] : null);
    const distinct = mKind && mKind.bgmId && (!mTv || String(mKind.bgmId) !== String(mTv.bgmId));
    if (distinct) continue;
    const seen = new Set((tv.episodes || []).map((e) => e.path || e.file));
    for (const e of s.episodes || []) {
      const key = e.path || e.file;
      if (key && !seen.has(key)) { tv.episodes.push(e); seen.add(key); }
    }
    computeShowStats(tv);
    removed.add(s.id);
  }
  return (shows || []).filter((s) => s && !removed.has(s.id));
}

/** 仅替换已完成的范围；保留其他条目的内容和顺序，临时文件落盘后原子替换。 */
function writeLib(shows, scope, missingRoots) {
  const old = fs.existsSync(LIB_FILE) ? JSON.parse(fs.readFileSync(LIB_FILE, 'utf8')) : { shows: [], missingRoots: [] };
  const matches = (s) => scope.roots.includes(s.root) || scope.dirs.some((dir) => dirKey(s.dir) === dirKey(dir));
  const merged = [];
  let inserted = false;
  for (const s of old.shows) {
    if (!matches(s)) merged.push(s);
    else if (!inserted) { merged.push(...shows); inserted = true; }
  }
  if (!inserted) merged.push(...shows);
  const deduped = dedupeShows(merged);
  const lib = {
    ...old, generated: Date.now(), missingRoots,
    stats: {
      shows: deduped.length,
      episodes: deduped.reduce((s, x) => s + x.episodes.length, 0),
      watching: deduped.filter((x) => x.watchedCount > 0 && x.finishedCount < x.episodes.length).length,
    },
    shows: deduped,
  };
  delete lib.partial;
  const tmp = LIB_FILE + '.tmp';
  const fd = fs.openSync(tmp, 'w');
  try { fs.writeFileSync(fd, JSON.stringify(lib, null, 1)); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
  if (fs.existsSync(LIB_FILE)) {
    // 备份本身也原子替换，进程中断时不会破坏上一份备份。
    fs.copyFileSync(LIB_FILE, LIB_FILE + '.bak.tmp');
    fs.renameSync(LIB_FILE + '.bak.tmp', LIB_FILE + '.bak');
  }
  fs.renameSync(tmp, LIB_FILE);
  return lib;
}

const fileSignature = (files) => JSON.stringify(files.map((f) => [dirKey(f.path), f.size]).sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
function validScan(scan, dir) {
  return scan && scan.dir === dir && scan.depth === CFG.maxDepth && Array.isArray(scan.flatFiles) && Array.isArray(scan.subdirs) && Array.isArray(scan.deepFiles) && scan.deepFiles.every((f) => typeof f.path === 'string' && Number.isFinite(f.size) && withinDir(f.path, dir));
}

/** 能否直接信任缓存（连目录都不读）：指纹有效 且 上次完整递归还在信任期内。
 *  信任期按目录名错峰到 0.6~1.4 倍，避免所有番剧在同一次扫描里一起过期、那一次特别慢。 */
function cacheFresh(scan, dir) {
  if (!validScan(scan, dir) || !Number.isFinite(scan.verifiedAt)) return false;
  let h = 7;
  for (let i = 0; i < dir.length; i++) h = (h * 31 + dir.charCodeAt(i)) % 9973;
  return (Date.now() - scan.verifiedAt) < CFG.verifyMs * (0.6 + 0.8 * (h / 9973));
}

async function scanDirectory(dir, cached, mode, listed) {
  const items = listed || await readScanDir(dir);
  const flatFiles = items.filter((i) => !i.directory && isVideo(i.name)).map((i) => ({ name: i.name, size: i.size }));
  const subdirs = items.filter(scanSubdir).map((i) => ({ name: i.name, mtimeMs: i.mtimeMs }));
  // 复用缓存的两个前提：指纹一致（直属视频名 + 子目录名），且上次完整递归还在信任期内。
  // 本挂载目录的 mtime 在"新增文件"时不变，所以只能比名字；子目录内部的变化靠信任期兜底。
  const trusted = !!cached && validScan(cached, dir) && Number.isFinite(cached.verifiedAt) && (Date.now() - cached.verifiedAt) < CFG.verifyMs;
  const sameNames = trusted
    && JSON.stringify(flatFiles) === JSON.stringify(cached.flatFiles)
    && JSON.stringify(subdirs.map((s) => s.name)) === JSON.stringify(cached.subdirs.map((s) => s.name));
  let deepFiles = [];
  if (mode === 'smart' && sameNames) {
    deepFiles = cached.deepFiles.map((f) => ({ path: f.path, size: f.size }));
  } else {
    await findVideos(dir, CFG.maxDepth, items, deepFiles);
  }
  return { dir, depth: CFG.maxDepth, at: Date.now(), verifiedAt: (mode === 'smart' && sameNames) ? cached.verifiedAt : Date.now(), flatFiles, subdirs, deepFiles };
}

/** 保持原有单文件目录合并判定；合并条目额外保留各直属目录的独立指纹。 */
async function scanWholeRoot(root, oldShows, mode, ctx) {
  const items = await readScanDir(root.path);
  const rootFiles = items.filter((i) => !i.directory && isVideo(i.name)).map((i) => path.join(root.path, i.name));
  const dirs = items.filter(scanSubdir);
  SCAN.total += dirs.length;
  const rootShow = oldShows.find((s) => dirKey(s.dir) === dirKey(root.path));
  const collected = [];
  for (const d of dirs) {
    SCAN.current = `${root.name} / ${d.name}`;
    const dir = path.join(root.path, d.name);
    const old = oldShows.find((s) => dirKey(s.dir) === dirKey(dir));
    const cached = old ? old.scan : rootShow && rootShow.scan && (rootShow.scan.children || []).find((s) => s.dir === dir);
    // 快速模式：指纹仍新鲜就整部复用，连目录都不读（新增、超期、无指纹的照常完整读）
    const scan = (mode === 'quick' && cacheFresh(cached, dir))
      ? { ...cached, at: Date.now() }
      : await scanDirectory(dir, cached, mode === 'quick' ? 'smart' : mode);
    SCAN.done++;
    const files = scan.deepFiles.map((f) => f.path);
    if (files.length) collected.push({ name: d.name, dir, files, scan });
  }
  const isSingle = (c) => {
    if (c.files.length !== 1) return false;
    const base = path.basename(c.files[0]);
    const noExt = base.replace(/\.[^.]+$/, '');
    const dn = c.name.toLowerCase(), fn = noExt.toLowerCase(), bn = base.toLowerCase();
    return dn === fn || dn === bn || fn.startsWith(dn) || dn.startsWith(fn);
  };
  const singles = collected.filter(isSingle);
  const normals = collected.filter((c) => !isSingle(c));
  const mergeSingles = singles.length >= 2 || (singles.length === 1 && rootFiles.length > 0);
  const showJobs = [];
  const flatFiles = items.filter((i) => !i.directory && isVideo(i.name)).map((i) => ({ name: i.name, size: i.size }));
  const rootScan = {
    dir: root.path, depth: CFG.maxDepth, at: Date.now(), flatFiles,
    subdirs: items.filter(scanSubdir).map((i) => ({ name: i.name, mtimeMs: i.mtimeMs })),
    deepFiles: flatFiles.map((f) => ({ path: path.join(root.path, f.name), size: f.size })),
    children: mergeSingles ? singles.map((c) => c.scan) : [],
  };
  if (mergeSingles) {
    const merged = [...rootFiles, ...singles.flatMap((c) => c.files)];
    rootScan.deepFiles.push(...singles.flatMap((c) => c.scan.deepFiles));
    if (merged.length) showJobs.push({ title: root.name, dir: root.path, files: merged, scan: rootScan });
  } else {
    if (rootFiles.length) showJobs.push({ title: root.name, dir: root.path, files: rootFiles, scan: rootScan });
    for (const c of singles) showJobs.push({ title: cleanTitle(c.name), dir: c.dir, files: c.files, scan: c.scan });
  }
  for (const c of normals) showJobs.push({ title: cleanTitle(c.name), dir: c.dir, files: c.files, scan: c.scan });
  return showJobs.map((job) => ({ ...buildShow({ ...job, tag: root.tag, root: root.name, ctx }), scan: job.scan }));
}

async function scanLibrary(opts = {}) {
  if (SCAN.running) return null;
  const { mode, roots, dirs } = scanOptions(opts);
  Object.assign(SCAN, { running: true, done: 0, total: 0, current: '', mode, targets: [...roots.map((r) => r.name), ...dirs], startedAt: Date.now(), summary: null, error: null });
  const summary = { mode, targets: SCAN.targets, ms: 0, checked: 0, changed: 0, added: 0, removed: 0 };
  const ctx = loadProgressCtx();
  const errors = [];
  let lib = readJson(LIB_FILE, { shows: [], missingRoots: [] });
  let missingRoots = [...(lib.missingRoots || [])];
  const commit = (shows, scope) => {
    const previous = lib.shows.filter((s) => scope.roots.includes(s.root) || scope.dirs.some((dir) => dirKey(s.dir) === dirKey(dir)));
    const before = new Map(previous.map((s) => [dirKey(s.dir), s]));
    const after = new Set(shows.map((s) => dirKey(s.dir)));
    const changes = { checked: shows.length, changed: 0, added: 0, removed: previous.filter((s) => !after.has(dirKey(s.dir))).length };
    for (const s of shows) {
      const old = before.get(dirKey(s.dir));
      if (!old) changes.added++;
      else {
        const a = old.scan && validScan(old.scan, old.dir) ? old.scan.deepFiles : old.episodes.map((e) => ({ path: e.path }));
        const b = old.scan && validScan(old.scan, old.dir) ? s.scan.deepFiles : s.episodes.map((e) => ({ path: e.path }));
        if (fileSignature(a) !== fileSignature(b) || old.title !== s.title) changes.changed++;
      }
    }
    lib = writeLib(shows, scope, missingRoots);
    for (const key of Object.keys(changes)) summary[key] += changes[key];
  };
  try {
    for (const root of roots) {
      SCAN.current = root.name;
      try {
        const shows = await scanWholeRoot(root, lib.shows, mode, ctx);
        missingRoots = missingRoots.filter((p) => dirKey(p) !== dirKey(root.path));
        commit(shows, { roots: [root.name], dirs: [] });
        log(`扫描 ${root.name} 完成（${shows.length} 部，库内共 ${lib.shows.length} 部）`);
      } catch (e) {
        errors.push(`${root.name}：${e.message}`);
        if (!missingRoots.includes(root.path)) missingRoots.push(root.path);
        log(`保留 ${root.name} 旧数据：${e.message}`);
      }
    }
    for (const dir of dirs) {
      const root = scanRootFor(dir);
      SCAN.current = `${root.name} / ${path.basename(dir)}`;
      try {
        let shows;
        if (dirKey(dir) === dirKey(root.path)) {
          // 根目录条目可能合并了单文件目录，必须继续采用同一个合并判定。
          shows = (await scanWholeRoot(root, lib.shows, mode, ctx)).filter((s) => dirKey(s.dir) === dirKey(dir));
        } else {
          SCAN.total++;
          const old = lib.shows.find((s) => dirKey(s.dir) === dirKey(dir));
          const scan = await scanDirectory(dir, old && old.scan, mode);
          const files = scan.deepFiles.map((f) => f.path);
          shows = files.length ? [{ ...buildShow({ title: cleanTitle(path.basename(dir)), dir, tag: root.tag, root: root.name, files, ctx }), scan }] : [];
          SCAN.done++;
        }
        commit(shows, { roots: [], dirs: [dir] });
      } catch (e) { errors.push(`${dir}：${e.message}`); log(`保留目录旧数据：${e.message}`); }
    }
    log(`扫描完成：${lib.shows.length} 部，用时 ${((Date.now() - SCAN.startedAt) / 1000).toFixed(1)}s`);
    return lib;
  } catch (e) {
    errors.push(e.message);
    log('扫描出错：', e);
    return null;
  } finally {
    summary.ms = Date.now() - SCAN.startedAt;
    Object.assign(SCAN, { running: false, current: '', lastDone: Date.now(), summary, error: errors.length ? errors.join('\n') : null });
    broadcastSSE('library', { at: Date.now(), scan: true });
    if (!process.env.ANIME_LIBRARY_OFFLINE && (summary.added || summary.changed)) setTimeout(() => fetchAllCovers().catch(() => {}), 200);
    if (!process.env.ANIME_LIBRARY_OFFLINE) setTimeout(() => matchSplitShows().catch((e) => log('拆分条目匹配失败：', e && e.message)), 1200);
    if (AI.enabled() && !process.env.ANIME_LIBRARY_OFFLINE) {
      setTimeout(() => aiClassifyPass(Number(process.env.AI_CLASSIFY_LIMIT) || 120)
        .catch((e) => log('[AI] 分类失败：', e && e.message)), 4500);
    }
  }
}

function buildShow({ title, dir, tag, root, files, ctx }) {
  const eps = files.map((f) => {
    const name = path.basename(f);
    let rel = path.relative(dir, f);
    // 子目录里的文件保留相对路径（播放时 dir + file 才拼得对）
    if (!rel || rel.startsWith('..') || path.isAbsolute(rel)) rel = name;
    return { path: f, file: rel, name, num: extractNum(name), ...getProgress(f, ctx) };
  });
  eps.sort((a, b) => {
    if (a.num != null && b.num != null && a.num !== b.num) return a.num - b.num;
    if (a.num != null && b.num == null) return -1;
    if (a.num == null && b.num != null) return 1;
    return (a.name || a.file).localeCompare(b.name || b.file, 'zh-CN', { numeric: true });
  });
  const watchedCount = eps.filter((e) => e.watched).length;
  const finishedCount = eps.filter((e) => e.finished).length;
  const lastAt = Math.max(0, ...eps.map((e) => e.at || 0));
  let current = null;
  const watchedEps = eps.filter((e) => e.watched);
  const latestWatched = watchedEps.filter((e) => e.at).sort((a, b) => (b.at || 0) - (a.at || 0))[0];
  if (latestWatched) current = latestWatched;
  else if (watchedCount > 0) current = eps.find((e) => !e.watched) || null;
  return {
    id: sha1(dir).slice(0, 12),
    title, dir, tag, root,
    epCount: eps.length, watchedCount, finishedCount, lastAt,
    current, episodes: eps,
  };
}

// ================= 网络（Windows 自带 curl，支持代理） =================
function runCurl(args, timeoutMs) {
  return new Promise((resolve) => {
    execFile('curl', args, { maxBuffer: 32 * 1024 * 1024, windowsHide: true, timeout: timeoutMs || 30000 },
      (err, stdout) => resolve({ err: err ? String(err.message) : null, out: stdout || '' }));
  });
}

let PROXY_OK = null;
let PROXY_CHECKED_AT = 0;
const PROXY_TTL = 30 * 1000;       // 30 秒重判一次，代理开/关能较快跟上
const BGM_HOST_TTL = 30 * 1000;

async function detectProxy(force = false) {
  const now = Date.now();
  if (!force && PROXY_OK !== null && now - PROXY_CHECKED_AT < PROXY_TTL) return PROXY_OK;
  const NUL = process.platform === 'win32' ? 'NUL' : '/dev/null';
  // 常见本地代理端口（FlClash 等）；探测尽量快，避免代理关闭时卡住请求
  const candidates = [CFG.proxy, 'http://127.0.0.1:7897', 'http://127.0.0.1:10809'];
  for (const p of [...new Set(candidates)]) {
    // 探测代理本身是否可用，不要用被墙的 api.bgm.tv 当探针
    const r = await runCurl(['-x', p, '-s', '-o', NUL, '-w', '%{http_code}',
      '--connect-timeout', '1', '--max-time', '4', 'https://www.gstatic.com/generate_204'], 6000);
    if (!r.err && /^(204|200|30\d)$/.test(r.out.trim())) {
      if (p !== CFG.proxy) log(`代理端口自动切换：${CFG.proxy} → ${p}`);
      CFG.proxy = p;
      PROXY_OK = true;
      PROXY_CHECKED_AT = now;
      log(`Bangumi 代理（${p}）检测：可用`);
      return true;
    }
  }
  PROXY_OK = false;
  PROXY_CHECKED_AT = now;
  log('Bangumi 代理检测：不可用（走镜像；30 秒后自动重试）');
  return false;
}

let BGM_HOST = null;
let BGM_VIA_PROXY = false;
let BGM_CHECKED = 0;

/** 选择可用的 Bangumi 主机：本地代理+原站 优先；否则社区镜像直连（无需代理） */
async function detectBgmHost(force = false) {
  const now = Date.now();
  if (!force && BGM_HOST && now - BGM_CHECKED < BGM_HOST_TTL) return BGM_HOST;
  const NUL = process.platform === 'win32' ? 'NUL' : '/dev/null';
  // 1) 本地代理 + 原站
  if (await detectProxy(force)) {
    const r = await runCurl(['-x', CFG.proxy, '-s', '-o', NUL, '-w', '%{http_code}',
      '--connect-timeout', '2', '--max-time', '5', 'https://api.bgm.tv/v0/subjects/1'], 8000);
    if (!r.err && /^[23]/.test(r.out.trim())) {
      BGM_HOST = 'https://api.bgm.tv';
      BGM_VIA_PROXY = true;
      BGM_CHECKED = now;
      log('Bangumi：原站（经本地代理）');
      return BGM_HOST;
    }
  }
  // 2) 社区镜像（直连）
  for (const host of (CFG.bgmHosts || []).slice(1)) {
    const r = await runCurl(['--noproxy', '*', '-s', '-o', NUL, '-w', '%{http_code}',
      '--connect-timeout', '2', '--max-time', '5', host + '/v0/subjects/1'], 8000);
    if (!r.err && /^[23]/.test(r.out.trim())) {
      BGM_HOST = host;
      BGM_VIA_PROXY = false;
      BGM_CHECKED = now;
      log(`Bangumi：镜像 ${host}（免代理）`);
      return BGM_HOST;
    }
  }
  BGM_HOST = null;
  BGM_CHECKED = now;
  log('Bangumi：无可用主机（封面用弹弹play 兜底，30 秒后重试）');
  return null;
}

/** Bangumi 请求（GET/POST；原站走代理，镜像直连；失败自动换另一条路重试一次） */
async function bgmRequest(method, urlPath, body) {
  const nullOk = method === 'POST' || method === 'DELETE';
  const build = (host, viaProxy) => {
    const args = [];
    if (viaProxy) args.push('-x', CFG.proxy);
    else args.push('--noproxy', '*');
    args.push('-s', '--compressed', '--max-time', '15',
      '-A', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36',
      '-H', 'Accept-Language: zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7',
      '-H', 'Authorization: Bearer ' + CFG.bangumiToken, '-H', 'Content-Type: application/json');
    if (method === 'POST') args.push('-X', 'POST', '-d', JSON.stringify(body || {}));
    else if (method === 'DELETE') args.push('-X', 'DELETE');
    args.push(host + urlPath);
    return args;
  };
  const run = async (host, viaProxy) => {
    const r = await runCurl(build(host, viaProxy), 25000);
    if (r.err) return null;
    if (!r.out) return nullOk ? {} : null;
    try { return JSON.parse(r.out); } catch { return nullOk ? {} : null; }
  };

  let host = await detectBgmHost();
  if (!host) return null;
  let res = await run(host, BGM_VIA_PROXY);
  if (res !== null) return res;

  // 当前路由失败（多半是代理刚开/刚关）→ 强制重判，换另一条路重试一次
  BGM_HOST = null;
  BGM_CHECKED = 0;
  PROXY_OK = null;
  PROXY_CHECKED_AT = 0;
  host = await detectBgmHost(true);
  if (host) {
    const retry = await run(host, BGM_VIA_PROXY);
    if (retry !== null) return retry;
  }
  // 最后的鉴权/详情镜像（Kazumi 同款思路）：api.bgmapi.com 走代理
  if (await detectProxy()) return run('https://api.bgmapi.com', true);
  return null;
}

// ================= Bangumi 智能匹配 =================
function levenshtein(a, b) {
  const m = a.length, n = b.length;
  if (!m) return n; if (!n) return m;
  let prev = Array.from({ length: n + 1 }, (_, i) => i);
  for (let i = 1; i <= m; i++) {
    const cur = [i];
    for (let j = 1; j <= n; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[n];
}
function longestCommonSubstring(a, b) {
  let best = 0;
  const dp = new Array(b.length + 1).fill(0);
  for (let i = 1; i <= a.length; i++) {
    let prev = 0;
    for (let j = 1; j <= b.length; j++) {
      const tmp = dp[j];
      dp[j] = a[i - 1] === b[j - 1] ? prev + 1 : 0;
      if (dp[j] > best) best = dp[j];
      prev = tmp;
    }
  }
  return best;
}
/** 两串相似度 0~1（含错别字容错） */
function similarity(a, b) {
  a = String(a || '').toLowerCase().replace(/[\s\/\-—~～:：·・,，。.!！?？'"「」《》【】\[\]()（）]/g, '');
  b = String(b || '').toLowerCase().replace(/[\s\/\-—~～:：·・,，。.!！?？'"「」《》【】\[\]()（）]/g, '');
  if (!a || !b) return 0;
  if (a === b) return 1;
  if (a.includes(b) || b.includes(a)) {
    const ratio = Math.min(a.length, b.length) / Math.max(a.length, b.length);
    return 0.72 + ratio * 0.26;
  }
  const maxLen = Math.max(a.length, b.length);
  const dScore = 1 - levenshtein(a, b) / maxLen;
  if (dScore > 0.45) return dScore * 0.88;
  const lcs = longestCommonSubstring(a, b);
  return Math.min(0.6, (lcs / maxLen) * 0.75);
}

/** 生成多个搜索关键词（应对标题带副标题 / 别名 / 尾巴注释） */
function buildQueries(title) {
  const qs = [];
  const push = (s) => { s = (s || '').trim(); if (s && s.length >= 2 && !qs.includes(s)) qs.push(s); };
  // 1) 去掉常见尾部杂项（TV+劇場版 / 全XX話 / 特典 / CDx25 / Scans 等）
  push(title
    .replace(/(TV\+?劇場版|全\d+[話话集]|CDx?\d+|Scans?|chap\w*\)?|特典|OVA|OAD|BDRip|WEB-?Rip|合集)/gi, ' ')
    .replace(/[+＋]/g, ' ').replace(/[()（）]/g, '').replace(/\s+/g, ' ').trim());
  // 2) 去掉括号注释
  push(title.replace(/[(（【\[].*?[)）】\]]/g, ' ').replace(/(等更好的字幕|等更好的|未完待续)$/g, '').replace(/\s+/g, ' ').trim());
  // 3) 首词
  push(title.split(/[\s]/)[0]);
  // 4-6) 依次缩短（对错别字/长标题的兜底）
  if (title.length > 8) push(title.slice(0, 8));
  if (title.length > 5) push(title.slice(0, 5));
  if (title.length > 4) push(title.slice(0, 4));
  push(title.trim());
  return qs.filter((x) => x.length >= 2).slice(0, 6);
}

const seasonOf = (s) => {
  const cn = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5 };
  let m = String(s || '').match(/第\s*([一二三四五\d]+)\s*[季部]/);
  if (m) return cn[m[1]] || parseInt(m[1], 10) || null;
  m = String(s || '').match(/[Ss]eason\s*(\d)/i) || String(s || '').match(/\b[Ss](\d)\b/);
  if (m) return parseInt(m[1], 10);
  m = String(s || '').match(/\s(\d)\s*$/);
  if (m) return parseInt(m[1], 10);
  return null;
};

/** 在候选中选出最佳匹配 → {pick, score} */
function pickBest(title, list) {
  const wantSeason = seasonOf(title);
  let best = null, bestScore = -1;
  for (const x of list) {
    const names = [x.name_cn, x.name].filter(Boolean);
    let sc = 0;
    for (const n of names) sc = Math.max(sc, similarity(title, n));
    const candSeason = seasonOf(x.name_cn || x.name || '');
    if (wantSeason && candSeason && wantSeason !== candSeason) sc -= 0.3;
    if (!wantSeason && candSeason && candSeason > 1) sc -= 0.08;
    if (sc > bestScore) { bestScore = sc; best = x; }
  }
  return { pick: best, score: Math.max(0, bestScore) };
}

/** 官方 legacy 搜索（直连官方，经代理；不要经过 bgmRequest，避免镜像/路由把搜索结果吞掉） */
async function splitBgmSearch(keyword) {
  if (!(await detectProxy())) return [];
  for (const host of ['https://api.bgm.tv', 'https://api.bgmapi.com']) {
    const args = ['-x', CFG.proxy, '-s', '--compressed', '--max-time', '15',
      '-A', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36',
      '-H', 'Accept-Language: zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7',
      host + '/search/subject/' + encodeURIComponent(keyword) +
      '?type=2&responseGroup=medium&max_results=6'];
    const r = await runCurl(args, 25000);
    if (r.err || !r.out) continue;
    try {
      const j = JSON.parse(r.out);
      if (j && Array.isArray(j.list) && j.list.length) return j.list;
    } catch {}
  }
  return [];
}

async function bgmSearch(keyword) {
  return splitBgmSearch(keyword);
}

async function downloadCover(showId, imgUrl) {
  if (!imgUrl) return null;
  const name = sha1(showId + imgUrl).slice(0, 16) + '.jpg';
  const target = path.join(COVERS_DIR, name);
  // 无代理时把原站图片域替换成镜像图片域（lain.bgm.tv → lain.bangumi.vip）
  let url = imgUrl;
  if (!BGM_VIA_PROXY && /lain\.bgm\.tv/.test(url)) {
    url = url.replace('lain.bgm.tv', CFG.bgmImgHost || 'lain.bangumi.vip');
  }
  const args = [];
  if (BGM_VIA_PROXY) args.push('-x', CFG.proxy);
  else args.push('--noproxy', '*');
  args.push('-sL', '--compressed', '--max-time', '30', '-o', target, url);
  const r = await runCurl(args, 40000);
  if (!r.err && fs.existsSync(target) && fs.statSync(target).size > 1000) return name;
  // 图片域名被墙时走 wsrv.nl 图片代理（Kazumi 同款兜底）
  if (/lain\.bgm\.tv|lain\.bangumi\.vip|api\.bgm\.tv/.test(imgUrl)) {
    const raw = imgUrl.replace(/^https?:\/\//, '');
    const wsrv = 'https://wsrv.nl/?url=' + encodeURIComponent(raw);
    const args2 = [];
    if (await detectProxy()) args2.push('-x', CFG.proxy);
    else args2.push('--noproxy', '*');
    args2.push('-sL', '--compressed', '--max-time', '30', '-o', target, wsrv);
    const r2 = await runCurl(args2, 40000);
    if (!r2.err && fs.existsSync(target) && fs.statSync(target).size > 1000) return name;
  }
  return null;
}

/** 智能匹配 + 下载封面，写入 meta */
async function fetchFromBangumi(show, meta, searchTitle, minScore) {
  const queries = buildQueries(searchTitle || show.title);
  let result = null;
  for (const q of queries.slice(0, 4)) {
    const list = await bgmSearch(q);
    if (!list.length) continue;
    const { pick, score } = pickBest(show.title, list);
    if (pick && (!result || score > result.score)) result = { pick, score, query: q };
    if (result && result.score >= CFG.matchAuto) break;
  }
  if (!result || !result.pick) return false;
  const { pick, score, query } = result;
  // 严格模式（拆分条目自动匹配）要求更高相似度，宁可留空也不显示错封面
  if (score < (minScore || CFG.matchConfirm)) return false;
  // 拉详情（v0 接口）：拿准确的 date 和 tags（搜索结果里这两项常为空/缺失）
  const detail = await bgmRequest('GET', `/v0/subjects/${pick.id}`);
  const img = pick.images && (pick.images.large || pick.images.common || pick.images.medium);
  const mk = show.id;
  const cover = await downloadCover(mk, img);
  meta[mk] = {
    source: 'bangumi',
    bgmId: pick.id,
    title: pick.name_cn || pick.name,
    nameJp: pick.name,
    cover,
    rating: pick.rating && pick.rating.score ? pick.rating.score : null,
    date: (detail && detail.date) || pick.air_date || null,
    tags: detail && Array.isArray(detail.tags) ? detail.tags.slice(0, 15).map((t) => t.name) : [],
    url: `https://bgm.tv/subject/${pick.id}`,
    matchScore: Math.round(score * 100) / 100,
    matchQuery: query,
    needConfirm: score < CFG.matchAuto,
  };
  writeJson(META_FILE, meta);
  log(`Bangumi：${show.title} → ${meta[mk].title}（相似 ${score.toFixed(2)}${meta[mk].needConfirm ? '，待确认' : ''}）${cover ? ' ✓' : ''}`);
  return true;
}

/** 弹弹play 兜底 */
async function fetchFromDanmaku(show, meta) {
  const url = `${CFG.danmakuApi}/api/v2/search/anime?keyword=${encodeURIComponent(show.title)}`;
  let j = null;
  try { j = await (await fetch(url, { headers: { 'User-Agent': 'anime-library/1.0' } })).json(); } catch { return; }
  const list = Array.isArray(j.animes) ? j.animes : [];
  const mk = show.id;
  if (!list.length) { meta[mk] = { ...(meta[mk] || {}), tried: show.title, noresult: true }; writeJson(META_FILE, meta); return; }
  const { pick, score } = pickBest(show.title, list.map((a) => ({ id: a.animeId, name: a.animeTitle, images: { large: a.imageUrl }, rating: { score: a.rating } })));
  if (!pick) return;
  let cover = null;
  if (pick.images && pick.images.large) {
    try {
      const ir = await fetch(pick.images.large, { headers: { 'User-Agent': 'anime-library/1.0' } });
      if (ir.ok) {
        cover = sha1(show.id + pick.images.large).slice(0, 16) + '.jpg';
        fs.writeFileSync(path.join(COVERS_DIR, cover), Buffer.from(await ir.arrayBuffer()));
      }
    } catch {}
  }
  meta[mk] = { source: 'dandanplay', bgmId: pick.id, title: pick.name, cover, rating: pick.rating && pick.rating.score || null, matchScore: Math.round(score * 100) / 100, needConfirm: score < CFG.matchAuto };
  writeJson(META_FILE, meta);
}

let coverRunning = false;
async function fetchMetaForShow(show, meta, searchTitle) {
  const cur = meta[show.id];
  if (cur && cur.cover && fs.existsSync(path.join(COVERS_DIR, cur.cover))) return;
  if (cur && cur.noresult) return;
  try {
    if (await detectBgmHost()) {
      if (await fetchFromBangumi(show, meta, searchTitle)) return;
    }
    await fetchFromDanmaku(show, meta);
  } catch (e) {
    meta[show.id] = { ...(meta[show.id] || {}), error: String(e && e.message || e) };
    writeJson(META_FILE, meta);
  }
}

async function downloadCoverViaProxy(showId, imgUrl) {
  if (!imgUrl || !(await detectProxy())) return null;
  const name = sha1(showId + imgUrl).slice(0, 16) + '.jpg';
  const target = path.join(COVERS_DIR, name);
  const r = await runCurl(['-x', CFG.proxy, '-sL', '--compressed', '--max-time', '30', '-o', target, imgUrl], 40000);
  if (!r.err && fs.existsSync(target) && fs.statSync(target).size > 1000) return name;
  if (/lain\.bgm\.tv|lain\.bangumi\.vip|api\.bgm\.tv/.test(imgUrl)) {
    const raw = imgUrl.replace(/^https?:\/\//, '');
    const wsrv = 'https://wsrv.nl/?url=' + encodeURIComponent(raw);
    const r2 = await runCurl(['-x', CFG.proxy, '-sL', '--compressed', '--max-time', '30', '-o', target, wsrv], 40000);
    if (!r2.err && fs.existsSync(target) && fs.statSync(target).size > 1000) return name;
  }
  return null;
}

/** 从第一集文件名提取一个适合搜索的标题（去掉组名/分辨率/集号） */
function fileSearchTitle(show) {
  const ep = (show.episodes || []).find((e) => e.kind === 'main') || (show.episodes || [])[0];
  let t = String((ep && ep.name) || '');
  t = t.replace(/\.[^.]+$/, '');
  t = t.replace(/\[\s*\d{1,3}(?:\.\d{1,2})?\s*\][\s\S]*$/, ' ');
  t = t.replace(/\s+-\s+\d{1,3}(?:\.\d{1,2})?\b.*$/, ' ');
  t = t.replace(/\[[^\]]*\]/g, ' ');
  t = t.replace(/\b(2160p|1080[pi]|720p|480p|HEVC|AVC|H\.?264|H\.?265|x264|x265|AAC|FLAC|WebRip|WEB-DL|BDRip|BluRay|BD|10bit|8bit|Hi10P|CHS|CHT|GB|BIG5|JPSC|JPN|MKV|MP4)\b/gi, ' ');
  t = t.replace(/[._]/g, ' ');
  t = t.replace(/\s+/g, ' ').trim();
  return t;
}

async function anilistSearch(keyword) {
  if (!(await detectProxy())) return [];
  const query = 'query($s:String){Page(perPage:5){media(search:$s,type:ANIME){id title{romaji native english} coverImage{large} startDate{year month day} averageScore genres}}}';
  const args = ['-x', CFG.proxy, '-s', '--compressed', '--max-time', '20',
    '-H', 'Content-Type: application/json',
    '-d', JSON.stringify({ query, variables: { s: keyword } }),
    'https://graphql.anilist.co'];
  const r = await runCurl(args, 30000);
  if (r.err || !r.out) return [];
  try {
    const j = JSON.parse(r.out);
    return (j && j.data && j.data.Page && j.data.Page.media) || [];
  } catch { return []; }
}

const normKeepBang = (s) => String(s || '').normalize('NFKC').toLowerCase().replace(/\s+/g, '');
const normPlain = (s) => String(s || '').toLowerCase().replace(/[^a-z0-9\u3040-\u30ff\u4e00-\u9fff]/g, '');

/** 用 AniList 先认出罗马字标题，再回 Bangumi 取正式中文名（不把 AniList 标题当最终结果） */
async function anilistExactMedia(query) {
  const q0 = String(query || '').trim();
  if (!q0) return null;
  const variants = [q0];
  // “Princess no Rondo” 这类少一个 s 的目录名
  if (/\bprincess\b/i.test(q0)) variants.push(q0.replace(/\bprincess\b/gi, 'princesses'));
  if (/\bprincesses\b/i.test(q0)) variants.push(q0.replace(/\bprincesses\b/gi, 'princess'));
  // Gekijouban Shoujo Kageki Revue Starlight → Shoujo Kageki Revue Starlight Movie
  if (/^gekijouban\b/i.test(q0)) {
    variants.push(q0.replace(/^gekijouban\b/i, '').trim() + ' Movie');
    variants.push(q0.replace(/^gekijouban\b/i, '').trim());
  }
  // Durarara!!×2 Shou → Durarara 2 Shou（AniList 对 × 的搜索不稳定）
  if (/!!\s*[×x]\s*\d/i.test(q0)) variants.push(q0.replace(/!!\s*[×x]\s*(\d)/gi, ' $1'));
  let best = null;
  for (const q of [...new Set(variants)]) {
    const list = await anilistSearch(q);
    for (const m of list) {
      const names = [m.title && m.title.romaji, m.title && m.title.native, m.title && m.title.english].filter(Boolean);
      let sc = 0;
      const qn = normPlain(q0);
      for (const n of names) {
        const nn = normPlain(n);
        if (normKeepBang(n) === normKeepBang(q0)) sc = Math.max(sc, 1);
        // “Black Iron Submarine” ⊂ “Detective Conan: Black Iron Submarine”
        else if (qn.length >= 8 && nn.includes(qn)) sc = Math.max(sc, 0.92);
        else if (qn.length >= 8 && qn.includes(nn)) sc = Math.max(sc, 0.88);
        else sc = Math.max(sc, similarity(q0, n));
      }
      const fmt = String(m.format || '').toUpperCase();
      if (fmt === 'TV') sc += 0.03;
      else if (['SPECIAL', 'OVA'].includes(fmt) && !/\b(ova|oad|special|sp)\b/i.test(q0)) sc -= 0.08;
      else if (fmt === 'MOVIE' && !/movie|剧场版|劇場版|映画/i.test(q0)) sc -= 0.08;
      if (!best || sc > best.score) best = { media: m, score: sc };
    }
    if (best && best.score >= 0.95) break;
  }
  return best && best.score >= 0.82 ? best : null;
}

async function findBangumiByAniList(query) {
  const hit = await anilistExactMedia(query);
  if (!hit) return null;
  const m = hit.media;
  const titles = [m.title && m.title.native, m.title && m.title.romaji, m.title && m.title.english].filter(Boolean);
  for (const t of titles) {
    const queries = [...new Set([
      t,
      t.replace(/[!！?？]+$/, '').trim(),
      t.replace(/[（(][^)）]*[)）]/g, ' ').replace(/\s+/g, ' ').trim(),
      // ☆ ★ ・ 这类装饰符会让 Bangumi 搜索为空
      t.replace(/[☆★・•·]/g, ' ').replace(/[～~]/g, ' ').replace(/\s+/g, ' ').trim(),
      t.replace(/[☆★・•·]/g, ' ').replace(/[～~]/g, ' ').replace(/[!！?？]+/g, ' ').replace(/\s+/g, ' ').trim(),
    ].filter(Boolean))];
    for (const q of queries) {
      const list = await splitBgmSearch(q);
      if (!list.length) continue;
      // 先按保留 !/? 的原名精确比对（K-ON! 与 K-ON!! 不能混）
      const exact = list.find((x) => normKeepBang(x.name) === normKeepBang(t) || normKeepBang(x.name_cn) === normKeepBang(t));
      const { pick, score } = pickBest(t, list);
      if (exact) return { pick: exact, score: 1, media: m, query: q };
      if (pick && score >= 0.72) return { pick, score, media: m, query: q };
      await pause(200);
    }
  }
  return null;
}

/** 用 AniList 给拆分条目补正式标题/封面/首播日期（不写 Bangumi ID） */
async function fetchFromAniList(show, meta, searchTitle, minScore = 0.8) {
  const list = await anilistSearch(searchTitle || fileSearchTitle(show) || show.title);
  let best = null;
  for (const m of list) {
    const names = [m.title && m.title.romaji, m.title && m.title.native, m.title && m.title.english].filter(Boolean);
    let sc = 0;
    for (const n of names) sc = Math.max(sc, similarity(searchTitle || fileSearchTitle(show) || show.title, n));
    if (!best || sc > best.score) best = { m, score: sc };
  }
  if (!best || best.score < minScore) return false;
  // 严格模式（拆分章节兜底）：要求规范化后标题完全一致，避免 Koimonogatari 被
  // 包含它的 Nisekoimonogatari 抢走
  if (minScore >= 0.9) {
    const norm = (v) => String(v || '').toLowerCase().replace(/[^a-z0-9\u3040-\u30ff\u4e00-\u9fff]/g, '');
    const qn = norm(searchTitle || fileSearchTitle(show) || show.title);
    const names = [best.m.title && best.m.title.romaji, best.m.title && best.m.title.native, best.m.title && best.m.title.english].filter(Boolean);
    if (!names.some((n) => norm(n) === qn)) return false;
  }
  const m = best.m;
  const cover = await downloadCoverViaProxy(show.id, m.coverImage && m.coverImage.large);
  const d = m.startDate || {};
  const date = d.year ? `${d.year}-${String(d.month || 1).padStart(2, '0')}-${String(d.day || 1).padStart(2, '0')}` : null;
  meta[show.id] = {
    source: 'anilist',
    bgmId: null,
    anilistId: m.id,
    title: (m.title && (m.title.native || m.title.romaji || m.title.english)) || searchTitle,
    cover,
    rating: m.averageScore ? Math.round(m.averageScore) / 10 : null,
    date,
    tags: Array.isArray(m.genres) ? m.genres.slice(0, 10) : [],
    matchScore: Math.round(best.score * 100) / 100,
    needConfirm: best.score < 0.85,
  };
  writeJson(META_FILE, meta);
  log(`AniList：${show.title} → ${meta[show.id].title}（${best.score.toFixed(2)}）${cover ? ' ✓' : ''}`);
  return true;
}

/** 用 Bangumi 官方搜索给拆分条目匹配中文正式名/封面/首播日期 */
async function matchSplitViaBangumi(show, meta) {
  if (!(await detectProxy())) return false;
  const parent = String(show.title || '').replace(/\s+第[一二三四五六七八九十\d]+[季部]\s*$/, '').trim() || show.title;
  const sub = show.subTitle || '';
  const subQ = /^第[一二三四五六七八九十\d]+[季部]$/.test(sub) ? '' : sub;
  const matchTitle = `${show.title || ''} ${show.orderLabel || ''}`.trim();
  const isMovieCard = /剧场版|劇場版/.test(show.orderLabel || '');
  const movieQs = isMovieCard ? releaseTitleCandidates(show) : [];
  // 剧场版优先按文件/目录里的具体片名搜；M25/M26 这类卡片用父目录名会互相抢同一部电影
  const queries = [...new Set([
    ...movieQs,
    subQ,
    fileSearchTitle(show),
    ...(isMovieCard && movieQs.length ? [] : [parent]),
  ].filter(Boolean))];
  let best = null;
  for (const q of queries) {
    const list = await splitBgmSearch(q);
    if (!list.length) continue;
    const hit = isMovieCard ? moviePickBest(q, list) : pickBest(matchTitle, list);
    const pick = isMovieCard ? (hit && hit.x) : (hit && hit.pick);
    const score = hit ? hit.score : 0;
    if (pick && (!best || score > best.score)) best = { pick, score, query: q };
    if (best && best.score >= 0.85) break;
    await new Promise((r) => setTimeout(r, 300));
  }
  // 罗马字/日文目录名（Hibike! Euphonium / Zero no Tsukaima F）Bangumi 搜索往往为空：
  // 先用 AniList 认出原名，再回 Bangumi 搜日文名，最终仍写 Bangumi 正式名。
  if (!best || !best.pick || best.score < 0.78) {
    const bridgeQueries = [...new Set([...movieQs, subQ, fileSearchTitle(show), parent].filter(Boolean))];
    for (const bridgeQuery of bridgeQueries) {
      const bridged = await findBangumiByAniList(bridgeQuery);
      if (bridged && bridged.pick) {
        best = { pick: bridged.pick, score: Math.max(0.82, bridged.score), query: 'anilist:' + bridged.query };
        break;
      }
    }
  }
  if (!best || !best.pick || best.score < 0.78) return false;
  const pick = best.pick;
  const detail = await bgmRequest('GET', `/v0/subjects/${pick.id}`);
  // 剧场版卡片不能匹配到 TV 正片（Yuru Camp 剧场版 → 摇曳露营△ 是错的）。
  // 注意很多剧场版条目标题里并没有“剧场版”二字，要看平台/标签。
  if (isMovieCard) {
    const nm = `${pick.name_cn || ''} ${pick.name || ''}`;
    const platform = String((detail && detail.platform) || '');
    const tags = detail && Array.isArray(detail.tags) ? detail.tags.map((t) => (t && t.name) || t) : [];
    // 平台能拿到时以平台为准：2009 年的 TV 特别篇也叫《鲁邦三世VS名侦探柯南》，不能顶替 2013 剧场版
    const movieOk = platform
      ? platform === '剧场版'
      : (/剧场版|劇場版|电影|映画/i.test(nm)
        || tags.some((t) => /剧场版|劇場版|电影|映画/.test(String(t)))
        || (best.score >= 0.9 && Number(pick.eps || 0) <= 1));
    if (!movieOk) return false;
  }
  const img = pick.images && (pick.images.large || pick.images.common || pick.images.medium);
  const cover = await downloadCoverViaProxy(show.id, img);
  meta[show.id] = {
    source: 'bangumi',
    bgmId: pick.id,
    title: pick.name_cn || pick.name,
    nameJp: pick.name,
    cover,
    rating: pick.rating && pick.rating.score ? pick.rating.score : null,
    date: (detail && detail.date) || pick.air_date || null,
    tags: detail && Array.isArray(detail.tags) ? detail.tags.slice(0, 15).map((t) => t.name) : [],
    url: `https://bgm.tv/subject/${pick.id}`,
    matchScore: Math.round(best.score * 100) / 100,
    matchQuery: best.query,
    needConfirm: best.score < 0.85,
  };
  writeJson(META_FILE, meta);
  log(`Bangumi(拆分)：${show.title} → ${meta[show.id].title}（${best.score.toFixed(2)}）${cover ? ' ✓' : ''}`);
  return true;
}

const SUBJECT_DETAIL_CACHE = new Map();
const RELATION_CACHE = new Map();
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
async function fetchSubjectDetail(id) {
  id = String(id);
  if (SUBJECT_DETAIL_CACHE.has(id)) return SUBJECT_DETAIL_CACHE.get(id);
  let j = await bgmRequest('GET', `/v0/subjects/${id}`);
  if (!j || !j.id) {
    await pause(400);
    j = await bgmRequest('GET', `/v0/subjects/${id}`);
  }
  if (j && j.id) SUBJECT_DETAIL_CACHE.set(id, j);
  return j && j.id ? j : null;
}

async function fetchRelations(id) {
  id = String(id);
  if (RELATION_CACHE.has(id)) return RELATION_CACHE.get(id);
  const j = await bgmRequest('GET', `/v0/subjects/${id}/subjects`);
  const arr = Array.isArray(j) ? j : (j && Array.isArray(j.data) ? j.data : []);
  // 角色出演/歌曲/书籍等不是续作，混进候选会挤掉真正的季
  const out = arr.filter((x) => x && x.type === 2
    && !/角色出演|角色歌|片头|片尾|插入歌|原声|广播|书籍|画集|游戏|三次元/i.test(x.relation || ''));
  RELATION_CACHE.set(id, out);
  await pause(80);
  return out;
}

const CN_SEASON = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10 };
function seasonNumber(text) {
  let m = String(text || '').match(/第\s*([一二三四五六七八九十\d]+)\s*季/);
  if (m) return CN_SEASON[m[1]] || Number(m[1]) || 0;
  m = String(text || '').match(/[Ss](\d{1,2})(?![0-9])|Season\s*(\d{1,2})/i);
  if (m) return Number(m[1] || m[2]) || 0;
  return 0;
}

/** 用 Bangumi 关联条目把同系列的季/剧场版/OVA 按顺序对上（官方名+封面+日期） */
async function resolveSeriesByRelations(lib, meta, filter = '') {
  const groups = new Map();
  for (const s of (lib && lib.shows) || []) {
    if (!(s.subdirSplit || s.seasonLabel || s.kindSplit)) continue;
    const series = String(s.seriesTitle || s.title || '').trim();
    if (!series) continue;
    if (!groups.has(series)) groups.set(series, []);
    groups.get(series).push(s);
  }

  for (const [series, shows] of groups) {
    if (filter && !series.includes(filter)) continue;
    // “第一季”这种纯季名不是系列标题，无法判断属于哪部，交给上层目录拆分处理
    if (/^第[一二三四五六七八九十\d]+[季部]$/.test(series)) continue;

    const cjkPairs = (t) => {
      const set = new Set();
      for (const chunk of String(t || '').match(/[\u4e00-\u9fff]+/g) || []) {
        for (let i = 0; i + 1 < chunk.length; i++) set.add(chunk.slice(i, i + 2));
      }
      return set;
    };
    const latinWords = (t) => new Set((String(t || '').toLowerCase().match(/[a-z0-9]{3,}/g) || [])
      .filter((w) => !['the', 'and', 'movie', 'season'].includes(w)));
    const textScore = (a, b) => {
      a = String(a || ''); b = String(b || '');
      if (!a || !b) return 0;
      let sc = similarity(a, b);
      const na = normPlain(a), nb = normPlain(b);
      if (na && nb && (na.includes(nb) || nb.includes(na))) sc = Math.max(sc, 0.9);
      const wa = latinWords(a), wb = latinWords(b);
      for (const w of wa) if (wb.has(w)) sc = Math.max(sc, 0.78);
      const ca = cjkPairs(a), cb = cjkPairs(b);
      const shared = [];
      for (const w of ca) if (cb.has(w)) shared.push(w);
      if (shared.length >= 2) sc = Math.max(sc, 0.8);
      else if (shared.length === 1) {
        // “物语”结尾是同一系列；“少女”开头可能只是题材相同（少女歌剧 vs 少女革命）
        const w = shared[0];
        sc = Math.max(sc, String(a).endsWith(w) || String(b).endsWith(w) ? 0.72 : 0.55);
      }
      return sc;
    };

    const seedIds = new Set();
    // 以系列标题搜索为准，避免旧误配（摇曳露营 S2 → 房间露营△）污染整个候选池
    const searchList = await splitBgmSearch(series);
    for (const x of searchList) {
      if (textScore(series, x.name_cn || x.name || '') >= 0.8) seedIds.add(String(x.id));
    }
    if (!seedIds.size) {
      // 搜索失败时才退回旧匹配；连系列名都对不上的旧匹配不要
      for (const s of shows) {
        const m = meta[s.id];
        if (m && m.bgmId && textScore(series, m.title || '') >= 0.65) seedIds.add(String(m.bgmId));
      }
    }
    if (!seedIds.size) {
      for (const s of shows) {
        const m = meta[s.id];
        if (m && m.bgmId) seedIds.add(String(m.bgmId));
      }
    }
    if (!seedIds.size) continue;

    // 沿“续集/前传/番外”走 3 层，补齐 S1↔S2↔S3↔S4 这类链；
    // 相同世界观/其他/衍生 的条目也收进来（伤物语这类需要），但稍后排除出“正片季”池
    const weakRel = /相同世界观|其他|衍生|番外篇|外传/i;
    const candidates = new Map();
    const seen = new Set();
    const queue = [...seedIds].map((id) => ({ id: String(id), depth: 0, rel: 'seed' }));
    while (queue.length && candidates.size < 80) {
      const { id, depth, rel } = queue.shift();
      if (seen.has(id)) continue;
      seen.add(id);
      const detail = await fetchSubjectDetail(id);
      if (!detail) continue;
      const prev = candidates.get(String(detail.id));
      if (!prev || (weakRel.test(prev._rel || '') && !weakRel.test(rel || ''))) {
        candidates.set(String(detail.id), { ...detail, _rel: rel });
      }
      if (depth >= 3) continue;
      const platform = String(detail.platform || '');
      if (detail.type !== 2 || !/^(TV|WEB|OVA|OAD)$/i.test(platform) || Number(detail.eps || 0) < 2) continue;
      for (const r of await fetchRelations(id)) {
        const rid = String(r.id);
        if (!seen.has(rid) && !candidates.has(rid)) queue.push({ id: rid, depth: depth + 1, rel: r.relation || '' });
      }
    }

    const sortByDate = (a, b) =>
      String(a.date || '9999').localeCompare(String(b.date || '9999')) ||
      String(a.id).localeCompare(String(b.id));
    const arr = [...candidates.values()].filter((x) => x.type === 2).sort(sortByDate);
    if (!arr.length) continue;

    const namesOf = (x) => `${x.name_cn || ''} ${x.name || ''}`;
    const platformOf = (x) => String(x.platform || '');
    const isMovie = (x) => platformOf(x) === '剧场版' || /剧场版|劇場版|电影|映画/i.test(namesOf(x));
    const isOva = (x) => /^(OVA|OAD)$/i.test(platformOf(x))
      || /OVA|OAD|特别篇|特別篇|SP|特典|番外|总集|総集|短篇|迷你|寸剧|寸劇|短剧|Ura-On|うらおん|饭动画|飯アニメ|Picture Drama/i.test(namesOf(x));
    const isSpecial = (x) => isMovie(x) || isOva(x)
      || /角色歌|主题歌|片头|片尾|原声|广播剧|特典|初吻/i.test(namesOf(x));
    // 只用与本系列标题相关的候选，避免“无头骑士异闻录”的关联池里混进的永生之酒、
    // “命运石之门”关联池里的混沌头等被当成第 1/2 季
    const anchorNames = [series];
    for (const id of seedIds) {
      const d = candidates.get(String(id));
      if (d) anchorNames.push(d.name_cn, d.name);
    }
    const relevance = (x) => {
      let sc = 0;
      for (const a of anchorNames) {
        for (const n of [x.name_cn, x.name].filter(Boolean)) sc = Math.max(sc, textScore(a, n));
      }
      return sc;
    };
    const weakOk = (x) => weakRel.test(x._rel || '') ? relevance(x) >= 0.75 : relevance(x) >= 0.6;
    const tvAll = arr.filter((x) => platformOf(x) === 'TV' && Number(x.eps || 0) >= 2 && !isSpecial(x) && weakOk(x));
    // 没有 TV 的系列（纯 WEB/OVA）再退到 WEB 候选
    const tv = (tvAll.length ? tvAll : arr.filter((x) => /^(TV|WEB)$/i.test(platformOf(x)) && Number(x.eps || 0) >= 2 && !isSpecial(x) && weakOk(x)))
      .sort(sortByDate);
    // 正片季池：排除“房间露营”这种与系列名只共享后缀的衍生短篇
    const seasonPool = tv.filter((x) => relevance(x) >= 0.8);
    const seasonList = seasonPool.length >= 2 ? seasonPool : tv;
    const hintPool = seasonPool.length ? seasonPool : tv;
    const allMovies = arr.filter(isMovie).sort(sortByDate);
    const allOvas = arr.filter(isOva).sort(sortByDate);
    const movies = (allMovies.some(weakOk) ? allMovies.filter(weakOk) : allMovies);
    const ovas = (allOvas.some(weakOk) ? allOvas.filter(weakOk) : allOvas);
    log(`关联候选：${series} 共 ${arr.length}，TV ${tv.length}（${tv.slice(0, 5).map((x) => x.name_cn || x.name).join(' / ')}）`);

    // 标题比对：保留 !/? 的差异（K-ON! 与 K-ON!! 是两个季度）
    const titleScore = (q, x) => {
      q = String(q || '').trim();
      if (!q) return 0;
      let sc = 0;
      const qn = normPlain(q);
      const qTokens = latinWords(q);
      const numOf = (v) => {
        const m = String(v || '').match(/(?:^|[\s:：\-])(\d{1,2})\s*$/);
        return m ? m[1] : null;
      };
      const qNum = numOf(q);
      for (const n of [x.name_cn, x.name].filter(Boolean)) {
        const nn = normPlain(n);
        const nTokens = latinWords(n);
        // 跨语言但保留同一专名（Shoujo Conte All Starlight ↔ 少女☆寸剧 All Starlight）
        for (const w of qTokens) if (w.length >= 5 && nTokens.has(w)) sc = Math.max(sc, 0.8);
        // 多出来的副标题词（RONDO·RONDO·RONDO）扣分，优先正片而不是总集篇
        let extra = 0;
        for (const w of nTokens) {
          if (w.length >= 5 && !qTokens.has(w) && !['movie', 'special', 'season', 'ova', 'oad'].includes(w)) extra++;
        }
        if (extra) sc = Math.max(0, sc - Math.min(0.12, extra * 0.04));
        // Steins;Gate 0 不能匹配到 Steins;Gate（少了结尾的 0）
        const nNum = numOf(n);
        if (qNum) {
          if (nNum === null) sc = Math.max(0, sc - 0.2);
          else if (nNum !== qNum) sc = Math.max(0, sc - 0.35);
        }
        if (normKeepBang(n) === normKeepBang(q)) sc = Math.max(sc, 1);
        else if (qn && qn === nn) sc = Math.max(sc, 0.62);
        else if (qn && nn && (qn.includes(nn) || nn.includes(qn))) {
          const short = Math.min(qn.length, nn.length);
          const long = Math.max(qn.length, nn.length);
          let extra = '';
          if (nn.startsWith(qn)) extra = nn.slice(qn.length);
          else if (nn.endsWith(qn)) extra = nn.slice(0, nn.length - qn.length);
          else if (qn.startsWith(nn)) extra = qn.slice(nn.length);
          else if (qn.endsWith(nn)) extra = qn.slice(0, qn.length - nn.length);
          const partMark = /第?\d+季|season\s*\d+|s\d+|剧场版|movie|ova|oad|sp|part|篇|章/i.test(extra);
          // 短的拉丁词不能被更长的标题“包含”就当成同一部（K-ON! ⊂ K-On!:Ura-On!）
          if (/^[\u4e00-\u9fff]+$/.test(qn) && qn.length >= 4 && nn.includes(qn)) sc = Math.max(sc, 0.85);
          else if (/^[\u4e00-\u9fff]+$/.test(nn) && nn.length >= 4 && qn.includes(nn)) sc = Math.max(sc, 0.85);
          else if (partMark) sc = Math.max(sc, 0.86);
          else sc = Math.max(sc, 0.6 + (short / long) * 0.15);
        } else {
          sc = Math.max(sc, similarity(q, n) * 0.95);
        }
      }
      return sc;
    };
    const oldTitleMatches = (sub, title) => {
      const q = normPlain(sub), n = normPlain(title);
      if (!q || !n) return false;
      if (q === n) return true;
      if (n.startsWith(q)) {
        const extra = n.slice(q.length);
        return /^[\u4e00-\u9fff]+$/.test(extra)
          || /第?\d+季|season\s*\d+|s\d+|movie|ova|oad|sp|part|篇|章/i.test(extra);
      }
      if (q.startsWith(n)) {
        const extra = q.slice(n.length);
        return /^[\u4e00-\u9fff]+$/.test(extra) && extra.length <= 2;
      }
      return false;
    };
    const bestByTitle = (q, pool, min = 0.8) => {
      let best = null;
      for (const x of pool) {
        const sc = titleScore(q, x);
        if (!best || sc > best.score) best = { x, score: sc };
      }
      return best && best.score >= min ? best : null;
    };

    const used = new Set();
    const unresolved = [];
    const assign = async (s, pick, score = 0.9, seasonHint = false) => {
      if (!pick || !pick.id) return;
      used.add(String(pick.id));
      const tvIdx = tv.findIndex((x) => String(x.id) === String(pick.id));
      const officialSeason = seasonHint === false ? null : (seasonHint || (tvIdx >= 0 ? tvIdx + 1 : null));
      const old = meta[s.id];
      if (old && old.bgmId && String(old.bgmId) === String(pick.id) && old.cover) {
        if (officialSeason && old.seasonNo !== officialSeason) {
          old.seasonNo = officialSeason;
          meta[s.id] = old;
        }
        return;
      }
      const cover = await downloadCoverViaProxy(s.id, pick.images && (pick.images.large || pick.images.common || pick.images.medium));
      meta[s.id] = {
        source: 'bangumi',
        bgmId: pick.id,
        title: pick.name_cn || pick.name,
        nameJp: pick.name,
        cover,
        rating: pick.rating && pick.rating.score ? pick.rating.score : null,
        date: pick.date || null,
        tags: Array.isArray(pick.tags) ? pick.tags.slice(0, 15).map((t) => t.name || t) : [],
        url: `https://bgm.tv/subject/${pick.id}`,
        matchScore: Math.round(Math.min(1, score) * 100) / 100,
        needConfirm: false,
        ...(officialSeason ? { seasonNo: officialSeason } : {}),
      };
      log(`关联匹配：${s.title} → ${meta[s.id].title}（${pick.id}，${pick.date || '无日期'}）`);
    };

    for (const s of shows) {
      const order = s.orderLabel || '';
      const seasonNo = seasonNumber(order);
      const part = order.match(/第([一二三四五六七八九十\d]+)部/);
      let pick = null;
      let score = 0.9;
      let seasonHint = false;
      if (seasonNo > 0) {
        pick = seasonList[seasonNo - 1] || null;
        seasonHint = pick ? seasonList.indexOf(pick) + 1 : false;
      } else if (/剧场版|劇場版/.test(order)) {
        const movieQs = releaseTitleCandidates(s);
        let hit = null;
        for (const q of movieQs) {
          hit = bestByTitle(q, movies, 0.7);
          if (hit) break;
        }
        pick = hit ? hit.x : (movieQs.length ? null : (movies.length === 1 ? movies[0] : null));
        if (hit) score = hit.score;
        // 关联候选池可能只返回了系列里的其中一部电影：用具体片名直接搜 Bangumi 补上
        if (!pick && movieQs.length) {
          for (const q of movieQs) {
            const list = await splitBgmSearch(q);
            const cand = moviePickBest(q, list);
            if (!cand || !cand.x || cand.score < 0.8) continue;
            const detail = await fetchSubjectDetail(cand.x.id);
            if (!detail || detail.type !== 2) continue;
            // 剧场版卡片只能收剧场版平台；TV 特别篇/OVA 同名但不是同一部
            if (String(detail.platform || '') !== '剧场版') continue;
            pick = detail;
            score = Math.max(0.85, cand.score);
            break;
          }
        }
        if (!pick && !movieQs.length && movies.length) {
          const ranked = movies.map((x) => ({ x, sc: relevance(x) })).sort((a, b) => b.sc - a.sc);
          if (ranked[0] && ranked[0].sc >= 0.5) { pick = ranked[0].x; score = 0.8; }
        }
        if (!pick) {
          for (const q of (movieQs.length ? movieQs : [s.subTitle])) {
            if (!q) continue;
            const bridged = await findBangumiByAniList(q);
            if (!bridged || !bridged.pick) continue;
            const detail = await fetchSubjectDetail(bridged.pick.id);
            if (detail && detail.type === 2 && String(detail.platform || '') === '剧场版') {
              pick = detail;
              score = bridged.score;
              break;
            }
          }
        }
      } else if (/OVA\/SP/.test(order)) {
        const hit = bestByTitle(s.subTitle, ovas, 0.7);
        pick = hit ? hit.x : (ovas.length === 1 ? ovas[0] : null);
        if (!pick && s.subTitle) {
          const bridged = await findBangumiByAniList(s.subTitle);
          if (bridged && (isOva(bridged.pick) || ovas.some((x) => String(x.id) === String(bridged.pick.id)))) {
            pick = bridged.pick;
            score = bridged.score;
          }
        }
      } else if (part) {
        const sub = String(s.subTitle || '').trim();
        const hit = bestByTitle(sub, arr, 0.8);
        if (hit) { pick = hit.x; score = hit.score; }
        if (!pick && sub) {
          // 罗马字/日文副标题：AniList 认原名 → Bangumi 日文名 → 正式中文条目
          const bridged = await findBangumiByAniList(sub);
          if (bridged && bridged.pick) {
            const inPool = arr.find((x) => String(x.id) === String(bridged.pick.id));
            if (inPool) { pick = inPool; score = bridged.score; }
            else if (titleScore(sub, bridged.pick) >= 0.72) { pick = bridged.pick; score = 0.8; }
          }
        }
        if (!pick && /[\u4e00-\u9fff]/.test(sub)) {
          // 中文章节名直接搜 Bangumi（历物语/伤物语这类不在当前关联池里）
          const list = await splitBgmSearch(sub);
          const hit2 = bestByTitle(sub, list, 0.8);
          if (hit2) { pick = hit2.x; score = hit2.score; }
        }
        if (!pick) {
          // 旧匹配已经是对的（伤物语/猫物语（黑）/终物语上下共用条目）就保留，
          // 不要把“终物语上”也改成共用的第二季封面
          const old = meta[s.id];
          const keepOld = old && old.bgmId
            && [old.title, old.nameJp].filter(Boolean).some((t) => oldTitleMatches(sub, t));
          if (keepOld) {
            if (arr.some((x) => String(x.id) === String(old.bgmId))) used.add(String(old.bgmId));
            continue;
          }
          // 旧匹配连系列名都对不上（少女歌剧 → 少女革命）时先清掉，宁可不显示错名字
          if (old && old.bgmId && textScore(series, old.title || '') < 0.6) {
            meta[s.id] = null;
            log(`关联清除：${s.title}（旧匹配 ${old.title} 不属于 ${series}）`);
          }
          unresolved.push({ show: s, partNo: Number(part[1]) || 0 });
        }
        // 拉丁副标题（K-ON!! / Zero no Tsukaima F）用官方季号；物语的“倾物语”等章节名保留第N部
        if (pick && /[a-z]/i.test(sub)) {
          const idx = hintPool.findIndex((x) => String(x.id) === String(pick.id));
          if (idx >= 0) seasonHint = idx + 1;
        }
      } else if (!order && s.subTitle) {
        // 未标季/部的特殊条目（如“通往大人的阶梯 剧场版2”）：去掉尾缀后按标题找
        const q = String(s.subTitle).replace(/(剧场版|劇場版|电影|Movie)\s*\d*$/i, '').trim() || s.subTitle;
        const hit = bestByTitle(q, arr, 0.75);
        if (hit) { pick = hit.x; score = hit.score; }
        if (!pick) {
          const bridged = await findBangumiByAniList(q);
          if (bridged && bridged.pick) { pick = bridged.pick; score = bridged.score; }
        }
        // 猫物语（黑）有独立条目：fileSplit 卡的父卡 meta 已经是 56117 时直接继承，
        // 不要被下面的“第二季共享封面”兜底覆盖。
        if (!pick && /物语/.test(series)) {
          const q = String(s.subTitle || s.title || '');
          const parentId = String(s.id).replace(/#F\d+$/, '');
          const pm = meta[parentId];
          if (pm && pm.bgmId && /kuro|黑/i.test(q) && /黑|kuro/i.test(`${pm.title || ''} ${pm.nameJp || ''}`)) {
            const cand = arr.find((x) => String(x.id) === String(pm.bgmId));
            if (cand) { pick = cand; score = 0.9; }
            else {
              const detail = await fetchSubjectDetail(pm.bgmId);
              if (detail) { pick = detail; score = 0.9; }
            }
          }
        }
        // 猫物语（白）在 Bangumi 没有独立条目，属于《物语系列 第二季》
        if (!pick && /物语/.test(series)) {
          const shared = tv.find((x) => /第二季|セカンドシーズン/i.test(namesOf(x)));
          if (shared) { pick = shared; score = 0.8; }
        }
        seasonHint = false;
      }
      if (pick) await assign(s, pick, score, seasonHint);
    }

    // 剩余“第N部”与剩余 TV 季数量一致时，按时间一一补位
    // （例：Zero no Tsukaima 的 F / 双月骑士 / 三美姬 顺序是乱的，靠这个收口）
    const unusedTv = tv.filter((x) => !used.has(String(x.id)));
    if (unresolved.length && unresolved.length === unusedTv.length) {
      unresolved.sort((a, b) => a.partNo - b.partNo);
      for (let i = 0; i < unresolved.length; i++) {
        const u = unresolved[i].show;
        const idx = hintPool.findIndex((x) => String(x.id) === String(unusedTv[i].id));
        const hint = /[a-z]/i.test(String(u.subTitle || '')) && idx >= 0 ? idx + 1 : false;
        await assign(u, unusedTv[i], 0.86, hint);
      }
    } else if (unresolved.length && /物语/.test(series)) {
      // 物语这类章节没有独立条目时，允许共用同一季封面
      const shared = tv.find((x) => /第二季|セカンドシーズン/i.test(namesOf(x)));
      if (shared) for (const u of unresolved) await assign(u.show, shared, 0.8, false);
    } else if (unresolved.length) {
      log(`关联未定：${series} 还有 ${unresolved.map((u) => u.show.title).join(' / ')}`);
    }
  }
}

/** 未拆分的整季目录（无职转生2 / 某某 第二季）按季号重新匹配 Bangumi */
async function fixBaseSeasonShows(lib, meta) {
  for (const s of (lib && lib.shows) || []) {
    if (s.seasonLabel || s.kindSplit) continue;
    // 普通子目录拆分交给 resolveSeriesByRelations；这里处理未拆分整季和按文件名拆出的独立季
    if (s.subdirSplit && !s.fileSplit) continue;
    const raw = String(s.title || '').trim();
    if (!raw) continue;
    let sn = 0, base = '';
    let m = raw.match(/第\s*([一二三四五六七八九十\d]+)\s*季/);
    if (m) { sn = CN_SEASON[m[1]] || Number(m[1]) || 0; base = raw.slice(0, m.index).trim(); }
    if (!sn) { m = raw.match(/[Ss]eason\s*(\d{1,2})/i); if (m) { sn = Number(m[1]) || 0; base = raw.slice(0, m.index).trim(); } }
    if (!sn) { m = raw.match(/(?:^|[\s_\-])(\d{1,2})\s*$/); if (m) { sn = Number(m[1]) || 0; base = raw.slice(0, m.index).trim(); } }
    if (!sn) {
      m = raw.match(/^(.+?)(\d{1,2})$/);
      if (m && m[1].length >= 2 && /[\u4e00-\u9fff]/.test(m[1])) { sn = Number(m[2]) || 0; base = m[1].trim(); }
    }
    if (sn < 2 || !base) continue;
    const cn = ['', '一', '二', '三', '四', '五', '六', '七', '八', '九', '十'][sn] || sn;
    const queries = [...new Set([`${base} 第${cn}季`, `${base} 第${sn}季`, `${base} ${sn}`, raw])];
    let best = null;
    for (const q of queries) {
      const list = await splitBgmSearch(q);
      for (const x of list) {
        const names = [x.name_cn, x.name].filter(Boolean);
        if (!names.some((n) => seasonNumber(n) === sn)) continue;
        let sc = 0;
        for (const n of names) {
          let v = similarity(base, n);
          if (normPlain(n).includes(normPlain(base))) v = Math.max(v, 0.9);
          if (/第2部分|第2クール|Part\s*2|后半|後半/i.test(n)) v -= 0.35;
          sc = Math.max(sc, v);
        }
        if (!best || sc > best.score) best = { x, score: sc, query: q };
      }
      if (best && best.score >= 0.8) break;
    }
    if (!best || best.score < 0.6) continue;
    const old = meta[s.id];
    if (old && String(old.bgmId) === String(best.x.id) && old.cover && Number(old.seasonNo || 0) === sn) continue;
    const detail = await fetchSubjectDetail(best.x.id);
    const img = best.x.images && (best.x.images.large || best.x.images.common || best.x.images.medium);
    const cover = await downloadCoverViaProxy(s.id, img);
    meta[s.id] = {
      source: 'bangumi',
      bgmId: best.x.id,
      title: best.x.name_cn || best.x.name,
      nameJp: best.x.name,
      cover,
      rating: best.x.rating && best.x.rating.score ? best.x.rating.score : null,
      date: (detail && detail.date) || best.x.air_date || null,
      tags: detail && Array.isArray(detail.tags) ? detail.tags.slice(0, 15).map((t) => t.name) : [],
      url: `https://bgm.tv/subject/${best.x.id}`,
      matchScore: Math.round(best.score * 100) / 100,
      needConfirm: false,
      seasonNo: sn,
    };
    log(`季度匹配：${raw} → ${meta[s.id].title}（${best.x.id}）`);
    if (s.fileSplit) {
      s.seriesTitle = base;
      s.orderLabel = `第${sn}季`;
      s.seasonIndex = sn;
    }
    await pause(200);
  }
  writeJson(META_FILE, meta);
}

// ================= AI 辅助（DeepSeek） =================
// 只处理“规则拿不准”和“规则匹配不上”的少量条目；结果全部带 confidence，写进 meta.ai 供人工复核。

function aiShowContext(s) {
  return {
    title: s.title,
    series_title: s.seriesTitle,
    sub_title: s.subTitle,
    order_label: s.orderLabel,
    episodes: (s.episodes || []).slice(0, 6).map((e) => ({
      name: e.name || '',
      dir: e.subdir || path.basename(path.dirname(e.path || e.file || s.dir || '')),
    })),
  };
}

function aiPickFromList(show, query, list) {
  if (/剧场版|劇場版/.test(show.orderLabel || '')) {
    const hit = moviePickBest(query, list);
    return hit && hit.x ? { pick: hit.x, score: hit.score } : null;
  }
  const hit = pickBest(query, list);
  return hit && hit.pick ? { pick: hit.pick, score: hit.score } : null;
}

/** 把 AI/联网分析出的候选写进 meta；只用于原本没有 meta 的条目 */
async function aiAssignShow(show, meta, pick, score, query, info = {}) {
  if (!pick || !pick.id) return false;
  if (meta[show.id] && meta[show.id].bgmId) return false;
  const detail = await fetchSubjectDetail(pick.id);
  const platform = String((detail && detail.platform) || '');
  const isMovieCard = /剧场版|劇場版/.test(show.orderLabel || '');
  // 平台能拿到时严格校验：剧场版卡不能收 TV/OVA，TV 卡也不能收剧场版
  if (isMovieCard && platform && platform !== '剧场版') return false;
  if (!isMovieCard && platform === '剧场版') return false;
  // OVA/SP 卡只有在 Bangumi 真有独立 OVA/OAD 条目时才收；
  // 否则保持无 meta，交给 mergeOrphanKindSplits 并回 TV，避免给同一部番建重复卡。
  if (/OVA\/SP/.test(show.orderLabel || '')) {
    const ovaOk = /^(OVA|OAD)$/i.test(platform)
      || (!platform && /OVA|OAD|特别篇|特典/i.test(`${pick.name_cn || ''} ${pick.name || ''}`));
    if (!ovaOk) return false;
  }

  const img = (pick.images && (pick.images.large || pick.images.common || pick.images.medium))
    || (detail && detail.images && (detail.images.large || detail.images.common || detail.images.medium));
  const cover = await downloadCoverViaProxy(show.id, img);
  meta[show.id] = {
    source: 'bangumi',
    bgmId: pick.id,
    title: pick.name_cn || (detail && detail.name_cn) || pick.name || (detail && detail.name),
    nameJp: pick.name || (detail && detail.name),
    cover,
    rating: (detail && detail.rating && detail.rating.score) || (pick.rating && pick.rating.score) || null,
    date: (detail && detail.date) || pick.air_date || null,
    tags: detail && Array.isArray(detail.tags) ? detail.tags.slice(0, 15).map((t) => (t && t.name) || t) : [],
    url: `https://bgm.tv/subject/${pick.id}`,
    matchScore: Math.round(Math.min(1, score) * 100) / 100,
    matchQuery: query,
    needConfirm: score < 0.85 || Number(info.confidence || 0) < 0.8,
    ai: {
      confidence: info.confidence != null ? info.confidence : null,
      reason: info.reason || '',
      media_type: info.media_type || '',
      evidence_urls: info.evidence_urls || [],
    },
  };
  writeJson(META_FILE, meta);
  log(`[AI] 匹配：${show.title} → ${meta[show.id].title}（${pick.id}，${score.toFixed(2)}，${query}）${cover ? ' ✓' : ''}`);
  return true;
}

let aiResolveRunning = false;
let aiTask = {running:false, phase:'idle', startedAt:null, finishedAt:null, result:null, error:null, warning:null};
function aiStatus() {
  return {...AI.stats(), ...AISettings.view(), running:aiTask.running || aiResolveRunning || aiClassifyRunning,
    busy:SCAN.running || coverRunning || aiTask.running || aiResolveRunning || aiClassifyRunning, task:aiTask};
}
function aiBusy() { return SCAN.running || coverRunning || aiTask.running || aiResolveRunning || aiClassifyRunning; }
async function runManualAI(actions) {
  try {
    AI.clearLastError();
    if (actions.includes('classify')) {
      aiTask.phase = 'classify';
      aiTask.result.classify = await aiClassifyPass(120);
    }
    if (actions.includes('resolve')) {
      aiTask.phase = 'resolve';
      aiTask.result.resolve = await aiResolveUnmatched(enrichProgress(readJson(LIB_FILE, null)), readJson(META_FILE, {}), '', {limit:6});
    }
    aiTask.warning = AI.stats().lastError;
    aiTask.phase = 'done';
  } catch (e) { aiTask.error = e.message; aiTask.phase = 'error'; }
  finally {
    aiTask.running = false; aiTask.finishedAt = Date.now();
    LIB_API_CACHE = null;
    broadcastSSE('library', {at:Date.now(), ai:'manual'});
  }
}
/** 对仍然没有 Bangumi 元数据的条目：AI 片名分析 → Bangumi 搜索 → 联网搜索/抓取兜底 */
async function aiResolveUnmatched(lib, meta, filter = '', opts = {}) {
  if (!AI.enabled() || aiResolveRunning) return { ok: false, skipped: true };
  aiResolveRunning = true;
  try {
    const limit = Math.max(1, Number(opts.limit) || 6);
    const dryRun = !!opts.dryRun;
    const targets = ((lib && lib.shows) || []).filter((s) => {
      const m = meta[s.id];
      if (m && (m.bgmId || m.noresult)) return false;
      if (!filter) return true;
      return String(s.title || '').includes(filter) || String(s.seriesTitle || '').includes(filter);
    }).slice(0, limit);

    let analyzed = 0;
    let matched = 0;
    for (const s of targets) {
      const ctx = aiShowContext(s);
      const analysis = await AI.normalizeTitle(ctx);
      // 低置信度不自动写库：宁可留给人工修正，也不能把特典卡塞进错误的 TV 条目
      if (!analysis || analysis.confidence < 0.75) {
        log(`[AI] 跳过（分析置信度 ${analysis ? analysis.confidence.toFixed(2) : 0}）：${s.title}`);
        analyzed++;
        continue;
      }
      const isMovieCard = /剧场版|劇場版/.test(s.orderLabel || '');
      const isOvaCard = /OVA\/SP/.test(s.orderLabel || '');
      // 「前篇/后篇/新篇」多部剧场版合并在一张卡：不能硬匹配成其中一部
      const movieNames = (s.episodes || []).filter((e) => e.kind === 'movie').map((e) => e.name || '').join(' ');
      const movieParts = new Set(movieNames.match(/前編|後編|前篇|后篇|新編|新篇/g) || []);
      if (isMovieCard && movieParts.size > 1) {
        log(`[AI] 跳过多剧场版合集：${s.title}`);
        analyzed++;
        continue;
      }
      // 类型不兼容：分析说是 special/OVA，但不是 OVA 卡；或分析说不是 movie，却是剧场版卡
      if (isMovieCard && !['movie', 'unknown'].includes(analysis.media_type)) {
        log(`[AI] 跳过（分析类型 ${analysis.media_type} 与剧场版卡不符）：${s.title}`);
        analyzed++;
        continue;
      }
      if (!isMovieCard && !isOvaCard && analysis.media_type === 'special') {
        log(`[AI] 跳过（special 不自动匹配普通 TV 卡）：${s.title}`);
        analyzed++;
        continue;
      }
      const queries = [...new Set([
        ...((analysis && analysis.search_queries) || []),
        s.subTitle,
        s.title,
      ].filter(Boolean))].slice(0, 6);

      let assigned = false;
      for (const q of queries) {
        const list = await splitBgmSearch(q);
        if (!list.length) continue;
        const hit = aiPickFromList(s, q, list);
        if (!hit || !hit.pick || hit.score < 0.78) continue;
        if (dryRun) {
          log(`[AI][dry] ${s.title} → ${hit.pick.name_cn || hit.pick.name}（${hit.pick.id}，${hit.score.toFixed(2)}，${q}）`);
          assigned = true;
          break;
        }
        if (await aiAssignShow(s, meta, hit.pick, hit.score, q, analysis || {})) {
          assigned = true;
          matched++;
          break;
        }
      }

      // Bangumi 仍然没有：用 DeepSeek 官方搜索 + 抓取，从网页里提取正式名再回 Bangumi 搜
      if (!assigned) {
        const webQuery = (analysis && analysis.search_queries && analysis.search_queries[0]) || `${s.title || ''} 动画`;
        const results = await AI.search(webQuery, { count: 5, needContent: true });
        if (results.length) {
          const webInfo = await AI.extractFromWeb(ctx, results);
          if (!webInfo || webInfo.confidence < 0.75) {
            log(`[AI] 跳过联网结果（置信度 ${webInfo ? webInfo.confidence.toFixed(2) : 0}）：${s.title}`);
          } else {
            const webQueries = [...new Set([
              ...((webInfo && webInfo.search_queries) || []),
              webInfo && webInfo.title_cn,
              webInfo && webInfo.title_jp,
            ].filter(Boolean))].slice(0, 5);
            for (const q of webQueries) {
              const list = await splitBgmSearch(q);
              if (!list.length) continue;
              const hit = aiPickFromList(s, q, list);
              if (!hit || !hit.pick || hit.score < 0.8) continue;
              if (dryRun) {
                log(`[AI][dry] web ${s.title} → ${hit.pick.name_cn || hit.pick.name}（${hit.pick.id}，${hit.score.toFixed(2)}，${q}）`);
                assigned = true;
                break;
              }
              if (await aiAssignShow(s, meta, hit.pick, hit.score, 'ai-web:' + q, webInfo || {})) {
                assigned = true;
                matched++;
                break;
              }
            }
          }
        }
      }

      analyzed++;
      await new Promise((r) => setTimeout(r, 250));
    }
    if (!dryRun) writeJson(META_FILE, meta);
    log(`[AI] 未匹配条目分析完成：${analyzed} 条，命中 ${matched} 条`);
    return { ok: true, total: targets.length, analyzed, matched };
  } finally {
    aiResolveRunning = false;
  }
}

let aiClassifyRunning = false;
/** 对规则拿不准的文件（剧场版/特典/预告/菜单等）批量做 AI 分类，结果缓存，之后同步生效 */
async function aiClassifyPass(limit = 120, opts = {}) {
  if (!AI.enabled() || aiClassifyRunning) return { ok: false, skipped: true };
  aiClassifyRunning = true;
  try {
    const force = !!opts.force;
    const dryRun = !!opts.dryRun;
    const raw = readJson(LIB_FILE, null);
    const items = [];
    for (const s of (raw && raw.shows) || []) {
      for (const ep of s.episodes || []) {
        const dirFull = path.dirname(ep.path || ep.file || s.dir || '');
        const name = ep.name || path.basename(ep.file || '');
        const relDirs = String(ep.file || '').split(/[\\/]+/).slice(0, -1);
        const promptDir = relDirs[0] || path.basename(dirFull);
        const current = classifyEpisode(name, dirFull);
        // 只把“规则会判错/判不准”的冲突项送进 AI：
        //  1) 文件名带剧场版/映画，但同时是菜单/特典/预告等附加内容
        //  2) 没有集号、又在剧场版目录里的文件（可能是电影正片）
        // 明显是 NCED/menu/PV 且规则已经判对的，不再浪费 token。
        const extraMark = /特典|menu|メニュー|映像特典|ncop|nced|creditless|(^|[^a-z0-9])(pv|cm)\d{0,2}(?![a-z0-9])|yokoku\d{0,3}|预告|予告/i.test(name);
        const movieMark = /movie\s*\d|剧场版|劇場版|映画|gekijouban/i.test(name);
        const movieDirHint = ep.num == null && /movie\s*\d|剧场版|劇場版|映画|gekijouban/i.test(promptDir);
        const conflict = (current === 'movie' && extraMark)
          || (current === 'movie' && ep.num != null && !movieMark)
          || (current === 'main' && extraMark)
          || (current === 'main' && (movieMark || movieDirHint));
        if (!conflict && !force) continue;
        if (!force && AI.classifyCached(name, dirFull)) continue;
        items.push({ name, dir: dirFull, promptDir, current });
        if (items.length >= limit) break;
      }
      if (items.length >= limit) break;
    }

    let checked = 0;
    let changed = 0;
    for (let i = 0; i < items.length; i += 20) {
      const batch = items.slice(i, i + 20);
      const res = await AI.classifyEpisodes(batch, { dryRun });
      if (dryRun) {
        for (const r of res) {
          const it = batch[r.i - 1];
          if (it) log(`[AI][dry] 分类 ${it.name}（${it.promptDir}）当前 ${it.current} → ${r.kind}（${r.confidence.toFixed(2)}，${r.reason}）`);
        }
        checked += batch.length;
        continue;
      }
      for (const r of res) {
        const it = batch[r.i - 1];
        if (!it || r.confidence < 0.7) continue;
        if (r.kind !== it.current) {
          changed++;
          log(`[AI] 分类修正：${it.name}（${it.promptDir}）${it.current} → ${r.kind}（${r.confidence.toFixed(2)}，${r.reason}）`);
        }
      }
      checked += batch.length;
      if (checked % 40 === 0) log(`[AI] 分类进度 ${checked}/${items.length}`);
      await new Promise((r) => setTimeout(r, 200));
    }
    if (!dryRun && items.length) {
      LIB_API_CACHE = null;
      broadcastSSE('library', { at: Date.now(), ai: 'classify' });
    }
    log(`[AI] 歧义文件分类完成：${checked} 个，修正 ${changed} 个`);
    return { ok: true, total: items.length, checked, changed };
  } finally {
    aiClassifyRunning = false;
  }
}

let splitMatchRunning = false;
/** 给按季/章节拆出来的条目单独匹配（正式名、封面、首播日期） */
async function matchSplitShows(limit = 0, filter = '') {
  if (splitMatchRunning) return { ok: true, skipped: true };
  if (!(await detectProxy())) return { ok: false, error: '代理不可用，拆分条目匹配已跳过' };
  splitMatchRunning = true;
  try {
    const lib = enrichProgress(readJson(LIB_FILE, null));
    const meta = readJson(META_FILE, {});
    let targets = ((lib && lib.shows) || []).filter((s) =>
      (s.subdirSplit || s.seasonLabel || s.kindSplit) && !meta[s.id] && !(meta[s.id] && meta[s.id].noresult));
    if (filter) targets = targets.filter((s) => String(s.title || '').includes(filter));
    if (limit > 0) targets = targets.slice(0, limit);
    let n = 0;
    for (const s of targets) {
      const matched = await matchSplitViaBangumi(s, meta);
      // Bangumi 没有独立条目的章节（伤物语/猫物语等）再用 AniList 罗马字精确匹配
      if (!matched && /部|剧场版/.test(s.orderLabel || '')) {
        await fetchFromAniList(s, meta, fileSearchTitle(s) || s.subTitle || s.title, 0.9);
      }
      n++;
      if (n % 5 === 0) {
        writeJson(META_FILE, meta);
        broadcastSSE('library', { at: Date.now(), match: 'splits', done: n });
        log(`拆分条目匹配进度：${n}/${targets.length}`);
      }
      await new Promise((r) => setTimeout(r, 500));
    }

    // 未拆分的整季目录（无职转生2）也按季号重新对 Bangumi
    await fixBaseSeasonShows(lib, meta);

    // 用 Bangumi 关联条目把同系列季/剧场版按顺序对齐；同一季共用封面是允许的
    await resolveSeriesByRelations(lib, meta, filter);

    // AI 兜底：只处理仍然没有 meta 的条目；默认每次最多 6 条，避免一上来大量烧 token
    if (AI.enabled()) {
      try {
        await aiResolveUnmatched(lib, meta, filter, { limit: Number(process.env.AI_RESOLVE_LIMIT) || 6 });
      } catch (e) {
        log('[AI] 未匹配条目分析失败：' + (e && e.message));
      }
    }

    writeJson(META_FILE, meta);
    broadcastSSE('library', { at: Date.now(), match: 'splits', done: n, finished: true });
    log(`拆分条目匹配完成：${n}/${targets.length}`);
    return { ok: true, total: targets.length, matched: n };
  } finally {
    splitMatchRunning = false;
  }
}

async function fetchAllCovers() {
  if (coverRunning) return;
  coverRunning = true;
  try {
    const lib = readJson(LIB_FILE, { shows: [] });
    const meta = readJson(META_FILE, {});
    let n = 0;
    for (const show of lib.shows || []) {
      await fetchMetaForShow(show, meta);
      if (++n % 10 === 0) log(`封面进度 ${n}/${lib.shows.length}`);
      await new Promise((r) => setTimeout(r, 350));
    }
    writeJson(META_FILE, meta);
    log('封面任务结束');
  } finally { coverRunning = false; }
}

// ================= Bangumi 收藏同步 =================
let COLL = { username: null, fetched: 0, map: {} };   // map: bgmId → {type, epStatus, rate, updatedAt}
const TYPE_LABEL = { 1: '想看', 2: '看过', 3: '在看', 4: '搁置', 5: '抛弃' };

async function bgmUsername() {
  if (!COLL.username) {
    const me = await bgmRequest('GET', '/v0/me');
    if (me && me.username) COLL.username = me.username;
  }
  if (!COLL.username) {
    const nx = await nextBgmRequest('/p1/me');
    if (nx.ok && nx.data && nx.data.username) COLL.username = nx.data.username;
  }
  return COLL.username;
}

// ---- 新版 API：官方 next.bgm.tv（走代理）/ 社区 next.bangumi.vip（直连）----
const NEXT_BGM_HOSTS = [
  { host: 'https://next.bgm.tv', viaProxy: true },
  { host: 'https://next.bangumi.vip', viaProxy: false },
];
const NEXT_BGM_UA = 'Bangumi/2.0.0 (iPhone; iOS 18.0; Build 2000)';

async function nextBgmRequest(urlPath, method = 'GET', body) {
  let last = { ok: false, status: 0, data: null, error: '网络错误' };
  for (const { host, viaProxy } of NEXT_BGM_HOSTS) {
    if (viaProxy && !(await detectProxy())) continue;
    const args = [];
    if (viaProxy) args.push('-x', CFG.proxy);
    else args.push('--noproxy', '*');
    args.push('-s', '--compressed', '--max-time', '25',
      '-A', NEXT_BGM_UA,
      '-H', 'Authorization: Bearer ' + CFG.bangumiToken,
      '-H', 'Accept: application/json');
    if (method !== 'GET') {
      args.push('-X', method, '-H', 'Content-Type: application/json');
      if (body !== undefined) args.push('-d', JSON.stringify(body));
    }
    args.push('-w', '\\n%{http_code}');
    args.push(host + urlPath);
    const r = await runCurl(args, 35000);
    if (r.err) { last = { ok: false, status: 0, data: null, error: '网络错误' }; continue; }
    const out = r.out || '';
    const nl = out.lastIndexOf('\n');
    const status = nl >= 0 ? Number(out.slice(nl + 1).trim()) : 0;
    const bodyText = nl >= 0 ? out.slice(0, nl) : out;
    let data = null;
    if (bodyText.trim()) {
      try { data = JSON.parse(bodyText); } catch {}
    }
    const ok = status >= 200 && status < 300 && (data !== null || !bodyText.trim());
    const result = {
      ok,
      status,
      data: data || {},
      error: ok ? null : (status === 429 ? 'RATE_LIMIT' : 'HTTP ' + status),
    };
    if (ok) return result;
    last = result;
    if (status === 429) return result;   // 限流时不要继续撞镜像
  }
  return last;
}

async function nextBgmUsername() {
  if (COLL.username) return COLL.username;
  const me = await nextBgmRequest('/p1/me');
  if (me.ok && me.data && me.data.username) COLL.username = me.data.username;
  return COLL.username;
}

/** 新版 API 拉收藏：一次返回全部条目，item.interest.type 就是收藏状态 */
async function fetchCollectionsNext() {
  const map = {};
  let total = 0;
  let offset = 0;
  for (;;) {
    let res = await nextBgmRequest(`/p1/collections/subjects?limit=100&offset=${offset}`);
    if (!res.ok || !res.data || !Array.isArray(res.data.data)) {
      // 镜像偶尔限流，稍等后重试一次
      await new Promise((r) => setTimeout(r, 1200));
      res = await nextBgmRequest(`/p1/collections/subjects?limit=100&offset=${offset}`);
    }
    const j = res.ok ? res.data : null;
    if (!j || !Array.isArray(j.data)) {
      return { ok: false, error: `next API offset=${offset} 请求失败（HTTP ${res.status || '?'}）` };
    }
    let got = 0;
    for (const it of j.data) {
      got++;
      if (Number(it.type) !== 2) continue;          // 只要动画（subject type 2）
      const interest = it.interest;
      if (!interest || !interest.type) continue;    // 没有收藏状态就跳过
      map[String(it.id)] = {
        type: Number(interest.type),
        epStatus: interest.epStatus || 0,
        rate: interest.rate || 0,
        updatedAt: interest.updatedAt ? new Date(interest.updatedAt * 1000).toISOString() : null,
        name: it.nameCN || it.name || '',
        eps: it.eps || 0,
      };
      total++;
    }
    const totalCount = Number(j.total) || 0;
    if (!got || offset + got >= totalCount) break;
    offset += got;
    if (offset > 5000) break;
    await new Promise((r) => setTimeout(r, 250));   // 避免镜像限流
  }
  return { ok: true, total, map };
}

/** 旧版 API 拉收藏（官方站/旧镜像），作为 next API 失败时的后备 */
async function fetchCollectionsV0() {
  if (!(await detectBgmHost())) return { ok: false, error: 'Bangumi 当前不可达（镜像和代理都不通）' };
  const username = await bgmUsername();
  if (!username) return { ok: false, error: '无法获取 Bangumi 用户名（token 可能失效）' };
  const map = {};
  let total = 0;
  let complete = true;
  let failure = '';
  for (const type of [1, 2, 3, 4, 5]) {
    let offset = 0;
    for (;;) {
      const j = await bgmRequest('GET', `/v0/users/${username}/collections?subject_type=2&type=${type}&limit=50&offset=${offset}`);
      // 任意一页失败都视为本次同步不完整：不能拿残缺结果覆盖旧缓存
      if (!j || !Array.isArray(j.data)) {
        complete = false;
        failure = `type=${type} offset=${offset} 请求失败`;
        break;
      }
      for (const it of j.data) {
        map[String(it.subject_id)] = {
          type,
          epStatus: it.ep_status || 0,
          rate: it.rate || 0,
          updatedAt: it.updated_at || null,
          name: (it.subject && (it.subject.name_cn || it.subject.name)) || '',
          eps: (it.subject && it.subject.eps) || 0,
        };
      }
      total += j.data.length;
      if (j.data.length < 50 || offset + 50 >= (j.total || 0)) break;
      offset += 50;
      if (offset > 2000) break;
    }
    if (!complete) break;
  }
  if (!complete) return { ok: false, error: failure };
  return { ok: true, total, map, username };
}

/** 写入收藏缓存：先做空数据保护，再备份上一版 */
function commitCollections(map, total, username, source) {
  const oldCount = Object.keys(COLL.map || {}).length;
  if (total === 0 && oldCount > 0) {
    log(`Bangumi 返回 0 条收藏（${source}），保留旧数据 ${oldCount} 条（确需清空请删除 ${COLL_FILE}）`);
    return { ok: false, error: 'Bangumi 返回 0 条收藏，已保留旧数据' };
  }
  try {
    if (fs.existsSync(COLL_FILE)) fs.copyFileSync(COLL_FILE, COLL_FILE + '.bak');
  } catch {}
  COLL = { username, fetched: Date.now(), map };
  writeJson(COLL_FILE, COLL);
  log(`Bangumi 收藏已同步（${source}）：${total} 条（账号 ${username}）`);
  return { ok: true, total, username, source };
}

async function fetchCollections() {
  if (!CFG.bangumiToken) return {ok:false, error:'请在软件设置中填写 Bangumi 令牌'};
  const oldCount = Object.keys(COLL.map || {}).length;
  const hasProxy = await detectProxy();
  let v0tried = false;
  let v0err = '';
  let nexterr = '';

  // 代理开着 → 优先官方 v0（更新最及时，也支持取消收藏）
  if (hasProxy) {
    v0tried = true;
    const v0 = await fetchCollectionsV0();
    if (v0.ok) return commitCollections(v0.map, v0.total, v0.username, 'v0 API 代理');
    v0err = v0.error || '未知';
    log(`代理接口拉取收藏失败（${v0err}），改用新版镜像接口…`);
  }

  // 代理关闭（或官方失败）→ 新版镜像 API（免代理）
  const next = await fetchCollectionsNext();
  if (next.ok) {
    const username = (await nextBgmUsername()) || '';
    return commitCollections(next.map, next.total, username, 'next API 免代理');
  }
  nexterr = next.error || '未知';
  log(`next API 拉取收藏失败（${nexterr}）${v0tried ? '' : '，尝试旧接口…'}`);

  // 代理关闭时再给旧镜像一次机会（多数情况鉴权会被拦，但保留兜底）
  if (!v0tried) {
    const v0 = await fetchCollectionsV0();
    if (v0.ok) return commitCollections(v0.map, v0.total, v0.username, 'v0 API');
    v0err = v0.error || '未知';
  }

  log(`Bangumi 收藏同步未完成（${v0err || nexterr}），保留旧数据 ${oldCount} 条`);
  return { ok: false, error: 'Bangumi 收藏同步未完成，已保留旧数据：' + (v0err || nexterr) };
}

// 写入限速：镜像约 10 次/分钟后会 429，代理走官方可以快一些
const BGM_WRITE_MIRROR_INTERVAL = 7000;
const BGM_WRITE_PROXY_INTERVAL = 1500;
let bgmWriteChain = Promise.resolve();
let bgmLastWriteAt = 0;
let bgmWriteBlockedUntil = 0;

function enqueueBgmWrite(fn) {
  const run = async () => {
    const now = Date.now();
    if (now < bgmWriteBlockedUntil) {
      return {
        ok: false,
        rateLimited: true,
        error: `Bangumi 写入限流，约 ${Math.ceil((bgmWriteBlockedUntil - now) / 1000)} 秒后再试`,
      };
    }
    const hasProxy = await detectProxy();
    const interval = hasProxy ? BGM_WRITE_PROXY_INTERVAL : BGM_WRITE_MIRROR_INTERVAL;
    const wait = Math.max(0, bgmLastWriteAt + interval - Date.now());
    if (wait) await new Promise((r) => setTimeout(r, wait));
    let res;
    try {
      res = await fn();
    } catch (e) {
      res = { ok: false, error: e && e.message ? e.message : '写入失败' };
    }
    bgmLastWriteAt = Date.now();
    if (res && res.rateLimited) bgmWriteBlockedUntil = Date.now() + 60 * 1000;
    return res;
  };
  const p = bgmWriteChain.then(run, run);
  bgmWriteChain = p.catch(() => {});
  return p;
}

/** 推送收藏状态：代理开着走官方 v0（连取消收藏都能用）；代理关着走新版镜像 API */
async function pushBgmType(bgmId, type) {
  return enqueueBgmWrite(async () => {
    const hasProxy = await detectProxy();
    const v0Path = `/v0/users/-/collections/${bgmId}`;
    const callV0 = () => type === 0
      ? bgmRequest('DELETE', v0Path)
      : bgmRequest('POST', v0Path, { type });

    if (hasProxy) {
      const r = await callV0();
      if (r && !r.title && !r.description) return { ok: true, source: 'v0 代理' };
      if (r && (r.title || r.description)) return { ok: false, error: `Bangumi 拒绝：${r.description || r.title}` };
      // r === null：代理链路失败，继续尝试免代理镜像
    }

    if (type >= 1 && type <= 5) {
      const nx = await nextBgmRequest(`/p1/collections/subjects/${encodeURIComponent(bgmId)}`, 'PUT', { type });
      if (nx.ok) return { ok: true, source: 'next' };
      if (nx.status === 429) {
        return { ok: false, rateLimited: true, error: '镜像写入限流（429），请稍后再试' };
      }
    }

    if (!hasProxy) {
      const r = await callV0();
      if (r && !r.title && !r.description) return { ok: true, source: 'v0' };
      if (r && (r.title || r.description)) return { ok: false, error: `Bangumi 拒绝：${r.description || r.title}` };
    }
    return { ok: false, error: 'Bangumi 请求失败（代理和镜像都不通）' };
  });
}

/** 在"拆分后"的库里查找条目（拆分条目的 id 形如 xxx#S2；也兼容原始 id） */
function findShowAny(showId) {
  const lib = enrichProgress(readJson(LIB_FILE, null));
  if (!lib || !Array.isArray(lib.shows)) return null;
  const id = String(showId == null ? '' : showId);
  let show = lib.shows.find((x) => x.id === id);
  if (!show) {
    const baseId = id.split('#')[0];
    show = lib.shows.find((x) => x.id === baseId) || lib.shows.find((x) => x.metaKey === baseId);
  }
  return show || null;
}

/** 把本地进度推送到 Bangumi（单部） */
/** 手动设置某部番在 Bangumi 的收藏状态（1想看 2看过 3在看 4搁置 5抛弃；0=取消收藏） */
async function setBgmState(show, meta, type) {
  const m = meta[show.id] || meta[show.metaKey || ''] || null;
  if (!m || !m.bgmId) return { ok: false, error: '这部番还没匹配到 Bangumi 条目' };
  const t = Number(type);
  if (![0, 1, 2, 3, 4, 5].includes(t)) return { ok: false, error: '无效的状态' };
  const pushed = await pushBgmType(m.bgmId, t);
  if (!pushed.ok) {
    if (t === 0) return { ok: false, error: '取消收藏暂不可用：旧接口需要代理，代理恢复后再试' };
    return { ok: false, error: pushed.error || 'Bangumi 请求失败（可能不可达）' };
  }
  const key = String(m.bgmId);
  if (t === 0) delete COLL.map[key];
  else COLL.map[key] = { ...(COLL.map[key] || {}), type: t, updatedAt: new Date().toISOString(), name: m.title };
  writeJson(COLL_FILE, COLL);
  appendLog({ action: 'bangumi-state', show: show.title, bgmId: m.bgmId, type: t });
  log(`设置 Bangumi 状态：${show.title} → ${t === 0 ? '取消收藏' : TYPE_LABEL[t]}`);
  return { ok: true, type: t, label: t === 0 ? '取消收藏' : TYPE_LABEL[t] };
}

// ================= 批量修改 Bangumi 状态 =================
let BGM_BATCH = null;

async function sleepWithCancel(job, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (job.cancel) return false;
    await new Promise((r) => setTimeout(r, Math.min(1000, Math.max(0, end - Date.now()))));
  }
  return !job.cancel;
}

async function startBgmBatch(showIds, type) {
  if (BGM_BATCH && BGM_BATCH.running) return { ok: false, error: '已有批量任务在进行中，请等它完成' };
  if (Date.now() < bgmWriteBlockedUntil) {
    return { ok: false, error: `Bangumi 写入限流，约 ${Math.ceil((bgmWriteBlockedUntil - Date.now()) / 1000)} 秒后再试` };
  }
  const t = Number(type);
  if (![0, 1, 2, 3, 4, 5].includes(t)) return { ok: false, error: '无效的状态' };
  const ids = [...new Set((Array.isArray(showIds) ? showIds : []).map(String))].slice(0, 200);
  if (!ids.length) return { ok: false, error: '没有选中番剧' };

  // 一次构建索引，避免每部都 enrichProgress 一遍
  const lib = enrichProgress(readJson(LIB_FILE, null));
  const byId = new Map(((lib && lib.shows) || []).map((s) => [s.id, s]));
  const meta = readJson(META_FILE, {});
  const targets = [];
  const skipped = [];
  for (const id of ids) {
    const show = byId.get(id) || byId.get(id.split('#')[0]);
    if (!show) { skipped.push({ id, reason: '找不到条目' }); continue; }
    const m = meta[show.id] || meta[show.metaKey || ''] || null;
    if (!m || !m.bgmId) { skipped.push({ id, title: show.title, reason: '未匹配 Bangumi' }); continue; }
    targets.push({ id: show.id, title: show.title, bgmId: m.bgmId });
  }
  if (!targets.length) return { ok: false, error: '选中的番剧都没有匹配 Bangumi', skipped };

  const job = {
    id: Date.now().toString(36) + Math.random().toString(36).slice(2, 6),
    type: t, running: true, cancel: false,
    total: targets.length, done: 0, ok: 0, failed: 0,
    skipped: skipped.length, current: '', errors: [],
    startedAt: Date.now(), finishedAt: null,
  };
  BGM_BATCH = job;
  const summary = () => ({ ...job, errors: job.errors.slice(-5) });
  broadcastSSE('bangumi-batch', summary());

  (async () => {
    for (const target of targets) {
      if (job.cancel) break;
      job.current = target.title;
      broadcastSSE('bangumi-batch', summary());

      // 遇到 429 不判失败：等冷却结束，重试同一部（最多 3 次）
      let r = null;
      let cancelled = false;
      for (let attempt = 0; attempt < 3 && !cancelled; attempt++) {
        r = await pushBgmType(target.bgmId, t);
        if (r.ok || !r.rateLimited) break;
        if (job.cancel) { cancelled = true; break; }
        const waitMs = Math.max(1000, bgmWriteBlockedUntil - Date.now());
        job.current = `${target.title}（限流，等待 ${Math.ceil(waitMs / 1000)} 秒）`;
        broadcastSSE('bangumi-batch', summary());
        if (!(await sleepWithCancel(job, waitMs))) { cancelled = true; break; }
        job.current = target.title;
        broadcastSSE('bangumi-batch', summary());
      }
      if (cancelled) break;

      job.done++;
      if (r && r.ok) {
        job.ok++;
        const key = String(target.bgmId);
        if (t === 0) delete COLL.map[key];
        else COLL.map[key] = { ...(COLL.map[key] || {}), type: t, updatedAt: new Date().toISOString(), name: target.title };
      } else {
        job.failed++;
        job.errors.push(`${target.title}：${(r && r.error) || '失败'}`);
      }
      broadcastSSE('bangumi-batch', summary());
    }
    try { writeJson(COLL_FILE, COLL); } catch {}
    job.running = false;
    job.finishedAt = Date.now();
    job.current = '';
    appendLog({ action: 'bangumi-batch', type: t, total: job.total, ok: job.ok, failed: job.failed, skipped: skipped.length, cancelled: !!job.cancel });
    log(`批量修改 Bangumi 状态：${job.ok}/${job.total} 成功，失败 ${job.failed}，跳过 ${skipped.length}${job.cancel ? '（已停止剩余）' : ''}`);
    broadcastSSE('bangumi-batch', summary());
  })().catch((e) => {
    job.running = false;
    job.finishedAt = Date.now();
    job.errors.push(String((e && e.message) || e));
    log('批量修改异常：', e && e.message);
    broadcastSSE('bangumi-batch', summary());
  });

  return { ok: true, job: { id: job.id, type: t, total: job.total, skipped } };
}

/** 自动同步（时间优先）：本地观看时间比 Bangumi 收藏更新时间新 → 推送状态；否则尊重 Bangumi */
let autoSyncRunning = false;
async function autoSyncBangumi() {
  if (autoSyncRunning) return { ok: true, skipped: true, msg: '同步进行中' };
  autoSyncRunning = true;
  try {
  // 先拉最新收藏，确保 updatedAt 是最新的；拉取不完整就直接跳过本次自动同步
  // （新版 API 免代理，不需要先探测 detectBgmHost）
  const fresh = await fetchCollections();
  if (!fresh.ok) return { ok: false, error: '拉取 Bangumi 收藏失败，跳过自动同步：' + (fresh.error || '') };
  const lib = enrichProgress(readJson(LIB_FILE, null));
  const meta = readJson(META_FILE, {});
  const pushed = [];
  const errs = [];
  for (const sh of (lib && lib.shows) || []) {
    const m = meta[sh.id] || meta[sh.metaKey || ''] || null;
    if (!m || !m.bgmId) continue;
    const col = COLL.map[String(m.bgmId)] || null;
    if (!col) continue;                           // 不自动新增收藏：只同步 Bangumi 里已有的条目
    const localAt = sh.lastAt || 0;
    if (!localAt) continue;                       // 本地没看过 → 不动
    const bgmAt = col && col.updatedAt ? Date.parse(col.updatedAt) : 0;
    if (bgmAt && localAt <= bgmAt + 60 * 1000) continue;   // Bangumi 更新过 → 以 Bangumi 为准
    const finished = sh.primaryCount > 0 && sh.finishedCount === sh.primaryCount;
    const wantType = finished ? 2 : 3;
    if (col && col.type === wantType) continue;   // 状态已一致
    // 不降级：Bangumi 已标记「看过」时，本地「在看」不覆盖（尊重已看完）
    if (col && col.type === 2 && wantType === 3) continue;
    // 不降级：Bangumi 已标记「抛弃/搁置」时，除非本地确看完，否则不覆盖
    if (col && (col.type === 4 || col.type === 5) && !finished) continue;
    const pushedRes = await pushBgmType(m.bgmId, wantType);
    if (pushedRes.ok) {
      COLL.map[String(m.bgmId)] = { ...(col || {}), type: wantType, updatedAt: new Date().toISOString(), name: m.title };
      pushed.push(`${sh.title} → ${TYPE_LABEL[wantType]}`);
      await new Promise((x) => setTimeout(x, 700));   // 限速
    } else {
      errs.push(`${sh.title}：${pushedRes.error || '推送失败'}`);
    }
  }
  writeJson(COLL_FILE, COLL);
  if (pushed.length) appendLog({ action: 'bangumi-auto-sync', pushed });
  log(`Bangumi 自动同步：推送 ${pushed.length} 部${errs.length ? '，失败 ' + errs.length : ''}`);
  return { ok: true, pushed: pushed.length, list: pushed.slice(0, 10), errors: errs.slice(0, 5) };
  } finally { autoSyncRunning = false; }
}

/** 把本地观看状态推送到 Bangumi（单部）
 *  ⚠️ Bangumi 的 ep_status 字段只对"书籍"有效，动画的"看到第几话"是靠逐集收藏实现的。
 *  这里只同步【收藏状态】（在看 / 看过），避免集数对应错误时标错进度。 */
async function pushShowToBangumi(show, meta) {
  const m = meta[show.id] || meta[show.metaKey || ''] || null;
  if (!m || !m.bgmId) return { ok: false, error: '这部番还没匹配到 Bangumi 条目，请先修正匹配' };
  const col = COLL.map[String(m.bgmId)] || null;
  const finished = show.primaryCount > 0 && show.finishedCount === show.primaryCount;
  const body = {};
  if (finished) {
    if (!col || col.type !== 2) body.type = 2;      // 看过
  } else if (show.watchedCount > 0) {
    if (!col || col.type !== 3) body.type = 3;      // 在看
  } else {
    return { ok: false, error: '本地还没有观看记录，无需推送' };
  }
  if (!Object.keys(body).length) return { ok: true, skipped: true, msg: 'Bangumi 状态已是最新，无需更新' };
  const pushed = await pushBgmType(m.bgmId, body.type);
  if (!pushed.ok) return { ok: false, error: pushed.error || '推送失败（网络或 token 问题）' };
  // 本地缓存同步
  COLL.map[String(m.bgmId)] = { ...(col || {}), type: body.type || (col && col.type) || 3, name: m.title };
  writeJson(COLL_FILE, COLL);
  appendLog({ action: 'bangumi-push', show: show.title, bgmId: m.bgmId, body });
  log(`推送 Bangumi：${show.title} → ${JSON.stringify(body)}`);
  return { ok: true, updated: body, typeLabel: body.type ? TYPE_LABEL[body.type] : null };
}

// ================= 修正匹配 / 改名 / 改分类 =================
/** 交换 watch_later 记录（目录改名后进度不丢） */
function migrateWatchLater(oldPath, newPath) {
  try {
    const a = path.join(CFG.watchLater, md5up(oldPath));
    const b = path.join(CFG.watchLater, md5up(newPath));
    if (fs.existsSync(a) && !fs.existsSync(b)) fs.renameSync(a, b);
  } catch (e) { log('watch_later 迁移失败：', e.message); }
}

/** 就地更新 library.json 中的路径（不触发全量重扫） */
function patchLibraryPaths(showId, oldDir, newDir) {
  const lib = readJson(LIB_FILE, null);
  if (!lib) return;
  const s = (lib.shows || []).find((x) => x.id === showId);
  if (!s) return;
  s.dir = newDir;
  for (const ep of s.episodes) {
    const np = ep.path.replace(oldDir, newDir);
    migrateWatchLater(ep.path, np);
    ep.path = np;
    ep.file = path.basename(np);
  }
  writeJson(LIB_FILE, lib);
}

async function fixMatch(showId, bgmId, doRename, moveRoot) {
  const meta = readJson(META_FILE, {});
  const show = findShowAny(showId);
  if (!show) return { ok: false, error: '找不到该条目（可能已重新扫描，请刷新页面）' };
  const baseId = show.metaKey || show.id;

  const result = { ok: true, renamed: null, moved: null, meta: null };

  // 1. 先从 Bangumi 拉该条目详情，更新 meta
  if (bgmId) {
    const detail = await bgmRequest('GET', `/v0/subjects/${bgmId}`);
    if (!detail) return { ok: false, error: '无法获取 Bangumi 条目详情' };
    const img = detail.images && (detail.images.large || detail.images.common || detail.images.medium);
    const cover = await downloadCover(showId, img);
    meta[show.id] = {
      source: 'bangumi',
      bgmId: detail.id,
      title: detail.name_cn || detail.name,
      nameJp: detail.name,
      cover: cover || (meta[showId] && meta[showId].cover) || null,
      rating: detail.rating && detail.rating.score ? detail.rating.score : null,
      date: detail.date || null,
      url: `https://bgm.tv/subject/${detail.id}`,
      matchScore: 1,
      matchQuery: '(手动指定)',
      needConfirm: false,
    };
    writeJson(META_FILE, meta);
    result.meta = meta[show.id] || meta[baseId] || null;
  }

  const properName = (meta[show.id] || meta[baseId] || {}).title || null;
  let curDir = show.dir;

  // 2. 重命名目录（仅当该条目是 root 下的子目录时）
  if (doRename && properName && curDir !== path.dirname(curDir)) {
    const parent = path.dirname(curDir);
    const isRootDir = CFG.roots.some((r) => r.path === curDir);
    if (!isRootDir) {
      let target = path.join(parent, properName.replace(/[\\/:*?"<>|]/g, '_'));
      if (fs.existsSync(target) && target.toLowerCase() !== curDir.toLowerCase()) {
        result.renameError = `目标已存在：${path.basename(target)}`;
      } else if (target !== curDir) {
        try {
          fs.renameSync(curDir, target);
          appendLog({ action: 'rename', from: curDir, to: target });
          patchLibraryPaths(baseId, curDir, target);
          result.renamed = { from: path.basename(curDir), to: path.basename(target) };
          curDir = target;
        } catch (e) {
          result.renameError = String(e.message || e);
        }
      }
    } else {
      result.renameError = '这项不是独立文件夹（位于扫描根目录），未重命名';
    }
  }

  // 3. 移动到其他分类目录（如 正追 → 完结）
  if (moveRoot) {
    const root = CFG.roots.find((r) => r.name === moveRoot);
    if (!root) result.moveError = '未知的分类目录';
    else if (!fs.existsSync(root.path)) result.moveError = `目标目录不存在：${root.path}`;
    else if (curDir === root.path || curDir.startsWith(root.path + path.sep)) result.moveError = '已经在这个分类里了';
    else {
      const target = path.join(root.path, path.basename(curDir));
      if (fs.existsSync(target)) result.moveError = `目标已存在：${target}`;
      else {
        try {
          fs.renameSync(curDir, target);
          appendLog({ action: 'move', from: curDir, to: target });
          patchLibraryPaths(baseId, curDir, target);
          result.moved = { to: root.name, target };
          curDir = target;
        } catch (e) { result.moveError = String(e.message || e); }
      }
    }
  }

  return result;
}

/** 把同一目录里混放的多季文件整理到「第一季 / 第二季…」子目录（会迁移观看进度） */
async function tidySeasons(showId) {
  const sub = findShowAny(showId);
  if (!sub) return { ok: false, error: '找不到该条目（请刷新页面后重试）' };
  const baseDir = sub.dir;
  // 直接扫描目录，保证整理的是当前磁盘上的真实文件
  const files = await findVideos(baseDir, CFG.maxDepth);
  if (!files.length) return { ok: false, error: '该目录下没有找到视频文件' };

  const groups = new Map();
  for (const f of files) {
    const lbl = sourceLabel(path.basename(f));
    const key = (lbl && lbl.season) || 'S1';
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(f);
  }
  const valid = [...groups.entries()].filter(([, v]) => v.length >= 1);
  if (valid.length < 2) return { ok: false, error: '没有检测到多个季/版本，无需整理' };

  const movedNames = [];
  const errors = [];
  const summary = [];
  for (const [key, paths] of valid) {
    const dirName = SEASON_CN[key] || key.replace('S', '第') + '季';
    const targetDir = path.join(baseDir, dirName);
    try {
      fs.mkdirSync(targetDir, { recursive: true });
    } catch (e) { errors.push(`${dirName}: 创建目录失败 ${e.message}`); continue; }
    let n = 0;
    for (const p of paths) {
      // 已经在目标子目录里的跳过
      if (path.dirname(p) === targetDir) { n++; continue; }
      const dest = path.join(targetDir, path.basename(p));
      if (fs.existsSync(dest)) { errors.push(`已存在同名文件：${dirName}/${path.basename(dest)}`); continue; }
      try {
        fs.renameSync(p, dest);
        migrateWatchLater(p, dest);
        movedNames.push(path.basename(p));
        n++;
      } catch (e) { errors.push(`${path.basename(p)}: ${e.message}`); }
    }
    summary.push(`${dirName} ${n} 个`);
  }
  appendLog({ action: 'tidy-seasons', dir: baseDir, moved: movedNames.length, summary, errors: errors.slice(0, 20) });
  log(`按季整理：${baseDir} → ${summary.join('、')}（移动 ${movedNames.length} 个）`);
  // 后台重扫，页面数据自动更新
  setTimeout(() => {
    scanLibrary({ dirs: [baseDir] }).catch((e) => log('定向扫描失败：', e.message));
  }, 300);
  return { ok: true, moved: movedNames.length, summary, errors: errors.slice(0, 6) };
}

// ================= HTTP 服务 =================
const MIME = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8', '.json': 'application/json; charset=utf-8',
  '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.webp': 'image/webp',
  '.svg': 'image/svg+xml', '.ico': 'image/x-icon',
};

function sendFile(req, res, file, status = 200, cache = 'no-cache') {
  fs.readFile(file, (err, data) => {
    if (err) { res.writeHead(404); res.end('not found'); return; }
    const ext = path.extname(file).toLowerCase();
    const mime = MIME[ext] || 'application/octet-stream';
    const isText = /\.(html|css|js|json|svg)$/.test(ext);
    const acceptsGzip = /gzip/i.test((req && req.headers && req.headers['accept-encoding']) || '');
    if (isText && acceptsGzip && data.length > 1024) {
      try {
        const gz = zlib.gzipSync(data, { level: 6 });
        res.writeHead(status, { 'Content-Type': mime, 'Content-Encoding': 'gzip', 'Content-Length': gz.length, 'Cache-Control': cache });
        res.end(gz);
        return;
      } catch { /* 回退 */ }
    }
    res.writeHead(status, { 'Content-Type': mime, 'Content-Length': data.length, 'Cache-Control': cache });
    res.end(data);
  });
}
let LIB_API_CACHE = null;
function playbackShows() {
  if (LIB_API_CACHE && LIB_API_CACHE.key === apiCacheKey()) return LIB_API_CACHE.shows;
  return buildLibraryResponse().shows;
}
function apiCacheKey() {
  const files = [LIB_FILE, META_FILE, COLL_FILE, CFG.progressFile, CFG.legacyProgressFile, CFG.durations, CFG.legacyDurations, CFG.watchHistory, CFG.watchLater];
  const parts = [];
  for (const f of files) {
    try { parts.push(fs.statSync(f).mtimeMs); } catch { parts.push(0); }
  }
  return parts.join('|');
}
const CN_MONTH = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9, '十': 10, '十一': 11, '十二': 12 };

/** 计算放送季度：优先 Bangumi 首播日期，其次根目录/文件夹名（26年四月、26年7月、春季…） */
function quarterForShow(s) {
  let y = null, m = null;
  const date = String(s.airDate || '');
  if (/^\d{4}-\d{2}/.test(date)) {
    y = Number(date.slice(0, 4));
    m = Number(date.slice(5, 7));
  }
  if (!y || !m) {
    const hay = [s.root, s.dir, s.title].filter(Boolean).join(' ');
    const ym = hay.match(/(20\d{2}|\d{2})\s*年\s*(?:(\d{1,2})\s*月|([一二三四五六七八九十]{1,2})\s*月|(春季|夏季|秋季|冬季|春|夏|秋|冬))/);
    if (ym) {
      y = String(ym[1]).length === 2 ? 2000 + Number(ym[1]) : Number(ym[1]);
      if (ym[2]) m = Number(ym[2]);
      else if (ym[3]) m = CN_MONTH[ym[3]] || null;
      else if (ym[4]) m = { '春': 4, '夏': 7, '秋': 10, '冬': 1 }[ym[4][0]] || null;
    }
  }
  if (!y || !m || m < 1 || m > 12) return { quarter: '', quarterLabel: '' };
  const q = Math.ceil(m / 3);
  return { quarter: `${y}-Q${q}`, quarterLabel: `${y} Q${q}` };
}

function buildLibraryResponse() {
  const lib = enrichProgress(readJson(LIB_FILE, null));
  const meta = readJson(META_FILE, {});
  if (lib && Array.isArray(lib.shows)) {
    lib.shows = dedupeShows(lib.shows);
    lib.shows = mergeOrphanKindSplits(lib.shows, meta);
    lib.shows = mergeSameBgmDuplicates(lib.shows, meta);
    if (lib.stats) {
      lib.stats.shows = lib.shows.length;
      lib.stats.episodes = lib.shows.reduce((n, s) => n + s.episodes.length, 0);
    }
  }
  if (lib) lib.bangumi = { username: COLL.username, fetched: COLL.fetched, count: Object.keys(COLL.map).length };
  if (lib && lib.shows) {
    for (const s of lib.shows) {
      // 只有条目自己（或第一季继承的父条目）有元数据；后面的季不共用父封面/日期，
      // 等自动匹配到各自的 Bangumi 条目后再显示
      const m = meta[s.id] || meta[s.metaKey || ''] || {};
      // 文件拆出来的独立季（小市民 第二季）：系列名去掉季名，卡片副标题显示第N季
      if (s.fileSplit && Number(m.seasonNo || 0) > 0) {
        const base = String(s.seriesTitle || s.title || '')
          .replace(/第\s*[一二三四五六七八九十\d]+\s*季.*$/, '')
          .replace(/[Ss]eason\s*\d+.*$/, '')
          .replace(/\b\d+(?:st|nd|rd|th)\s*Season\b.*$/i, '')
          .trim();
        if (base) {
          s.seriesTitle = base;
          if (!String(s.orderLabel || '').trim()) s.orderLabel = `第${m.seasonNo}季`;
        }
      }
      s.folderTitle = s.title;
      s.displayTitle = m.title || s.title;
      s.cover = m.cover ? `/covers/${m.cover}` : null;
      s.bgmTitle = m.title || null;
      s.rating = m.rating || null;
      s.bgmUrl = m.url || null;
      s.bgmId = m.bgmId || null;
      s.airDate = m.date || null;
      s.tags = Array.isArray(m.tags) ? m.tags : [];
      s.matchScore = m.matchScore != null ? m.matchScore : null;
      s.needConfirm = !!m.needConfirm;
      const orderText = String(s.orderLabel || '').trim();
      const partExtra = /^第\d+部$/.test(orderText) && s.subTitle
        && String(s.subTitle).trim() !== orderText
        && !orderText.includes(String(s.subTitle).trim())
        && !String(s.subTitle).includes(orderText)
        ? String(s.subTitle).trim()
        : '';
      const officialSeason = Number(m.seasonNo || 0);
      s.seasonNo = officialSeason;
      const orderForCard = officialSeason > 0 && /^第\d+部$/.test(orderText)
        ? `第${officialSeason}季`
        : orderText;
      const arcExtra = s.fileSplit && !orderText && s.subTitle
        && String(s.subTitle).trim() !== String(s.seriesTitle || '').trim()
        ? String(s.subTitle).trim()
        : '';
      s.cardSub = s.kindSplit
        ? orderForCard
        : [s.seriesTitle, orderForCard, partExtra || arcExtra].filter(Boolean).join(' · ');
      const q = quarterForShow(s);
      s.quarter = q.quarter;
      s.quarterLabel = q.quarterLabel;
      const col = s.bgmId && COLL.map[String(s.bgmId)];
      s.bgmStatus = col ? col.type : null;
      s.bgmStatusLabel = col ? TYPE_LABEL[col.type] : null;
      s.bgmEpStatus = col ? col.epStatus : null;
    }
    // 同一系列内按官方季号排（零之使魔本地目录顺序是 F/双月/三美姬，乱序）
    lib.shows.sort((a, b) => {
      const byRecent = (b.lastAt || 0) - (a.lastAt || 0);
      if (byRecent) return byRecent;
      const sa = a.seriesTitle || a.title, sb = b.seriesTitle || b.title;
      if (sa === sb) {
        const ka = Number(a.seasonNo || 0), kb = Number(b.seasonNo || 0);
        if (ka && kb && ka !== kb) return ka - kb;
        if (ka && !kb) return -1;
        if (!ka && kb) return 1;
      }
      return 0;
    });
    for (const s of lib.shows) {
      for (const ep of s.episodes) {
        // 合并版本或单集子目录可能改变相对路径。只省略能准确还原的完整路径。
        if (ep.file && ep.path === path.join(s.dir, ep.file)) delete ep.path;
        delete ep.at;
        delete ep.plays;
        delete ep.source;
      }
    }
  }
  return lib || { shows: [], stats: { shows: 0, episodes: 0 }, empty: true };
}

function sendBuffer(res, buf, gzipped, status = 200) {
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': buf.length,
    ...(gzipped ? { 'Content-Encoding': 'gzip' } : {}),
    'Cache-Control': 'no-cache',
  });
  res.end(buf);
}
function sendJson(res, obj, status = 200, compress = false) {
  let b = Buffer.from(JSON.stringify(obj));
  if (compress && b.length > 20 * 1024) {
    try {
      const gz = zlib.gzipSync(b, { level: 6 });
      res.writeHead(status, {
        'Content-Type': 'application/json; charset=utf-8',
        'Content-Encoding': 'gzip',
        'Content-Length': gz.length,
        'Cache-Control': 'no-cache',
      });
      res.end(gz);
      return;
    } catch { /* 回退未压缩 */ }
  }
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': b.length });
  res.end(b);
}
function readBody(req) {
  return new Promise((resolve) => {
    let b = '';
    req.on('data', (c) => (b += c));
    req.on('end', () => { try { resolve(JSON.parse(b || '{}')); } catch { resolve({}); } });
  });
}

const server = http.createServer(async (req, res) => {
  const host = String(req.headers.host || '');
  if (!/^(127\.0\.0\.1|localhost)(:\d+)?$/.test(host)) return sendJson(res, {error:'仅允许本机访问'}, 403);
  if (req.method !== 'GET' && req.headers.origin && req.headers.origin !== 'http://' + host) return sendJson(res, {error:'请求来源不匹配'}, 403);
  const u = new URL(req.url, 'http://x');
  const p = decodeURIComponent(u.pathname);
  try {
    if (p === '/api/health') return sendJson(res, {ok:true, app:'anime-library', version:'1.0.2-portable', appId:sha1(ROOT).slice(0,12), port:server.address().port});
    if (p === '/api/settings' && req.method === 'GET') return sendJson(res, Settings.view());
    if (p === '/api/settings' && req.method === 'POST') {
      if (aiBusy()) return sendJson(res, {ok:false, error:'扫描或资料更新中，请完成后再更改目录'}, 409);
      try {
        const saved = Settings.save(await readBody(req));
        Object.assign(CFG, Settings.load());
        PROG_CTX = null; LIB_API_CACHE = null;
        installProgressWatchers();
        broadcastSSE('library', {at:Date.now()});
        return sendJson(res, {ok:true, ...saved, settings:Settings.view()});
      } catch (e) { return sendJson(res, {ok:false, error:e.message}, 400); }
    }
    if (p === '/api/pick-path' && req.method === 'POST') {
      const body = await readBody(req);
      if (!['folder','mpv'].includes(body.kind)) return sendJson(res, {error:'未知选择器'}, 400);
      const launcher = path.join(__dirname, '番剧库.exe');
      if (!fs.existsSync(launcher)) return sendJson(res, {error:'请粘贴路径，或使用便携版的文件选择器'}, 400);
      const replyFile = path.join(DATA_DIR, 'picker-' + crypto.randomBytes(8).toString('hex') + '.txt');
      try {
        await new Promise((resolve, reject) => execFile(launcher, ['--pick-' + body.kind, replyFile], {windowsHide:true, timeout:300000}, err => err ? reject(err) : resolve()));
        const selected = fs.existsSync(replyFile) ? fs.readFileSync(replyFile, 'utf8').trim() : '';
        return sendJson(res, {ok:true, path:selected});
      } finally { try { fs.unlinkSync(replyFile); } catch {} }
    }
    if (p === '/api/player' && req.method === 'GET') return sendJson(res, await Player.status());
    if (p === '/api/player/control' && req.method === 'POST') {
      try { return sendJson(res, await Player.control((await readBody(req)).action)); }
      catch (e) { return sendJson(res, {ok:false, error:e.message}, 400); }
    }
    if (p === '/api/library') {
      const key = apiCacheKey();
      const acceptsGzip = /gzip/i.test(req.headers['accept-encoding'] || '');
      if (!LIB_API_CACHE || LIB_API_CACHE.key !== key) {
        const data = buildLibraryResponse();
        const json = Buffer.from(JSON.stringify(data));
        let gz = null;
        try { gz = zlib.gzipSync(json, { level: 6 }); } catch { /* 忽略 */ }
        LIB_API_CACHE = { key, json, gz, shows:data.shows };
      }
      if (acceptsGzip && LIB_API_CACHE.gz) return sendBuffer(res, LIB_API_CACHE.gz, true);
      return sendBuffer(res, LIB_API_CACHE.json, false);
    }

    if (p === '/api/scan' && req.method === 'POST') {
      if (aiTask.running || aiResolveRunning || aiClassifyRunning) return sendJson(res, {ok:false, error:'AI 扫描中，请稍候'}, 409);
      if (SCAN.running) return sendJson(res, { ok: false, error: '正在扫描中' }, 409);
      const body = await readBody(req);
      if (SCAN.running) return sendJson(res, { ok: false, error: '正在扫描中' }, 409);
      try { scanOptions(body); } catch (e) { return sendJson(res, { ok: false, error: e.message }, 400); }
      scanLibrary(body).catch((e) => log('扫描启动失败：', e.message));
      return sendJson(res, { ok: true, started: true, running: SCAN.running });
    }
    if (p === '/api/danmaku/prefetch' && req.method === 'POST') {
      if (!CFG.danmakuPrefetch || process.env.ANIME_LIBRARY_OFFLINE) return sendJson(res, {state:'skip'});
      const {showId} = await readBody(req);
      const show = typeof showId === 'string' && playbackShows().find(s => s.id === showId);
      if (!show) return sendJson(res, {state:'skip'}, 404);
      try { return sendJson(res, await Danmaku.prefetch(CFG, show)); }
      catch { return sendJson(res, {state:'skip'}); }
    }
    if (p === '/api/play' && req.method === 'POST') {
      const body = await readBody(req);
      const file = body.path;
      try {
        if (typeof file !== 'string' || !file) throw Error();
        await fsp.access(file);
      } catch { return sendJson(res, { ok: false, error: '文件不存在：' + file }, 400); }
      try {
        const sequence = CFG.autoNext ? Danmaku.playlist(playbackShows(), file) : [file];
        const result = await Player.play(file, sequence);
        log(`播放：${path.basename(file)}`);
        return sendJson(res, result);
      } catch (e) { return sendJson(res, { ok: false, error: String(e) }, 500); }
    }
    if (p === '/api/open-folder' && req.method === 'POST') {
      const body = await readBody(req);
      if (body.dir && fs.existsSync(body.dir)) {
        spawn('explorer.exe', [body.dir], { detached: true, stdio: 'ignore' }).unref();
        return sendJson(res, { ok: true });
      }
      return sendJson(res, { ok: false }, 400);
    }
    if (p === '/api/events') {
      res.writeHead(200, {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache, no-transform',
        Connection: 'keep-alive',
        'X-Accel-Buffering': 'no',
      });
      res.write('retry: 3000\n\n');
      SSE_CLIENTS.add(res);
      const heartbeat = setInterval(() => {
        try { res.write(': ping\n\n'); } catch { SSE_CLIENTS.delete(res); clearInterval(heartbeat); }
      }, 20000);
      res.on('close', () => { clearInterval(heartbeat); SSE_CLIENTS.delete(res); });
      return;
    }
    if (p === '/api/status') {
      const lib = readJson(LIB_FILE, null);
      return sendJson(res, {
        scanning: SCAN.running,
        scanProgress: { done: SCAN.done, total: SCAN.total, current: SCAN.current, mode: SCAN.mode, targets: SCAN.targets, startedAt: SCAN.startedAt },
        summary: SCAN.summary,
        scanError: SCAN.error,
        lastScanAt: SCAN.lastDone || (lib && lib.generated) || null,
        coverRunning,
        mpvOk: fs.existsSync(CFG.mpv),
        proxyOk: PROXY_OK,
        bgmHost: BGM_HOST,
        bgmViaProxy: BGM_VIA_PROXY,
        bangumi: { username: COLL.username, fetched: COLL.fetched, count: Object.keys(COLL.map).length },
        ai: aiStatus(),
      });
    }
    // ---- 扫描设置：根目录列表 / 子目录列表 ----
    if (p === '/api/roots') {
      return sendJson(res, CFG.roots.map((r) => ({ name: r.name, path: r.path, tag: r.tag })));
    }
    if (p === '/api/fslist') {
      const dir = u.searchParams.get('dir') || '';
      if (!dir || !scanRootFor(dir)) return sendJson(res, { error: '目录不在允许的根目录内' }, 400);
      try {
        const items = await fsp.readdir(dir, { withFileTypes: true });
        return sendJson(res, items
          .filter((i) => i.isDirectory() && !i.name.startsWith('.') && i.name !== '$RECYCLE.BIN')
          .map((i) => ({ name: i.name })));
      } catch (e) {
        return sendJson(res, { error: '读取失败：' + (e && e.message) }, 500);
      }
    }
    // ---- Bangumi 收藏 ----
    if (p === '/api/bangumi/refresh' && req.method === 'POST') {
      const r = await fetchCollections();
      return sendJson(res, r);
    }
    // 给拆分出来的季/章节单独匹配 Bangumi（正式名/封面/日期）
    if (p === '/api/match-splits' && req.method === 'POST') {
      const body = await readBody(req);
      matchSplitShows(Number(body.limit) || 0, String(body.filter || '')).catch((e) => log('拆分条目匹配失败：', e && e.message));
      return sendJson(res, { ok: true, started: true });
    }
    if (p === '/api/ai/status' && req.method === 'GET') return sendJson(res, aiStatus());
    if (p === '/api/ai/settings' && req.method === 'GET') return sendJson(res, AISettings.view());
    if (p === '/api/ai/settings' && req.method === 'POST') {
      const body = await readBody(req);
      if (aiBusy()) return sendJson(res, {ok:false, error:'扫描或资料更新中，请完成后再修改 AI 设置'}, 409);
      try {
        const settings = AISettings.save(body); AI.reloadConfig();
        return sendJson(res, {ok:true, settings});
      } catch (e) { return sendJson(res, {ok:false, error:e.message}, 400); }
    }
    if (p === '/api/ai/scan' && req.method === 'POST') {
      const body = await readBody(req);
      if (!AI.enabled()) return sendJson(res, {ok:false, error:'AI 尚未启用，请在 AI 设置中填写密钥并启用'}, 400);
      if (aiBusy()) return sendJson(res, {ok:false, error:'已有扫描或资料更新任务，请稍候'}, 409);
      const actions = [...new Set(Array.isArray(body.actions) ? body.actions : ['classify','resolve'])];
      if (!actions.length || actions.some(action => !['classify','resolve'].includes(action))) return sendJson(res, {ok:false, error:'请选择有效的 AI 扫描项目'}, 400);
      aiTask = {running:true, phase:'starting', startedAt:Date.now(), finishedAt:null, result:{}, error:null, warning:null};
      setImmediate(() => runManualAI(actions));
      return sendJson(res, {ok:true, started:true});
    }
    // AI：分析仍未匹配的条目（片名分析 → Bangumi → 联网搜索/抓取兜底）
    if (p === '/api/ai/resolve' && req.method === 'POST') {
      const body = await readBody(req);
      if (!AI.enabled()) return sendJson(res, {ok:false, error:'AI 尚未启用'}, 400);
      if (aiBusy()) return sendJson(res, {ok:false, error:'扫描或资料更新中，请稍候'}, 409);
      const lib = enrichProgress(readJson(LIB_FILE, null));
      const meta = readJson(META_FILE, {});
      aiResolveUnmatched(lib, meta, String(body.filter || ''), {
        limit: Number(body.limit) || 6,
        dryRun: !!body.dryRun,
      }).catch((e) => log('[AI] 分析失败：', e && e.message));
      return sendJson(res, { ok: true, started: true, ai: AI.stats() });
    }
    // AI：重新分类歧义文件（剧场版/特典/预告/菜单等）
    if (p === '/api/ai/classify' && req.method === 'POST') {
      const body = await readBody(req);
      if (!AI.enabled()) return sendJson(res, {ok:false, error:'AI 尚未启用'}, 400);
      if (aiBusy()) return sendJson(res, {ok:false, error:'扫描或资料更新中，请稍候'}, 409);
      aiClassifyPass(Number(body.limit) || 120, { force: !!body.force, dryRun: !!body.dryRun })
        .catch((e) => log('[AI] 分类失败：', e && e.message));
      return sendJson(res, { ok: true, started: true, ai: AI.stats() });
    }
    if (p === '/api/bangumi/push' && req.method === 'POST') {
      const body = await readBody(req);
      const meta = readJson(META_FILE, {});
      const show = findShowAny(body.showId);
      if (!show) return sendJson(res, { ok: false, error: '找不到该条目' }, 404);
      const r = await pushShowToBangumi(show, meta);
      return sendJson(res, r);
    }

    // 手动设置 Bangumi 收藏状态
    if (p === '/api/bangumi/state' && req.method === 'POST') {
      const body = await readBody(req);
      const meta = readJson(META_FILE, {});
      const show = findShowAny(body.showId);
      if (!show) return sendJson(res, { ok: false, error: '找不到该条目' }, 404);
      const r = await setBgmState(show, meta, body.type);
      return sendJson(res, r);
    }

    // 批量设置 Bangumi 收藏状态
    if (p === '/api/bangumi/batch-state' && req.method === 'POST') {
      const body = await readBody(req);
      const r = await startBgmBatch(body.showIds, body.type);
      return sendJson(res, r, r.ok ? 200 : 400);
    }
    if (p === '/api/bangumi/batch-status') {
      const job = BGM_BATCH
        ? { ...BGM_BATCH, errors: BGM_BATCH.errors.slice(-5) }
        : null;
      return sendJson(res, { ok: true, job });
    }
    if (p === '/api/bangumi/batch-cancel' && req.method === 'POST') {
      if (BGM_BATCH && BGM_BATCH.running) BGM_BATCH.cancel = true;
      return sendJson(res, { ok: true });
    }

    // 时间优先自动同步（页面打开时调用一次）
    if (p === '/api/bangumi/auto-sync' && req.method === 'POST') {
      const r = await autoSyncBangumi();
      return sendJson(res, r);
    }
    // ---- 修正匹配 ----
    if (p === '/api/bgm-search') {
      const q = u.searchParams.get('q') || '';
      if (!q) return sendJson(res, { ok: false, error: '缺少关键词' }, 400);
      const list = await bgmSearch(q);
      return sendJson(res, {
        ok: true,
        list: list.map((x) => ({
          bgmId: x.id,
          title: x.name_cn || x.name,
          nameJp: x.name,
          date: x.air_date || '',
          rating: x.rating && x.rating.score ? x.rating.score : null,
          img: x.images && (x.images.common || x.images.medium || x.images.small) || null,
        })),
      });
    }
    if (p === '/api/match-debug') {
      const q = u.searchParams.get('q') || '';
      const title = u.searchParams.get('title') || q;
      const list = await splitBgmSearch(q);
      const best = pickBest(title, list);
      return sendJson(res, {
        q, title, count: list.length,
        score: best && best.score,
        pick: best && best.pick ? { id: best.pick.id, name: best.pick.name, name_cn: best.pick.name_cn } : null,
        candidates: list.slice(0, 6).map((x) => ({ id: x.id, name: x.name, name_cn: x.name_cn })),
      });
    }
    if (p === '/api/fix' && req.method === 'POST') {
      const body = await readBody(req);
      const r = await fixMatch(body.showId, body.bgmId, !!body.rename, body.moveRoot || null);
      return sendJson(res, r);
    }
    if (p === '/api/tidy-seasons' && req.method === 'POST') {
      const body = await readBody(req);
      const r = await tidySeasons(body.showId);
      return sendJson(res, r);
    }
    // 对单条重新抓取 Bangumi 元数据（封面/日期/标签）
    if (p === '/api/rematch' && req.method === 'POST') {
      const body = await readBody(req);
      const show = findShowAny(body.showId);
      if (!show) return sendJson(res, { ok: false, error: '找不到条目' }, 404);
      const meta = readJson(META_FILE, {});
      const mk = show.id;
      if (body.clear) delete meta[mk];
      if (await detectBgmHost()) await fetchFromBangumi(show, meta);
      else await fetchFromDanmaku(show, meta);
      writeJson(META_FILE, meta);
      const m = meta[mk] || meta[show.metaKey || ''] || {};
      return sendJson(res, { ok: !!m.bgmId, bgmId: m.bgmId || null, title: m.title || null, tags: m.tags || [], date: m.date || null, score: m.matchScore != null ? m.matchScore : null, needConfirm: !!m.needConfirm, noresult: !!m.noresult });
    }

    if (p.startsWith('/covers/')) return sendFile(req, res, path.join(COVERS_DIR, path.basename(p)), 200, 'public, max-age=31536000, immutable');
    if (p === '/' || p === '') return sendFile(req, res, path.join(PUBLIC_DIR, 'index.html'));
    const safe = path.normalize(p).replace(/^([/\\])+/, '');
    const file = path.join(PUBLIC_DIR, safe);
    if (!file.startsWith(PUBLIC_DIR)) { res.writeHead(403); res.end(); return; }
    return sendFile(req, res, file);
  } catch (e) {
    console.error(e);
    sendJson(res, { error: String(e) }, 500);
  }
});

let progressWatchers = [];
let syncTimer = null, pushTimer = null;
function installProgressWatchers() {
  for (const watcher of progressWatchers) watcher.close();
  progressWatchers = [];
  if (!fs.existsSync(CFG.progressFile)) fs.writeFileSync(CFG.progressFile, '{}');
  const changed = () => {
    PROG_CTX = null; LIB_API_CACHE = null;
    clearTimeout(pushTimer);
    pushTimer = setTimeout(() => broadcastSSE('progress', {at:Date.now()}), 400);
    clearTimeout(syncTimer);
    if (CFG.autoSync && CFG.bangumiToken && !process.env.ANIME_LIBRARY_OFFLINE) syncTimer = setTimeout(() => autoSyncBangumi().catch(e => log('自动同步失败：', e.message)), 20000);
  };
  for (const file of [CFG.progressFile, CFG.legacyProgressFile]) {
    try { progressWatchers.push(fs.watch(path.dirname(file), (_, name) => { if (String(name) === path.basename(file)) changed(); })); } catch {}
  }
}
server.on('error', error => {
  if (error.code === 'EADDRINUSE' && !process.env.ANIME_LIBRARY_PORT && CFG.port < 8888) {
    CFG.port++; server.listen(CFG.port, '127.0.0.1');
  } else { console.error('服务启动失败：' + error.message); process.exitCode = 1; }
});
server.on('listening', () => {
  const port = server.address().port;
  Settings.write(path.join(DATA_DIR, 'runtime.json'), {port, pid:process.pid, appId:sha1(ROOT).slice(0,12), url:'http://127.0.0.1:' + port});
  log('番剧库服务已启动：http://127.0.0.1:' + port);
  installProgressWatchers();
  const cachedColl = readJson(COLL_FILE, null);
  if (cachedColl && cachedColl.map) COLL = cachedColl;
  const cached = readJson(LIB_FILE, null);
  if (cached) log('使用缓存库：' + ((cached.stats || {}).shows || (cached.shows || []).length) + ' 部');
  if (!process.env.ANIME_LIBRARY_OFFLINE) {
    if (cached) setTimeout(() => matchSplitShows().catch(e => log('拆分匹配失败：', e.message)), 5000);
    if (CFG.bangumiToken) setTimeout(() => fetchCollections().catch(() => {}), 1500);
    if (!cached && CFG.roots.length) scanLibrary().catch(e => log('扫描失败：', e.message));
  }
});
server.listen(CFG.port, '127.0.0.1');

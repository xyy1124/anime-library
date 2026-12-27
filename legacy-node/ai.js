'use strict';
/**
 * DeepSeek AI 辅助层
 *
 * 只做“建议”，不直接改文件：
 *  - normalizeTitle：把发布式目录/文件名分析成正式片名、季/部/剧场版序号、Bangumi 搜索词
 *  - classifyEpisodes：判断歧义文件是正片/剧场版/OVA/OPED/PV/菜单
 *  - search / fetchPage：DeepSeek 官方 Search / Fetch API，用于 Bangumi 查不到时的联网兜底
 *
 * 配置（界面保存的 data/ai-config.json 优先，未设置项回退到环境变量）：
 *   DEEPSEEK_API_KEY  必填；没有则整个 AI 层自动禁用
 *   DEEPSEEK_BASE_URL 默认 https://api.deepseek.com
 *   AI_MODEL          默认 deepseek-flash
 *   AI_ENABLED=0      强制关闭
 *   AI_MAX_CALLS      本轮对话调用上限，默认 80
 *   AI_MAX_SEARCH     本轮搜索调用上限，默认 20
 */

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const DATA_DIR = path.join(process.env.ANIME_LIBRARY_HOME || __dirname, 'data');
const CACHE_FILE = path.join(DATA_DIR, 'ai-cache.json');
const USAGE_FILE = path.join(DATA_DIR, 'ai-usage.json');

function readJson(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}

const AISettings = require('./ai-settings');
const CFG = AISettings.load();

let logger = (...a) => console.log(...a);
function setLogger(fn) { if (typeof fn === 'function') logger = fn; }
const log = (...a) => logger(...a);

const CACHE = readJson(CACHE_FILE, null) || {};
CACHE.version = 1;
for (const k of ['classify', 'titles', 'search', 'fetch']) {
  if (!CACHE[k] || typeof CACHE[k] !== 'object') CACHE[k] = {};
}

const todayKey = new Date().toISOString().slice(0, 10);
const savedUsage = readJson(USAGE_FILE, null);
const usage = {
  date: todayKey,
  chatCalls: 0, searchCalls: 0, fetchCalls: 0,
  promptTokens: 0, completionTokens: 0,
  estimatedCostCny: 0, lastError: null,
};
// 跨重启保留当天累计用量（只累计同一天；换日由 rollDay 清零）
if (savedUsage && savedUsage.date === todayKey) {
  for (const k of ['chatCalls', 'searchCalls', 'fetchCalls', 'promptTokens', 'completionTokens', 'estimatedCostCny']) {
    usage[k] = Number(savedUsage[k] || 0);
  }
}

let saveTimer = null;
function scheduleSave() {
  if (saveTimer) return;
  saveTimer = setTimeout(() => { saveTimer = null; flush(); }, 800);
}
function flush() {
  try {
    const tmp = CACHE_FILE + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(CACHE));
    fs.renameSync(tmp, CACHE_FILE);
  } catch (e) { log('缓存写入失败：' + e.message); }
  try {
    const tmp = USAGE_FILE + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(usage, null, 1));
    fs.renameSync(tmp, USAGE_FILE);
  } catch { /* 用量文件失败不影响主流程 */ }
}
process.on('exit', () => {
  try { if (saveTimer) { clearTimeout(saveTimer); saveTimer = null; } flush(); } catch { /* ignore */ }
});

const hash = (s) => crypto.createHash('sha1').update(String(s)).digest('hex').slice(0, 20);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function rollDay() {
  const d = new Date().toISOString().slice(0, 10);
  if (d !== usage.date) {
    usage.date = d;
    usage.chatCalls = 0; usage.searchCalls = 0; usage.fetchCalls = 0;
    usage.promptTokens = 0; usage.completionTokens = 0; usage.estimatedCostCny = 0;
  }
}
function isPeak() {
  const now = new Date();
  const bj = new Date(now.getTime() + (now.getTimezoneOffset() + 480) * 60000);
  const day = bj.getDay();
  if (day === 0 || day === 6) return false;
  const h = bj.getHours();
  return (h >= 9 && h < 12) || (h >= 14 && h < 18);
}
function priceFor() {
  const pro = /pro/i.test(CFG.model);
  const peak = isPeak();
  return pro
    ? { inMiss: peak ? 9 : 4.5, out: peak ? 27 : 13.5 }
    : { inMiss: peak ? 2 : 1, out: peak ? 8 : 4 };
}
function addChatUsage(u) {
  rollDay();
  usage.chatCalls++;
  usage.promptTokens += Number((u && u.prompt_tokens) || 0);
  usage.completionTokens += Number((u && u.completion_tokens) || 0);
  const p = priceFor();
  usage.estimatedCostCny += (Number((u && u.prompt_tokens) || 0) / 1e6) * p.inMiss
    + (Number((u && u.completion_tokens) || 0) / 1e6) * p.out;
}

function trimCache() {
  const cap = (obj, n) => {
    const ks = Object.keys(obj);
    if (ks.length <= n) return;
    ks.sort((a, b) => ((obj[a] && obj[a].at) || 0) - ((obj[b] && obj[b].at) || 0));
    for (const k of ks.slice(0, ks.length - n)) delete obj[k];
  };
  cap(CACHE.search, 200);
  cap(CACHE.fetch, 80);
  cap(CACHE.titles, 2000);
  cap(CACHE.classify, 8000);
}

async function postJSON(endpoint, body) {
  const res = await fetch(CFG.baseUrl + endpoint, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: 'Bearer ' + CFG.apiKey,
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(CFG.timeoutMs),
  });
  const text = await res.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* 非 JSON 错误页 */ }
  if (!res.ok) {
    const msg = (json && json.error && (json.error.message || json.error.type)) || text.slice(0, 200) || ('HTTP ' + res.status);
    throw new Error(msg);
  }
  if (!json) throw new Error('响应不是 JSON：' + text.slice(0, 120));
  return json;
}

function parseJsonContent(content) {
  let s = String(content || '').trim();
  s = s.replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '');
  try { return JSON.parse(s); } catch { /* 继续尝试截取 */ }
  const a = s.indexOf('{'), b = s.lastIndexOf('}');
  if (a >= 0 && b > a) {
    try { return JSON.parse(s.slice(a, b + 1)); } catch { /* ignore */ }
  }
  return null;
}

let chatChain = Promise.resolve();
function serialChat(fn) {
  const next = chatChain.then(fn, fn);
  chatChain = next.catch(() => {});
  return next;
}

async function chatJSON(system, user, maxTokens = 800) {
  if (!CFG.enabled) return null;
  if (usage.chatCalls >= CFG.maxChatCalls) {
    usage.lastError = '已达本轮对话调用上限';
    log('已达本轮对话调用上限，跳过');
    return null;
  }
  return serialChat(async () => {
    const body = {
      model: CFG.model,
      messages: [
        { role: 'system', content: system },
        { role: 'user', content: user },
      ],
      response_format: { type: 'json_object' },
      thinking: { type: CFG.thinking ? 'enabled' : 'disabled' },
      temperature: 0,
      max_tokens: maxTokens,
      stream: false,
    };
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const j = await postJSON('/chat/completions', body);
        const msg = j && j.choices && j.choices[0] && j.choices[0].message;
        addChatUsage(j && j.usage);
        const rawContent = (msg && (msg.content || msg.reasoning_content)) || '';
        const parsed = parseJsonContent(rawContent);
        if (parsed) {
          scheduleSave();
          return parsed;
        }
        log('AI 返回非 JSON：' + String(rawContent).slice(0, 140));
        body.messages = [
          { role: 'system', content: system + ' 只输出一个合法 JSON 对象，不要 Markdown、不要解释。' },
          { role: 'user', content: user },
        ];
        body.max_tokens = Math.max(maxTokens, 1200);
        log('AI 返回非 JSON，重试一次');
      } catch (e) {
        usage.lastError = e && e.message ? e.message : String(e);
        log('AI 请求失败：' + usage.lastError);
        if (attempt === 1) return null;
        await sleep(800);
      }
    }
    return null;
  });
}

/** 给一条本地条目做片名分析（带缓存，同样的目录/文件不会重复花 token） */
async function normalizeTitle(ctx) {
  if (!CFG.enabled) return null;
  const sample = (ctx && ctx.episodes ? ctx.episodes : []).slice(0, 4)
    .map((e) => `${e.name || ''} @ ${e.dir || ''}`).join('\n');
  const key = 't:' + hash([ctx && ctx.title, ctx && ctx.series_title, ctx && ctx.sub_title, sample].join('|'));
  const hit = CACHE.titles[key];
  if (hit && hit.value && Date.now() - hit.at < CFG.cacheTtlMs * 4) return hit.value;

  const system = '你是日本动画媒体库的片名分析器。只输出 JSON，不输出解释文字。';
  const user = `分析下面这条本地动画条目，给出正式作品名、季/部/剧场版序号，以及可用于 Bangumi 搜索的查询词。

标题：${(ctx && ctx.title) || ''}
系列名：${(ctx && ctx.series_title) || ''}
副标题/目录：${(ctx && ctx.sub_title) || ''}
内容类型提示：${(ctx && ctx.order_label) || ''}
文件/子目录样例：
${(ctx && ctx.episodes ? ctx.episodes : []).slice(0, 6).map((e, i) => `${i + 1}. ${e.name || ''} | 目录：${e.dir || ''}`).join('\n') || '（无）'}

输出 JSON，格式：{"series_title":"","specific_title":"","title_cn":"","title_jp":"","media_type":"tv|movie|ova|special|unknown","season_no":0,"movie_no":0,"year":0,"search_queries":[""],"confidence":0.0,"reason":""}
规则：search_queries 最多 4 个，优先中文正式名，其次日文名/英文名；不确定的字段用空字符串或 0；不要编造不存在的作品。`;

  const j = await chatJSON(system, user, 700);
  if (!j) return null;
  const mediaType = ['tv', 'movie', 'ova', 'special', 'unknown'].includes(j.media_type) ? j.media_type : 'unknown';
  const value = {
    series_title: String(j.series_title || ''),
    specific_title: String(j.specific_title || ''),
    title_cn: String(j.title_cn || ''),
    title_jp: String(j.title_jp || ''),
    media_type: mediaType,
    season_no: Number(j.season_no) || 0,
    movie_no: Number(j.movie_no) || 0,
    year: Number(j.year) || 0,
    search_queries: Array.isArray(j.search_queries) ? j.search_queries.map(String).filter(Boolean).slice(0, 4) : [],
    confidence: Math.max(0, Math.min(1, Number(j.confidence) || 0)),
    reason: String(j.reason || ''),
  };
  if (!value.search_queries.length) {
    for (const q of [value.title_cn, value.title_jp, value.specific_title]) {
      if (q && !value.search_queries.includes(q)) value.search_queries.push(q);
    }
  }
  CACHE.titles[key] = { value, at: Date.now() };
  trimCache();
  scheduleSave();
  return value;
}

/** 已缓存的 AI 分类（只返回置信度 >= 0.7 的结果，供 classifyEpisode 同步读取） */
function classifyCached(name, dir) {
  if (!CFG.enabled) return null;
  const hit = CACHE.classify['c:' + hash(String(name) + '|' + String(dir))];
  if (!hit || !hit.kind) return null;
  if (hit.confidence < 0.7) return null;
  return hit.kind;
}

/** 批量判断歧义文件；返回 [{i, kind, confidence, reason}]，同时写入缓存 */
async function classifyEpisodes(items, opts = {}) {
  const dryRun = !!opts.dryRun;
  if (!CFG.enabled || !Array.isArray(items) || !items.length) return [];
  const system = '你是动画文件分类器。kind 只能是 main（正片）、movie（剧场版）、ova（OVA/SP/特典/短剧/总集篇）、oped（片头片尾）、pv（预告/CM）、extra（菜单/扫描件/图集）。只输出 JSON。';
  const user = `判断下面每个文件的内容类型。
${items.map((it, i) => `${i + 1}. 文件名：${it.name}；父目录：${it.promptDir || it.dir || ''}`).join('\n')}

输出 JSON：{"items":[{"i":1,"kind":"movie","confidence":0.99,"reason":""}]}
规则：单个电影文件/名称或目录含 Movie26、剧场版 = movie；含 NCOP/NCED/Creditless = oped；含 预告/CM/PV = pv；含 菜单/Menu/Scans/Booklet/图集 = extra；含 OVA/OAD/SP/特典/总集篇/短篇 = ova；普通集号文件 = main。`;

  const j = await chatJSON(system, user, Math.min(2200, 320 + items.length * 90));
  if (!j || !Array.isArray(j.items)) return [];
  const out = [];
  for (const r of j.items) {
    const idx = Number(r.i) - 1;
    const it = items[idx];
    if (!it) continue;
    const kind = ['main', 'movie', 'ova', 'oped', 'pv', 'extra'].includes(r.kind) ? r.kind : null;
    if (!kind) continue;
    const confidence = Math.max(0, Math.min(1, Number(r.confidence) || 0));
    if (!dryRun) {
      CACHE.classify['c:' + hash(String(it.name) + '|' + String(it.dir || ''))] = {
        kind,
        confidence,
        reason: String(r.reason || ''),
        at: Date.now(),
      };
    }
    out.push({ i: idx + 1, kind, confidence, reason: String(r.reason || '') });
  }
  if (!dryRun) {
    trimCache();
    scheduleSave();
  }
  return out;
}

let searchChain = Promise.resolve();
function serialSearch(fn) {
  const next = searchChain.then(fn, fn);
  searchChain = next.catch(() => {});
  return next;
}

/** DeepSeek 官方网页搜索（每次成功请求计费，结果缓存 7 天） */
async function search(query, opts = {}) {
  if (!CFG.enabled || !query) return [];
  if (usage.searchCalls >= CFG.maxSearchCalls) {
    usage.lastError = '已达本轮搜索调用上限';
    log('已达本轮搜索调用上限，跳过');
    return [];
  }
  const count = Math.max(1, Math.min(10, Number(opts.count) || 5));
  const needContent = !!opts.needContent;
  const key = 's:' + hash(query + '|' + count + '|' + (needContent ? 1 : 0));
  const hit = CACHE.search[key];
  if (hit && Array.isArray(hit.results) && Date.now() - hit.at < CFG.cacheTtlMs) return hit.results;

  return serialSearch(async () => {
    try {
      rollDay();
      usage.searchCalls++;
      usage.estimatedCostCny += 0.005;
      const j = await postJSON('/v1/tools/search', {
        query: String(query).slice(0, 128),
        count,
        need_content: needContent,
      });
      const results = (j.results || []).map((r) => ({
        title: String(r.title || ''),
        url: String(r.url || ''),
        snippet: String(r.snippet || ''),
        summary: String(r.summary || ''),
        content: needContent ? String(r.content || '').slice(0, 6000) : '',
        site_name: r.site_name || null,
        date: r.date || null,
        authority: Number(r.authority == null ? -1 : r.authority),
        rerank_score: Number(r.rerank_score || 0),
      }));
      CACHE.search[key] = { results, at: Date.now() };
      trimCache();
      scheduleSave();
      return results;
    } catch (e) {
      usage.lastError = e && e.message ? e.message : String(e);
      log('AI 搜索失败：' + usage.lastError);
      return [];
    }
  });
}

/** DeepSeek 官方网页抓取（返回 Markdown；部分站点如 bgm.tv 会拒绝抓取） */
async function fetchPage(url) {
  if (!CFG.enabled || !url) return null;
  const key = 'f:' + hash(url);
  const hit = CACHE.fetch[key];
  if (hit && hit.value && Date.now() - hit.at < CFG.cacheTtlMs) return hit.value;

  return serialSearch(async () => {
    try {
      rollDay();
      usage.fetchCalls++;
      usage.estimatedCostCny += 0.005;
      const j = await postJSON('/v1/tools/fetch', { url: String(url).slice(0, 8192) });
      const value = {
        title: String(j.title || ''),
        content: String(j.content || '').slice(0, 12000),
      };
      CACHE.fetch[key] = { value, at: Date.now() };
      trimCache();
      scheduleSave();
      return value;
    } catch (e) {
      usage.lastError = e && e.message ? e.message : String(e);
      log('AI 抓取失败：' + usage.lastError);
      return null;
    }
  });
}

/** 让模型从搜索结果里提取正式片名/类型/季号；不编造，来源冲突时降低 confidence */
async function extractFromWeb(ctx, results) {
  const items = (results || []).slice(0, 5);
  if (!CFG.enabled || !items.length) return null;
  const system = '你是动画资料核对器。只根据给出的网页搜索结果提取信息，只输出 JSON。';
  const user = `本地条目信息：
标题：${(ctx && ctx.title) || ''}
系列名：${(ctx && ctx.series_title) || ''}
副标题：${(ctx && ctx.sub_title) || ''}

网页搜索结果：
${items.map((r, i) => `${i + 1}. ${r.title}\nURL：${r.url}\n摘要：${(r.summary || r.snippet || '').slice(0, 800)}\n正文：${(r.content || '').slice(0, 1200)}`).join('\n\n')}

输出 JSON：{"title_cn":"","title_jp":"","media_type":"tv|movie|ova|special|unknown","season_no":0,"movie_no":0,"year":0,"search_queries":[""],"confidence":0.0,"reason":"","evidence_urls":[""]}
规则：只提取网页明确写到的信息；来源冲突或没写清楚就把 confidence 调低；不要编造。`;

  const j = await chatJSON(system, user, 700);
  if (!j) return null;
  const mediaType = ['tv', 'movie', 'ova', 'special', 'unknown'].includes(j.media_type) ? j.media_type : 'unknown';
  const value = {
    title_cn: String(j.title_cn || ''),
    title_jp: String(j.title_jp || ''),
    media_type: mediaType,
    season_no: Number(j.season_no) || 0,
    movie_no: Number(j.movie_no) || 0,
    year: Number(j.year) || 0,
    search_queries: Array.isArray(j.search_queries) ? j.search_queries.map(String).filter(Boolean).slice(0, 4) : [],
    confidence: Math.max(0, Math.min(1, Number(j.confidence) || 0)),
    reason: String(j.reason || ''),
    evidence_urls: Array.isArray(j.evidence_urls) ? j.evidence_urls.map(String).slice(0, 5) : [],
  };
  if (!value.search_queries.length) {
    for (const q of [value.title_cn, value.title_jp]) {
      if (q && !value.search_queries.includes(q)) value.search_queries.push(q);
    }
  }
  return value;
}

function stats() {
  return {
    enabled: CFG.enabled,
    model: CFG.model,
    baseUrl: CFG.baseUrl,
    calls: usage.chatCalls + usage.searchCalls + usage.fetchCalls,
    chatCalls: usage.chatCalls,
    searchCalls: usage.searchCalls,
    fetchCalls: usage.fetchCalls,
    promptTokens: usage.promptTokens,
    completionTokens: usage.completionTokens,
    estimatedCostCny: Math.round(usage.estimatedCostCny * 10000) / 10000,
    cache: {
      classify: Object.keys(CACHE.classify).length,
      titles: Object.keys(CACHE.titles).length,
      search: Object.keys(CACHE.search).length,
      fetch: Object.keys(CACHE.fetch).length,
    },
    lastError: usage.lastError,
  };
}

module.exports = {
  enabled: () => CFG.enabled,
  reloadConfig: () => Object.assign(CFG, AISettings.load()),
  clearLastError: () => { usage.lastError = null; },
  config: () => ({ model: CFG.model, baseUrl: CFG.baseUrl, maxChatCalls: CFG.maxChatCalls, maxSearchCalls: CFG.maxSearchCalls }),
  setLogger,
  stats,
  normalizeTitle,
  classifyCached,
  classifyEpisodes,
  search,
  fetchPage,
  extractFromWeb,
};

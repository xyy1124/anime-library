'use strict';
const fs = require('fs');
const path = require('path');
const DATA = path.join(process.env.ANIME_LIBRARY_HOME || __dirname, 'data');
const FILE = path.join(DATA, 'ai-config.json');
const has = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
function read() { try { return JSON.parse(fs.readFileSync(FILE, 'utf8')); } catch { return {}; } }
function load() {
  const raw = read();
  const apiKey = has(raw, 'apiKey') ? raw.apiKey : (process.env.DEEPSEEK_API_KEY || '');
  return {
    apiKey,
    baseUrl: String(raw.baseUrl || process.env.DEEPSEEK_BASE_URL || 'https://api.deepseek.com').replace(/\/+$/, ''),
    model: raw.model || process.env.AI_MODEL || 'deepseek-flash',
    enabled: raw.enabled !== false && process.env.AI_ENABLED !== '0' && !!apiKey,
    thinking: raw.thinking === undefined ? process.env.AI_THINKING === '1' : !!raw.thinking,
    maxChatCalls: Number(raw.maxCalls || process.env.AI_MAX_CALLS || 80),
    maxSearchCalls: Number(raw.maxSearch || process.env.AI_MAX_SEARCH || 20),
    timeoutMs: Number(process.env.AI_TIMEOUT_MS || 45000),
    cacheTtlMs: 7 * 24 * 3600 * 1000,
  };
}
function view() {
  const raw = read(), cfg = load();
  return {enabled: cfg.enabled, requestedEnabled: raw.enabled !== false,
    keyConfigured: !!cfg.apiKey, keySource: cfg.apiKey ? (has(raw, 'apiKey') ? 'file' : 'environment') : 'none',
    disabledByEnvironment: process.env.AI_ENABLED === '0', model: cfg.model, baseUrl: cfg.baseUrl};
}
function save(input) {
  const next = {...read()};
  if (typeof input.enabled === 'boolean') next.enabled = input.enabled;
  if (typeof input.model === 'string') {
    const model = input.model.trim();
    if (!model || model.length > 120 || /[\r\n\0]/.test(model)) throw Error('请填写有效的模型名称');
    next.model = model;
  }
  if (typeof input.baseUrl === 'string') {
    let url;
    try { url = new URL(input.baseUrl.trim()); } catch { throw Error('请填写有效的 AI 服务地址'); }
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) throw Error('AI 服务地址应为 HTTP(S) 地址，不包含密钥或查询参数');
    next.baseUrl = input.baseUrl.trim().replace(/\/+$/, '');
  }
  if (input.clearKey) next.apiKey = '';
  else if (typeof input.apiKey === 'string' && input.apiKey.trim()) {
    const key = input.apiKey.trim();
    if (/[\r\n\0]/.test(key)) throw Error('AI 密钥不能包含换行');
    next.apiKey = key;
  }
  fs.mkdirSync(DATA, {recursive: true});
  const temp = FILE + '.tmp-' + process.pid;
  fs.writeFileSync(temp, JSON.stringify(next, null, 2)); fs.renameSync(temp, FILE);
  return view();
}
// Only the explicitly requested personal package uses this; never expose through HTTP.
function personalConfig() {
  const cfg = load();
  return {apiKey: cfg.apiKey, baseUrl: cfg.baseUrl, model: cfg.model, enabled: cfg.enabled,
    thinking: cfg.thinking, maxCalls: cfg.maxChatCalls, maxSearch: cfg.maxSearchCalls};
}
module.exports = {load, view, save, personalConfig};

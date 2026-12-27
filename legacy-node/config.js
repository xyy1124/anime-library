'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const ROOT = process.env.ANIME_LIBRARY_HOME || __dirname;
const DATA = path.join(ROOT, 'data');
const FILE = path.join(DATA, 'settings.json');
const read = (file, fallback) => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; } };
const hash = value => crypto.createHash('sha1').update(value).digest('hex').slice(0, 12);
function write(file, value) {
  fs.mkdirSync(path.dirname(file), {recursive: true});
  const temp = file + '.tmp-' + process.pid;
  fs.writeFileSync(temp, JSON.stringify(value, null, 2));
  fs.renameSync(temp, file);
}
function resolve(value) { return value ? path.resolve(ROOT, value) : ''; }
let raw = read(FILE, {});
function load() {
  const mpv = resolve(raw.mpv || '');
  const mpvConfig = path.join(path.dirname(mpv || ROOT), 'portable_config');
  return {
    port: Number(process.env.ANIME_LIBRARY_PORT || raw.port || 8788), mpv,
    roots: (raw.roots || []).map(r => ({...r, id: r.id || hash(r.path), path: resolve(r.path)})),
    watchLater: path.join(mpvConfig, '_cache', 'watch_later'),
    durations: path.join(DATA, 'durations.json'), progressFile: path.join(DATA, 'progress.json'),
    legacyProgressFile: path.join(mpvConfig, 'script-data', 'anime_library_progress.json'),
    legacyDurations: path.join(mpvConfig, 'script-data', 'anime_library_durations.json'),
    watchHistory: path.join(mpvConfig, 'script-data', 'watch_history.jsonl'),
    bangumiToken: process.env.BANGUMI_TOKEN || raw.bangumiToken || '',
    proxy: raw.proxy === undefined ? 'http://127.0.0.1:7890' : raw.proxy,
    autoSync: raw.autoSync !== false, reusePlayer: raw.reusePlayer !== false,
    autoNext: raw.autoNext !== false, danmakuPrefetch: raw.danmakuPrefetch !== false,
  };
}
function view() {
  const cfg = load();
  return {version: '1.0.2-portable', mpv: raw.mpv || '', mpvOk: !!cfg.mpv && fs.existsSync(cfg.mpv),
    roots: cfg.roots.map((r, i) => ({...r, path: raw.roots[i].path, available: fs.existsSync(r.path)})),
    proxy: cfg.proxy, tokenConfigured: !!cfg.bangumiToken, autoSync: cfg.autoSync,
    reusePlayer: cfg.reusePlayer, autoNext: cfg.autoNext, danmakuPrefetch: cfg.danmakuPrefetch, appDir: ROOT,
    setupNeeded: !cfg.mpv || !cfg.roots.length};
}
function validate(input) {
  if (!input || !Array.isArray(input.roots)) throw Error('请至少保留目录列表（可以为空）');
  if (input.roots.length > 50) throw Error('目录数量超过 50');
  const names = new Set(), paths = new Set(), ids = new Set();
  const roots = input.roots.map(r => {
    const name = String(r.name || '').trim(), dir = String(r.path || '').trim();
    if (!name || !dir || /[\r\n\0]/.test(dir + name)) throw Error('每个目录都需要名称和有效路径');
    const key = resolve(dir).toLowerCase();
    if (names.has(name) || paths.has(key)) throw Error('目录名称和路径不能重复');
    names.add(name); paths.add(key);
    const id = String(r.id || hash(key));
    if (ids.has(id)) throw Error('目录标识重复'); ids.add(id);
    return {id, name, path: dir, tag: String(r.tag || '正剧').trim() || '正剧'};
  });
  const mpv = String(input.mpv || '').trim();
  if (mpv && (!/^mpv\.(exe|com)$/i.test(path.basename(mpv)) || /[\r\n\0]/.test(mpv))) throw Error('请选择 mpv.exe 或 mpv.com');
  const proxy = String(input.proxy || '').trim();
  if (proxy && !/^https?:\/\/[^\s]+$/i.test(proxy)) throw Error('代理应为 http://127.0.0.1:7890 这样的地址，或留空');
  const next = {...raw, version: 1, roots, mpv, proxy,
    autoSync: !!input.autoSync, reusePlayer: !!input.reusePlayer, autoNext: !!input.autoNext,
    danmakuPrefetch: input.danmakuPrefetch ?? raw.danmakuPrefetch ?? true};
  if (input.clearToken) next.bangumiToken = '';
  else if (typeof input.bangumiToken === 'string' && input.bangumiToken.trim()) next.bangumiToken = input.bangumiToken.trim();
  return next;
}
// Changes only library records. No media files are moved or renamed.
function relocate(next) {
  const mappings = (raw.roots || []).map(old => {
    const fresh = next.roots.find(r => r.id === (old.id || hash(old.path)));
    return fresh && {from: resolve(old.path), to: resolve(fresh.path), oldName: old.name, name: fresh.name, tag: fresh.tag};
  }).filter(m => m && (m.from !== m.to || m.oldName !== m.name));
  if (!mappings.length) return {files: [], shows: 0};
  mappings.sort((a, b) => b.from.length - a.from.length);
  const mapPath = value => {
    for (const m of mappings) {
      const lower = value.toLowerCase(), old = m.from.toLowerCase();
      if (lower === old || lower.startsWith(old + path.sep)) return m.to + value.slice(m.from.length);
    }
    return value;
  };
  const lib = read(path.join(DATA, 'library.json'), {shows: []});
  const ids = new Map(); let shows = 0;
  for (const s of lib.shows || []) {
    if (!s.dir) continue;
    const fresh = mapPath(s.dir);
    if (fresh !== s.dir) { ids.set(hash(s.dir), hash(fresh)); shows++; }
  }
  const mapString = value => {
    const moved = mapPath(value);
    if (moved !== value) return moved;
    const match = value.match(/^([a-f0-9]{12})(.*)$/);
    return match && ids.has(match[1]) ? ids.get(match[1]) + match[2] : value;
  };
  const walk = value => {
    if (typeof value === 'string') return mapString(value);
    if (Array.isArray(value)) return value.map(walk);
    if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, v]) => [mapString(k), walk(v)]));
    return value;
  };
  const files = [];
  for (const name of ['library.json', 'meta.json', 'progress.json', 'durations.json']) {
    const file = path.join(DATA, name); if (!fs.existsSync(file)) continue;
    const before = fs.readFileSync(file);
    const data = walk(JSON.parse(before));
    if (name === 'library.json') for (const s of data.shows || []) {
      const match = mappings.find(m => s.root === m.oldName);
      if (match) {s.root = match.name; s.tag = match.tag;}
    }
    files.push({file, before, data});
  }
  return {files, shows};
}
function save(input) {
  const next = validate(input), changes = relocate(next);
  const backup = path.join(DATA, 'backups', new Date().toISOString().replace(/[:.]/g, '-'));
  const originals = changes.files.concat(fs.existsSync(FILE) ? [{file: FILE, before: fs.readFileSync(FILE), data: next}] : []);
  if (originals.length) {
    fs.mkdirSync(backup, {recursive: true});
    for (const item of originals) fs.writeFileSync(path.join(backup, path.basename(item.file)), item.before);
  }
  try {
    for (const item of changes.files) write(item.file, item.data);
    write(FILE, next); raw = next;
  } catch (error) {
    for (const item of originals) fs.writeFileSync(item.file, item.before);
    throw error;
  }
  return {migratedShows: changes.shows, backup: originals.length ? path.relative(ROOT, backup) : null};
}
module.exports = {ROOT, DATA, FILE, load, view, save, read, write, resolve};

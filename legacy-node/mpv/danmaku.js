'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const {spawn} = require('child_process');
const {read, write} = require('../config');

const active = new Map();
const cleaned = new Set();
const now = () => Math.floor(Date.now() / 1000);
const episodePath = (show, ep) => ep.path || path.join(show.dir, ep.file);

function sameRelease(show, ep) {
  return show.episodes.filter(e => e.kind === 'main' && (e.src || '') === (ep.src || '')
    && (e.season || '') === (ep.season || '') && (e.ver || '') === (ep.ver || ''));
}

function target(show) {
  if (!show) return null;
  const first = show.episodes.find(e => e.kind === 'main');
  const current = show.current;
  if (!first || !current) return first || null;
  if (current.kind !== 'main') return null;
  if (!current.finished) return current;
  const list = sameRelease(show, current);
  const pos = list.findIndex(e => episodePath(show, e) === episodePath(show, current));
  return pos < 0 ? null : list.slice(pos + 1).find(e => !e.finished
    && (current.num == null || e.num == null || e.num > current.num)) || null;
}

function playlist(shows, file) {
  const key = path.normalize(file).toLowerCase();
  for (const show of shows) {
    const ep = show.episodes.find(e => episodePath(show, e).toLowerCase() === key);
    if (!ep) continue;
    if (ep.kind !== 'main') break;
    const list = sameRelease(show, ep);
    const rest = list.slice(list.indexOf(ep) + 1).map(e => episodePath(show, e));
    return [...new Set([file, ...rest])];
  }
  return [file];
}

function remove(file) {
  try { fs.unlinkSync(file); } catch {}
}

function cleanOldJobs(dir) {
  if (cleaned.has(dir)) return;
  cleaned.add(dir);
  for (const name of fs.readdirSync(dir)) {
    if (!/^library-[a-f0-9]{64}\.json(?:\.[a-f0-9]{24}|\.tmp-\d+)?$/.test(name)) continue;
    const file = path.join(dir, name);
    try { if (Date.now() - fs.statSync(file).mtimeMs > 1200000) remove(file); } catch {}
  }
}

// Only a cached library episode may reach this function. No media probes, paths in
// command-line arguments or independent copy of MPV's matching and download rules.
function prefetch(cfg, show) {
  if (!cfg.danmakuPrefetch || !cfg.mpv || !/^mpv\.(exe|com)$/i.test(path.basename(cfg.mpv))) return {state:'skip'};
  const ep = target(show);
  if (!ep || !ep.file || !path.isAbsolute(show.dir)) return {state:'skip'};
  const video = episodePath(show, ep);
  const home = path.join(path.dirname(cfg.mpv), 'portable_config');
  const plugin = path.join(home, 'scripts', 'uosc_danmaku');
  if (!fs.existsSync(path.join(plugin, 'modules', 'library.lua'))) return {state:'skip'};
  const dir = path.join(home, 'script-data', 'uosc_danmaku_cache');
  const normalized = video.replace(/\\/g, '/').replace(/[A-Z]/g, c => c.toLowerCase());
  const key = crypto.createHash('sha256').update(normalized).digest('hex');
  const file = path.join(dir, 'library-' + key + '.json');
  if (active.has(file)) return active.get(file);
  if (active.size >= 2) return {state:'skip'};
  fs.mkdirSync(dir, {recursive:true});
  cleanOldJobs(dir);
  const prev = read(file, {});
  const report = state => ({state, num:ep.num});
  const age = now() - prev.created;
  if (age >= 0 && age < 1200 && prev.state === 'ready' && Number.isSafeInteger(prev.id)
      && fs.existsSync(path.join(dir, String(prev.id) + '.json'))) return report('ready');
  if (age >= 0 && age < 60 && prev.state === 'miss') return report('miss');
  const job = {state:'pending', created:now(), path:video, token:crypto.randomBytes(12).toString('hex')};
  const result = file + '.' + job.token;
  write(file, job);
  const task = new Promise(resolve => {
    let finished = false, heartbeat;
    function finish() {
      if (finished) return;
      finished = true;
      clearInterval(heartbeat);
      let state = 'skip';
      try {
        if (read(file, {}).token === job.token) {
          const answer = read(result, {});
          if (['ready','miss','matched'].includes(answer.state)) {
            fs.renameSync(result, file);
            state = answer.state;
          } else remove(file);
        }
      } catch { remove(file); }
      remove(result);
      resolve(report(state));
    }
    try {
      const args = ['--config-dir=' + home, '--idle=yes', '--force-window=no', '--terminal=no',
        '--load-scripts=no', '--scripts-clr', '--osc=no', '--ytdl=no', '--input-ipc-server=',
        '--vo=null', '--ao=null', '--save-position-on-quit=no', '--save-watch-history=no', '--script=' + plugin];
      const child = spawn(cfg.mpv, args, {cwd:path.dirname(cfg.mpv), windowsHide:true, stdio:'ignore',
        timeout:34000, env:{...process.env, ANIME_LIBRARY_DANMAKU_JOB:key}});
      child.once('error', finish);
      child.once('close', finish);
      heartbeat = setInterval(() => {
        try {
          if (read(file, {}).token === job.token) write(file, {...job, tick:now()});
        } catch {}
      }, 1200);
    } catch { finish(); }
  }).finally(() => active.delete(file));
  active.set(file, task);
  return task;
}

module.exports = {prefetch, target, playlist};

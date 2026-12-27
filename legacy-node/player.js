'use strict';
const fs = require('fs');
const path = require('path');
const net = require('net');
const crypto = require('crypto');
const {spawn, execFile} = require('child_process');
module.exports = function createPlayer(root, getConfig) {
  const key = crypto.createHash('sha1').update(root).digest('hex').slice(0, 12);
  const basePipe = process.platform === 'win32' ? '\\\\.\\pipe\\anime-library-' + key : path.join(root, 'data', 'mpv.sock');
  let pipe = basePipe;
  let launching = false;
  function command(command, timeout = 700) {
    return new Promise((resolve, reject) => {
      const socket = net.connect(pipe); let data = '', done = false;
      const finish = (error, value) => { if (done) return; done = true; clearTimeout(timer); socket.destroy(); error ? reject(error) : resolve(value); };
      const timer = setTimeout(() => finish(Error('MPV 未连接')), timeout);
      socket.on('error', e => finish(e));
      socket.on('connect', () => socket.write(JSON.stringify({command, request_id: 1}) + '\n'));
      socket.on('data', chunk => {
        data += chunk.toString('utf8'); let end;
        while ((end = data.indexOf('\n')) >= 0) {
          const line = data.slice(0, end); data = data.slice(end + 1);
          try { const msg = JSON.parse(line); if (msg.request_id === 1) finish(msg.error === 'success' ? null : Error(command[0] + ': ' + msg.error), msg.data); } catch {}
        }
      });
    });
  }
  async function status() {
    try {
      const values = await Promise.all(['path','pause','time-pos','duration','media-title'].map(p => command(['get_property', p]).catch(() => null)));
      return {connected: !!values[0], path: values[0], paused: values[1], position: values[2] || 0, duration: values[3] || 0, title: values[4] || ''};
    } catch { return {connected: false}; }
  }
  async function reveal() {
    await command(['set_property', 'force-window', 'yes']).catch(() => {});
    await command(['set_property', 'window-minimized', false]).catch(() => {});
    const pid = Number(await command(['get_property', 'pid']));
    if (process.platform !== 'win32') return {ok:true, windowShown:true};
    const helper = path.join(__dirname, 'runtime', 'player-window.exe');
    if (!fs.existsSync(helper)) throw Error('缺少播放器窗口组件，请完整解压新版便携包');
    const report = path.join(root, 'data', 'player-window-' + crypto.randomBytes(8).toString('hex') + '.json');
    try {
      await new Promise((resolve, reject) => execFile(helper, ['--show', String(pid), report], {windowsHide:true, timeout:4000}, err => err ? reject(err) : resolve()));
      const result = JSON.parse(fs.readFileSync(report, 'utf8'));
      if (!result.ok) throw Error(result.error || '未能恢复 MPV 窗口');
      return {ok:true, windowShown:!!result.shown};
    } finally { try { fs.unlinkSync(report); } catch {} }
  }
  async function revealAfterPlay() {
    try {
      const result = await reveal();
      return {windowShown:result.windowShown, ...(result.windowShown ? {} : {warning:'播放已启动，窗口尚未就绪；可点「显示 MPV」恢复窗口'})};
    } catch (error) { return {windowShown:false, warning:'播放已启动，显示窗口失败：' + error.message}; }
  }
  async function play(file, episodes = []) {
    const cfg = getConfig();
    if (!cfg.mpv || !fs.existsSync(cfg.mpv)) throw Error('请先在「软件设置」中选择 MPV');
    if (launching) throw Error('MPV 正在启动，请稍候');
    const queue = cfg.autoNext && episodes.length ? episodes.slice(episodes.indexOf(file)) : [file];
    if (!queue.length || queue[0] !== file) queue.splice(0, queue.length, file);
    if (cfg.reusePlayer) {
      try {
        await command(['get_property', 'idle-active']);
        await command(['loadfile', file, 'replace']);
        for (const next of queue.slice(1)) await command(['loadfile', next, 'append']);
        await command(['set_property', 'pause', false]);
        return {ok: true, reused: true, queued: queue.length, ...await revealAfterPlay()};
      } catch (e) { if (!['ENOENT','ECONNREFUSED'].includes(e.code) && e.message !== 'MPV 未连接') throw e; }
    }
    launching = true;
    try {
      if (!cfg.reusePlayer) pipe = basePipe + '-' + Date.now();
      const playlist = path.join(root, 'data', 'play-' + Date.now() + '.m3u');
      fs.writeFileSync(playlist, '#EXTM3U\n' + queue.join('\n') + '\n');
      const args = ['--input-ipc-server=' + pipe, '--force-window=immediate', '--window-minimized=no',
        '--script=' + path.join(root, 'mpv', 'anime_library_bridge.lua'),
        '--script-opts-append=anime_library_bridge-data_dir=' + path.join(root, 'data').replace(/\\/g, '/'),
        '--script-opts-append=uosc-autoload=no', '--playlist=' + playlist];
      await new Promise((resolve, reject) => {
        // MPV is the user's visible player. windowsHide would hide its video window, not just a console.
        const child = spawn(cfg.mpv, args, {detached: true, stdio: 'ignore', cwd: path.dirname(cfg.mpv), windowsHide: false});
        child.once('error', reject); child.once('spawn', () => { child.unref(); resolve(); });
      });
      for (let attempt = 0; attempt < 20; attempt++) {
        try { await command(['get_property','idle-active'], 300); break; }
        catch { await new Promise(resolve => setTimeout(resolve, 100)); }
      }
      setTimeout(() => { try { fs.unlinkSync(playlist); } catch {} }, 60000).unref();
      return {ok: true, reused: false, queued: queue.length, ...await revealAfterPlay()};
    } finally { launching = false; }
  }
  async function control(action) {
    if (action === 'show') {
      const result = await reveal();
      if (!result.windowShown) throw Error('MPV 窗口尚未创建，请稍后再试');
      return result;
    }
    const commands = {pause: ['cycle','pause'], next: ['playlist-next','weak'], previous: ['playlist-prev','weak']};
    if (!commands[action]) throw Error('未知播放操作');
    await command(commands[action]); return {ok: true};
  }
  return {play, status, control, command, reveal};
};

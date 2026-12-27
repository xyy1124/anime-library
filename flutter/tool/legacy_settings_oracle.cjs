'use strict';
// 对照测试用：加载旧版 config.js（ROOT = ANIME_LIBRARY_HOME）并执行 view / validate / save。
//
// 用法：
//   node legacy_settings_oracle.cjs <legacyRoot> view <outFile>
//   node legacy_settings_oracle.cjs <legacyRoot> validate <inputFile> <outFile>
//   node legacy_settings_oracle.cjs <legacyRoot> save <inputFile> <outFile>
// 每个进程只执行一个动作、只服务一个数据根目录。
const fs = require('fs');
const path = require('path');

const [, , legacyRoot, action, a, b] = process.argv;
const outFile = action === 'view' ? a : b;

function finish(payload, code) {
  try {
    fs.writeFileSync(outFile, JSON.stringify(payload));
  } catch (_) {}
  if (code) process.exitCode = code;
}

function loadConfig(legacyRootDir) {
  const configPath = path.join(legacyRootDir, 'config.js');
  const source = fs.readFileSync(configPath, 'utf8') +
    '\n;module.exports.validate = validate; module.exports.relocate = relocate;\n';
  const mod = { exports: {} };
  const fn = new Function('require', 'module', 'exports', '__dirname', '__filename', 'process', source);
  fn(require, mod, mod.exports, path.dirname(configPath), configPath, process);
  return mod.exports;
}

(async () => {
  try {
    if (!legacyRoot || !action) throw new Error('usage: legacy_settings_oracle.cjs <legacyRoot> <view|validate|save> ...');
    const Settings = loadConfig(legacyRoot);
    if (action === 'view') {
      finish({ ok: true, value: Settings.view() });
      return;
    }
    if (action === 'validate' || action === 'save') {
      const input = JSON.parse(fs.readFileSync(a, 'utf8'));
      try {
        const value = action === 'validate' ? Settings.validate(input) : Settings.save(input);
        finish({ ok: true, value });
      } catch (e) {
        finish({ ok: false, error: String((e && e.message) || e) });
      }
      return;
    }
    throw new Error('unknown action ' + action);
  } catch (e) {
    finish({ ok: false, error: String((e && e.message) || e) }, 1);
  }
})();

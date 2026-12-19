// 在本机 Docker 的 OpenWrt 25.12 容器里测试路由器插件，不碰真实路由器。要先启动 Docker Desktop。
//   npm run test:router          单测 + 集成（装插件、经 ubus 调方法、卸载）
//   npm run test:router unit     只跑其中一部分：unit / integration / subs（默认三部分并行）
//   npm run test:router e2e      容器里起 uhttpd + rpcd + 插件，用 App 的真实连接器（vitest）从本机去连
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const IMAGE = 'openwrt/rootfs:x86-64-25.12.6';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const env = { ...process.env, MSYS_NO_PATHCONV: '1' };
const base = ['--rm', '--cap-add', 'NET_ADMIN', '-v', `${root}:/src:ro`];
const mode = process.argv[2];

// 测试装的是真正发出去的安装包
if (spawnSync('node', [path.join(root, 'scripts/build-router-plugin.mjs')], { stdio: 'inherit' }).status !== 0) process.exit(1);

function docker(args, opts = {}) {
  const r = spawnSync('docker', args, { stdio: 'inherit', env, ...opts });
  if (r.error) console.error('启动 docker 失败：', r.error.message);
  return r.status ?? 1;
}

if (mode !== 'e2e') {
  const parts = mode ? [mode] : ['unit', 'integration', 'subs'];
  const codes = await Promise.all(parts.map(p => new Promise(res => {
    const t0 = Date.now();
    const c = spawn('docker', ['run', ...base, IMAGE, 'sh', '/src/router-plugin/test/run.sh', p], { env });
    let buf = '';
    c.stdout.on('data', d => (buf += d));
    c.stderr.on('data', d => (buf += d));
    c.on('error', e => { buf += `启动 docker 失败：${e.message}`; });
    c.on('close', code => { console.log(`── ${p}（${Math.round((Date.now() - t0) / 1000)} 秒）\n${buf.trimEnd()}`); res(code ?? 1); });
  })));
  process.exit(codes.some(Boolean) ? 1 : 0);
}

const name = `homenet-e2e-${process.pid}`;
const port = 18000 + (process.pid % 1000);
const srv = spawn('docker', ['run', ...base, '--name', name, '-p', `127.0.0.1:${port}:80`, IMAGE, 'sh', '/src/router-plugin/test/e2e-serve.sh'], { env });
let out = '';
const ready = new Promise((res, rej) => {
  const t = setTimeout(() => rej(new Error('容器 60 秒内没有就绪：\n' + out)), 60000);
  const on = d => { out += d; if (out.includes('E2E-READY')) { clearTimeout(t); setTimeout(res, 1000); } };
  srv.stdout.on('data', on);
  srv.stderr.on('data', on);
  srv.on('exit', c => rej(new Error(`容器提前退出（${c}）：\n${out}`)));
});
let code = 1;
try {
  await ready;
  const r = spawnSync('npx', ['vitest', 'run', 'src/lib/connectors/__tests__/plugin.e2e.test.ts'], {
    stdio: 'inherit', shell: true, cwd: root, env: { ...env, HOMENET_E2E_URL: `http://127.0.0.1:${port}` },
  });
  code = r.status ?? 1;
} catch (e) {
  console.error(e.message);
} finally {
  spawnSync('docker', ['stop', '-t', '1', name], { env, stdio: 'ignore' });
}
process.exit(code);

// 打路由器插件安装包：router-plugin/dist/homectl-<版本>.tar.gz，解压出 homectl-<版本>/ 目录（不能叫 homectl：/tmp/homectl 是插件的运行目录），里面 sh install.sh 即可安装。
import { cpSync, mkdirSync, readFileSync, rmSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const dir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../router-plugin');
const ver = readFileSync(path.join(dir, 'VERSION'), 'utf8').trim();
const stage = path.join(dir, 'dist/.stage'), pkg = path.join(stage, `homectl-${ver}`);
rmSync(stage, { recursive: true, force: true });
mkdirSync(pkg, { recursive: true });
for (const f of ['files', 'install.sh', 'uninstall.sh', 'VERSION', 'README.md']) cpSync(path.join(dir, f), path.join(pkg, f), { recursive: true });
const out = `homectl-${ver}.tar.gz`;
// 相对路径传给 tar：Windows 上 Git 的 GNU tar 会把 D: 当成远程主机
const r = spawnSync('tar', ['--force-local', '-czf', `../${out}`, `homectl-${ver}`], { cwd: stage, stdio: 'inherit' });
rmSync(stage, { recursive: true, force: true });
if (r.status !== 0) process.exit(r.status ?? 1);
console.log(`router-plugin/dist/${out}`);

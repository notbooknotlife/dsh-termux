#!/data/data/com.termux/files/usr/bin/bash
# ============================================================================
# dsh0.3/install.sh
# Termux 上安装官方 DeepSeek Harness 0.3.x 的「薄移植层」安装器
#
# 设计原则（与旧版 dsh-termux-deploy.sh 的区别）：
#   1. 官方包树交给 npm 原样安装（-g + 精确版本），不改 @deepseek-ai/* 内部代码
#   2. 唯一需要替换的包内文件是 node-addon-require-builtin/lib/index.js
#      （它没有 Android/bionic 预编译，而 0.3.0 profile 启动必经）
#      → 用 sha256 三态校验重放：上游文件变了就拒绝改并报 PATCH_CONFLICT
#   3. wrapper / shell 集成都在包外（$PREFIX/bin/dsh-termux、~/.dsh-termux），
#      npm 升级重装不会和它抢文件
#   4. 任何一步失败 → 非零退出；最后起一次真实 web 做冒烟，而不是只看"装完"
#
# 用法: bash install.sh [--version <精确版本>] [--skip-pkg] [--skip-smoke] [--no-start]
# ============================================================================
set -euo pipefail

DEFAULT_VERSION="0.3.0-rc.3"
DSH_VERSION="${DSH_VERSION:-$DEFAULT_VERSION}"
SKIP_PKG=0
SKIP_SMOKE=0
START_AFTER=1

usage() {
  cat <<'EOF'
用法: bash install.sh [选项]

选项:
  --version <ver>   指定 DSH 精确版本（默认 0.3.0-rc.3）
  --skip-pkg        缺少工具链时不自动执行 pkg install
  --skip-smoke      跳过最后的 web 冒烟测试（不推荐）
  --no-start        安装完不自动启动服务（只安装，之后输入 dsh 手动启动）
  -h, --help        显示本帮助
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      [ $# -ge 2 ] || { echo "缺少 --version 的值" >&2; exit 2; }
      DSH_VERSION="$2"; shift 2 ;;
    --skip-pkg) SKIP_PKG=1; shift ;;
    --skip-smoke) SKIP_SMOKE=1; shift ;;
    --no-start) START_AFTER=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$DSH_VERSION" in
  [0-9]*.*.*) ;;
  *) echo "版本号必须是精确的 x.y.z（含预发布后缀也可，如 0.3.0-rc.3）: $DSH_VERSION" >&2; exit 2 ;;
esac

# ---------------------------------------------------------------- 基础环境
if [ -z "${PREFIX:-}" ] || [ ! -d "${PREFIX:-/nonexistent}" ]; then
  echo "错误: 未检测到 Termux 环境（PREFIX 为空）。本脚本只能在 Termux 中运行。" >&2
  exit 1
fi
: "${HOME:?HOME 未设置}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

STATE_DIR="$HOME/.dsh-termux"
PORT_DIR="$STATE_DIR/port"
CACHE_DIR="$STATE_DIR/cache"
LOG_DIR="$STATE_DIR/logs"
BACKUP_DIR="$STATE_DIR/backups"
MANIFEST="$STATE_DIR/manifest.json"
mkdir -p "$STATE_DIR" "$PORT_DIR" "$CACHE_DIR" "$LOG_DIR" "$BACKUP_DIR"
LOG_FILE="$LOG_DIR/install-$(date +%Y%m%d-%H%M%S).log"
: >"$LOG_FILE"

if [ -t 1 ]; then
  C_I=$'\033[1;36m'; C_OK=$'\033[1;32m'; C_W=$'\033[1;33m'; C_E=$'\033[1;31m'; C_0=$'\033[0m'
else
  C_I=''; C_OK=''; C_W=''; C_E=''; C_0=''
fi
_ts() { date '+%H:%M:%S'; }
step() { printf '\n%s== %s ==%s\n' "$C_I" "$*" "$C_0"; printf '%s [step] %s\n' "$(_ts)" "$*" >>"$LOG_FILE"; }
info() { printf '%s[info]%s %s\n' "$C_I" "$C_0" "$*"; printf '%s [info] %s\n' "$(_ts)" "$*" >>"$LOG_FILE"; }
ok()   { printf '%s[ ok ]%s %s\n' "$C_OK" "$C_0" "$*"; printf '%s [ok] %s\n' "$(_ts)" "$*" >>"$LOG_FILE"; }
warn() { printf '%s[warn]%s %s\n' "$C_W" "$C_0" "$*" >&2; printf '%s [warn] %s\n' "$(_ts)" "$*" >>"$LOG_FILE"; }
die()  { printf '%s[err ]%s %s\n' "$C_E" "$C_0" "$*" >&2; printf '%s [err] %s\n' "$(_ts)" "$*" >>"$LOG_FILE"; exit 1; }

sha256_of() {
  node -e 'const fs=require("fs"),c=require("crypto");process.stdout.write(c.createHash("sha256").update(fs.readFileSync(process.argv[1])).digest("hex"))' "$1"
}

# 升级/重装前停掉正在运行的 dsh web（按 /proc cmdline 识别，只碰 DSH 自己）
stop_running_dsh_web() {
  local d p cmd pids="" i=0 still=0
  for d in /proc/[0-9]*; do
    p="${d#/proc/}"; [ -r "$d/cmdline" ] || continue
    cmd="$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null || true)"
    case "$cmd" in *"/@deepseek-ai/dsh/lib/bin.js"*" web"*) pids="$pids $p" ;; esac
  done
  [ -n "$pids" ] || return 0
  for p in $pids; do kill -TERM "$p" 2>/dev/null || true; done
  while [ "$i" -lt 25 ]; do
    still=0
    for p in $pids; do
      if kill -0 "$p" 2>/dev/null; then still=1; break; fi
    done
    [ "$still" = 0 ] && break
    sleep 0.2
    i=$((i + 1))
  done
  for p in $pids; do
    if kill -0 "$p" 2>/dev/null; then kill -KILL "$p" 2>/dev/null || true; fi
  done
  rm -f "${DSH_HOME:-$HOME/.dsh}/dsh-web.pid" "${DSH_HOME:-$HOME/.dsh}/dsh-web.access" 2>/dev/null || true
  ok "已停止正在运行的旧 DSH 服务（PID:$pids）"
  return 0
}

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
WORKSPACE="${DSH_WORKSPACE:-$DSH_HOME/workspace}"
BIN_DIR="$PREFIX/bin"

info "日志: $LOG_FILE"
info "目标版本: @deepseek-ai/dsh@$DSH_VERSION"

# ---------------------------------------------------------------- [1/9] 工具链
step "[1/9] 检查 Termux 工具链"
missing=()
for c in node npm clang cmake make python3 git curl pkg-config ld; do
  command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
# 库/头文件型依赖（不提供命令，用 dpkg 判断）：koffi 等原生模块编译需要
lib_missing=()
for p in libandroid-spawn libandroid-support libandroid-glob; do
  dpkg -s "$p" >/dev/null 2>&1 || lib_missing+=("$p")
done
if [ "${#missing[@]}" -gt 0 ] || [ "${#lib_missing[@]}" -gt 0 ]; then
  info "缺少: ${missing[*]:-} ${lib_missing[*]:-}"
  if [ "$SKIP_PKG" -eq 1 ]; then
    [ "${#missing[@]}" -eq 0 ] || die "缺少工具链且指定了 --skip-pkg；请先执行: pkg install -y nodejs python clang make cmake binutils pkg-config git curl ${lib_missing[*]:-}"
    warn "指定了 --skip-pkg，跳过来自 pkg 的库: ${lib_missing[*]}（若后续原生编译报缺头文件，去掉 --skip-pkg 重跑）"
  else
    command -v pkg >/dev/null 2>&1 || die "缺少工具链且找不到 pkg 命令"
    info "执行 pkg install -y nodejs python clang make cmake binutils pkg-config git curl ${lib_missing[*]:-} ..."
    pkg install -y nodejs python clang make cmake binutils pkg-config git curl "${lib_missing[@]}" >>"$LOG_FILE" 2>&1 \
      || die "pkg install 失败，详见 $LOG_FILE"
    missing=()
    for c in node npm clang cmake make python3 git curl pkg-config ld; do
      command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    [ "${#missing[@]}" -eq 0 ] || die "pkg install 后仍缺少: ${missing[*]}"
    ok "工具链就绪"
  fi
else
  ok "工具链齐全"
fi
ok "node $(node -v)，npm $(npm -v)"
# pnpm：dsh plugin 安装/卸载第三方插件时需要，属可选能力，失败不阻断主安装
if command -v pnpm >/dev/null 2>&1; then
  ok "pnpm $(pnpm -v)（第三方插件管理可用）"
elif [ "$SKIP_PKG" -eq 0 ] && command -v pkg >/dev/null 2>&1; then
  info "安装 pnpm（供 dsh plugin 管理第三方插件）..."
  if pkg install -y pnpm >>"$LOG_FILE" 2>&1 && command -v pnpm >/dev/null 2>&1; then
    ok "pnpm $(pnpm -v)"
  else
    warn "pnpm 安装失败；dsh plugin 暂不可用，可稍后手动 pkg install -y pnpm"
  fi
else
  warn "未安装 pnpm；dsh plugin 管理第三方插件需要它，可稍后执行 pkg install -y pnpm"
fi
# npm 全局目录必须在工具链就绪后再解析：全新 Termux 上 npm 此时才刚被装上
NPM_ROOT="$(npm root -g 2>/dev/null || true)"
[ -n "$NPM_ROOT" ] || die "无法获取 npm 全局目录（npm root -g 为空）"
DSH_DIR="$NPM_ROOT/@deepseek-ai/dsh"
info "npm 全局目录: $NPM_ROOT"

# ---------------------------------------------------------------- [2/9] 版本与 engines 预检
step "[2/9] 预检目标版本与 Node engines"
META="$CACHE_DIR/dsh-$DSH_VERSION.json"
if ! curl -fsSL --retry 2 --max-time 30 "https://registry.npmjs.org/@deepseek-ai/dsh/$DSH_VERSION" -o "$META" 2>/dev/null; then
  curl -fsSL --retry 2 --max-time 30 "https://registry.npmmirror.com/@deepseek-ai/dsh/$DSH_VERSION" -o "$META" 2>/dev/null \
    || die "无法获取 @deepseek-ai/dsh@$DSH_VERSION 的元数据（网络不通？）"
fi
ENGINES_NODE="$(node -e 'const j=require(process.argv[1]);process.stdout.write((j.engines&&j.engines.node)||"")' "$META")"
[ -n "$ENGINES_NODE" ] || die "目标版本元数据缺少 engines.node，拒绝继续"

check_engines() {
  DSH_ENGINES="$1" NODE_VER="$2" node <<'NODE'
const range = (process.env.DSH_ENGINES || '').trim();
const curStr = (process.env.NODE_VER || '').trim();
const cur = parseVer(curStr);
function parseVer(s) {
  const m = String(s).replace(/^v/, '').match(/^(\d+)\.(\d+)\.(\d+)/);
  return m ? [+m[1], +m[2], +m[3]] : null;
}
function cmp(a, b) { return a[0] - b[0] || a[1] - b[1] || a[2] - b[2]; }
function okClause(clause) {
  const c = clause.trim();
  if (!c || c === '*') return true;
  const m = c.match(/^(>=|<=|>|<|=|\^|~)?\s*v?(\d+|[xX*])(?:\.(\d+|[xX*]))?(?:\.(\d+|[xX*]))?$/);
  if (!m) return false;
  const op = m[1] || '=';
  const raw = [m[2], m[3], m[4]];
  const w = raw.map(p => (p === undefined || /^[xX*]$/.test(p)) ? null : +p);
  if (w.includes(null) && op === '=') {
    for (let i = 0; i < w.length; i++) if (w[i] !== null && cur[i] !== w[i]) return false;
    return true;
  }
  const base = [w[0] ?? 0, w[1] ?? 0, w[2] ?? 0];
  if (op === '>=') return cmp(cur, base) >= 0;
  if (op === '>') return cmp(cur, base) > 0;
  if (op === '<=') return cmp(cur, base) <= 0;
  if (op === '<') return cmp(cur, base) < 0;
  if (op === '=') return cmp(cur, base) === 0;
  if (op === '^') {
    let hi;
    if (base[0] > 0) hi = [base[0] + 1, 0, 0];
    else if (base[1] > 0) hi = [0, base[1] + 1, 0];
    else hi = [0, 0, base[2] + 1];
    return cmp(cur, base) >= 0 && cmp(cur, hi) < 0;
  }
  if (op === '~') {
    const hi = [base[0], base[1] + 1, 0];
    return cmp(cur, base) >= 0 && cmp(cur, hi) < 0;
  }
  return false;
}
if (!cur) { console.error(`无法解析 Node 版本: ${curStr}`); process.exit(2); }
const clauses = range.split('||').map(s => s.trim()).filter(Boolean);
const pass = clauses.length > 0 && clauses.some(c => c.split(/\s+/).every(okClause));
if (!pass) {
  console.error(`当前 Node ${curStr} 不满足 engines.node = "${range}"（Termux 请 pkg install nodejs 或 nodejs-lts）`);
  process.exit(1);
}
console.log(`Node ${curStr} 满足 "${range}"`);
NODE
}
eng_msg="$(check_engines "$ENGINES_NODE" "$(node -v)")" || die "Node 版本不满足目标版本要求"
ok "$eng_msg"

# ---------------------------------------------------------------- [3/9] npm 安装
step "[3/9] 安装 @deepseek-ai/dsh@$DSH_VERSION（含 koffi / node-pty 现场编译，5~20 分钟）"
# 替换程序文件前先停掉旧服务，避免运行中的进程占着已被替换的包
stop_running_dsh_web
case "$(uname -m)" in
  aarch64|arm64) TARGET="aarch64-linux-android30" ;;
  armv7l|armv8l) TARGET="armv7a-linux-androideabi30" ;;
  x86_64)        TARGET="x86_64-linux-android30" ;;
  *)             TARGET="aarch64-linux-android30"; warn "未知架构 $(uname -m)，按 arm64 处理" ;;
esac
info "编译目标: $TARGET"

# npm（12+）默认拦截依赖的安装脚本：未列入 allow-scripts 的包不执行 install/postinstall，
# 但 npm 仍以 0 退出、只打印 warn。koffi / node-pty 就是靠安装脚本现场编译的，
# 不放开的话装完能过、运行时才报 "Cannot find the native Koffi module"。
# 名单来自 npm 自己打印的 "not covered by allowScripts" 列表（dsh 0.3.0-rc.3）：
#   @deepseek-ai/dsh-subprocess-local(postinstall) koffi(install) node-pty(install+postinstall) protobufjs
NPM_ALLOW_PKGS="@deepseek-ai/dsh-subprocess-local,koffi,node-pty,protobufjs"

# node-pty 用 node-gyp 编译：需要 Node 头文件，且 Termux（OS=android）下 common.gypi
# 需补 android_ndk_path 默认值，否则 gyp 报未定义变量。
patch_cached_common_gypi() {
  local f n=0
  for f in "$HOME"/.cache/node-gyp/*/include/node/common.gypi; do
    [ -f "$f" ] || continue
    if grep -q "'android_ndk_path%'" "$f"; then
      n=$((n + 1))
      continue
    fi
    GYPFILE="$f" node - <<'NODE' || return 1
const fs = require('fs');
const p = process.env.GYPFILE;
let s = fs.readFileSync(p, 'utf8');
const anchor = "'variables': {";
const i = s.indexOf(anchor);
if (i < 0) process.exit(3);
s = s.slice(0, i + anchor.length) + "\n    'android_ndk_path%': ''," + s.slice(i + anchor.length);
fs.writeFileSync(p, s);
NODE
    n=$((n + 1))
  done
  [ "$n" -gt 0 ]
}
prepare_node_gyp() {
  if [ -f "$PREFIX/include/node/node.h" ]; then
    export npm_config_nodedir="$PREFIX"
    info "使用 Termux 自带 Node 头文件: $PREFIX/include/node"
    return 0
  fi
  local gyp="" c
  for c in "$NPM_ROOT/npm/node_modules/node-gyp/bin/node-gyp.js" "$PREFIX/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js"; do
    if [ -f "$c" ]; then gyp="$c"; break; fi
  done
  if [ -z "$gyp" ]; then
    warn "未找到 npm 自带的 node-gyp；跳过 Node 头文件预下载"
    return 0
  fi
  info "下载 Node 头文件（node-gyp install → ~/.cache/node-gyp）..."
  if ! node "$gyp" install >>"$LOG_FILE" 2>&1; then
    warn "默认源下载 Node 头文件失败，改用 npmmirror 镜像重试"
    node "$gyp" install --dist-url=https://npmmirror.com/mirrors/node >>"$LOG_FILE" 2>&1 || return 1
  fi
  if patch_cached_common_gypi; then
    ok "Node 头文件就绪（common.gypi 已补 android_ndk_path）"
  else
    warn "未找到可修补的 common.gypi（node-pty 若报 android_ndk_path 将再试）"
  fi
}

if command -v clang++ >/dev/null 2>&1; then
  export CC=clang CXX=clang++
fi
prepare_node_gyp || warn "Node 头文件准备失败（node-pty 编译可能失败，详见 $LOG_FILE）"

run_npm_install() {
  ( export CFLAGS="-target $TARGET" CXXFLAGS="-target $TARGET" \
           CMAKE_BUILD_PARALLEL_LEVEL="${CMAKE_BUILD_PARALLEL_LEVEL:-2}"; \
    npm install -g "@deepseek-ai/dsh@$DSH_VERSION" \
      --allow-scripts="$NPM_ALLOW_PKGS" \
      --foreground-scripts --no-audit --no-fund 2>&1 | tee -a "$LOG_FILE"; \
    exit "${PIPESTATUS[0]}" )
}
if ! run_npm_install; then
  warn "首次 npm install 失败，检查 common.gypi 后重试一次"
  patch_cached_common_gypi || true
  run_npm_install || die "npm 安装失败；查看 $LOG_FILE（常见原因：koffi/node-pty 编译缺工具链、网络中断、磁盘不足）"
fi
ok "npm install 完成"

# ---------------------------------------------------------------- [4/9] 包树完整性校验
step "[4/9] 校验安装结果（版本精确一致、无旧版本残留）"
node - "$NPM_ROOT" "$DSH_VERSION" <<'NODE' || die "包树校验失败（见上方输出）"
const fs = require('fs'), path = require('path');
const [root, target] = process.argv.slice(2);
const dshDir = path.join(root, '@deepseek-ai', 'dsh');
let dshPkg;
try { dshPkg = JSON.parse(fs.readFileSync(path.join(dshDir, 'package.json'), 'utf8')); }
catch { console.error('未找到已安装的 @deepseek-ai/dsh'); process.exit(1); }
if (dshPkg.version !== target) {
  console.error(`版本不符: 期望 ${target}, 实际 ${dshPkg.version}`);
  process.exit(1);
}
const bad = [];
for (const scope of [path.join(root, '@deepseek-ai'), path.join(dshDir, 'node_modules', '@deepseek-ai')]) {
  if (!fs.existsSync(scope)) continue;
  for (const name of fs.readdirSync(scope)) {
    if (!name.startsWith('dsh-') && name !== 'dsh') continue; // cordis/schemastery 等独立版本包不在校验范围
    const dir = path.join(scope, name);
    let pj;
    try { pj = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8')); }
    catch { bad.push(name + '（无法读取 package.json）'); continue; }
    if (pj.version !== target) bad.push(`@deepseek-ai/${name}@${pj.version}（期望 ${target}）`);
  }
}
if (bad.length) {
  console.error('包树不纯（可能有旧版本残留）:\n  ' + bad.join('\n  '));
  process.exit(1);
}
console.log(`版本一致: @deepseek-ai/dsh@${target}，全部 dsh-* 子包同版本`);
NODE
ok "包树校验通过"

# 原生模块必须真的编译出来：npm 拦截安装脚本时不会报错、只 warn，运行时才炸
KOFFI_NODE="$(find "$DSH_DIR" -maxdepth 8 -type f -path '*/koffi/build/koffi/*/koffi.node' -print 2>/dev/null | head -n 1 || true)"
[ -n "$KOFFI_NODE" ] || die "未找到 koffi 编译产物 koffi.node（npm 未执行 koffi 的 install 脚本：需要 --allow-scripts，详见 $LOG_FILE）"
ok "koffi 原生模块: ${KOFFI_NODE#"$NPM_ROOT"/}"
PTY_NODE="$(find "$DSH_DIR" -maxdepth 8 -type f -path '*/node-pty/build/Release/pty.node' -print 2>/dev/null | head -n 1 || true)"
if [ -z "$PTY_NODE" ]; then
  PTY_NODE="$(find "$DSH_DIR" -maxdepth 8 -type f -path '*/node-pty/prebuilds/android-arm64/pty.node' -print 2>/dev/null | head -n 1 || true)"
fi
[ -n "$PTY_NODE" ] || die "未找到 node-pty 编译产物 pty.node（node-pty 安装脚本被拦截或 node-gyp 编译失败，查看 $LOG_FILE）"
ok "node-pty 原生模块: ${PTY_NODE#"$NPM_ROOT"/}"

# ---------------------------------------------------------------- [5/9] 移植层：require-builtin shim
step "[5/9] 移植层：替换 node-addon-require-builtin 为 JS shim（三态校验）"
SHIM_TPL="$PORT_DIR/require-builtin-shim.js"
cat >"$SHIM_TPL" <<'EOF'
'use strict';
// dsh-termux port: JS stand-in for the native `node-addon-require-builtin` loader.
// 原生包没有 Android/bionic 预编译且发布包不带源码（fail-closed），
// 而 0.3.0 的 profile-boot 启动必经它。必须配合 `node --expose-internals` 运行。
const { createRequire } = require('node:module');
let req;
function requireBuiltin(id) {
  if (!req) req = createRequire(__filename);
  return req(id);
}
const api = {
  requireBuiltin,
  isAllowedInternalId: () => true,
  getBindingInfo: () => ({ product: 'node-addon-require-builtin', backend: 'js-shim', abi: 'none' }),
};
module.exports = api;
module.exports.__esModule = true;
module.exports.default = api;
EOF

SHIM_TARGET="$(node -e '
const { createRequire } = require("node:module");
const path = require("path");
const r = createRequire(path.join(process.argv[1], "package.json"));
process.stdout.write(r.resolve("node-addon-require-builtin"));
' "$DSH_DIR" 2>/dev/null || true)"
[ -n "$SHIM_TARGET" ] && [ -f "$SHIM_TARGET" ] || die "找不到已安装的 node-addon-require-builtin（npm 布局变化？请检查 $DSH_DIR）"
info "shim 目标: $SHIM_TARGET"

cat >"$PORT_DIR/apply-shim.cjs" <<'EOF'
// 三态判定：已应用 → 跳过；等于记录的上游哈希 → 重放；都不是 → 冲突拒绝
const fs = require('fs');
const crypto = require('crypto');
const path = require('path');
const [manifestPath, shimTpl, target, dshVersion] = process.argv.slice(2);
const sha = (p) => crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');
const ID = 'require-builtin-shim';
let manifest = { dshVersion: null, patches: {} };
if (fs.existsSync(manifestPath)) {
  try { manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8')); }
  catch { console.error('manifest 损坏: ' + manifestPath); process.exit(2); }
  manifest.patches = manifest.patches || {};
}
const cur = sha(target);
const applied = sha(shimTpl);
const rec = manifest.patches[ID];
const writeShim = () => {
  const backup = target + '.dsh-upstream';
  if (!fs.existsSync(backup)) fs.copyFileSync(target, backup);
  fs.copyFileSync(shimTpl, target);
};
if (!rec) {
  manifest.patches[ID] = { path: target, upstreamSha256: cur, appliedSha256: applied, dshVersion };
  writeShim();
  manifest.patches[ID].appliedSha256 = sha(target);
  fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + '\n');
  console.log('APPLIED');
  process.exit(0);
}
if (cur === rec.appliedSha256) { console.log('SKIP (already applied)'); process.exit(0); }
if (cur === rec.upstreamSha256) {
  writeShim();
  rec.appliedSha256 = sha(target);
  fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + '\n');
  console.log('REAPPLIED');
  process.exit(0);
}
console.error('PATCH_CONFLICT: 目标文件既不是上次的 shim，也不是记录的上游版本。');
console.error('  目标: ' + target);
console.error('  当前 sha256:     ' + cur);
console.error('  记录上游 sha256: ' + rec.upstreamSha256);
console.error('  记录产物 sha256: ' + rec.appliedSha256);
console.error('说明上游升级改了 node-addon-require-builtin，需要人工评审（先看新版本 npm pack 的 lib/index.js），本步骤未修改任何文件。');
process.exit(3);
EOF

shim_state="$(node "$PORT_DIR/apply-shim.cjs" "$MANIFEST" "$SHIM_TPL" "$SHIM_TARGET" "$DSH_VERSION")" || {
  rc=$?
  die "shim 应用失败（退出码 $rc，见上方说明）"
}
case "$shim_state" in
  APPLIED)   ok "shim 已应用（上游原始文件备份为 *.dsh-upstream）" ;;
  REAPPLIED) ok "检测到 npm 重装了包，shim 已重新应用" ;;
  SKIP*)     ok "shim 已是最新（幂等跳过）" ;;
esac

# ---------------------------------------------------------------- [6/9] 包外文件：wrapper + shell 集成
step "[6/9] 写入包外启动器与 shell 集成"
write_if_changed() { # $1=src $2=dst $3=mode
  if [ -f "$2" ] && [ "$(sha256_of "$1")" = "$(sha256_of "$2")" ]; then
    ok "$2 已是最新"
    return 0
  fi
  mkdir -p "$(dirname "$2")"
  cp "$1" "$2"
  chmod "$3" "$2"
  ok "已写入 $2"
}

cat >"$PORT_DIR/dsh-termux" <<EOF
#!$BIN_DIR/sh
# generated by dsh0.3/install.sh — 以 --expose-internals 启动官方 dsh 入口
exec "$BIN_DIR/node" --expose-internals "$NPM_ROOT/@deepseek-ai/dsh/lib/bin.js" "\$@"
EOF
write_if_changed "$PORT_DIR/dsh-termux" "$BIN_DIR/dsh-termux" 755

# 控制菜单/启动器：随安装器一起安装到 ~/.dsh-termux/launcher.sh，
# 入口 dsh-launcher 不依赖仓库目录，仓库移动/删除后仍可用
LAUNCHER_SRC="$SCRIPT_DIR/launcher.sh"
[ -f "$LAUNCHER_SRC" ] || die "缺少 $LAUNCHER_SRC；请 git pull 或完整 clone 仓库后重跑安装器"
write_if_changed "$LAUNCHER_SRC" "$STATE_DIR/launcher.sh" 755

cat >"$PORT_DIR/dsh-launcher" <<EOF
#!$BIN_DIR/sh
# generated by dsh0.3/install.sh — 控制菜单/启动器入口
exec "$BIN_DIR/bash" "$STATE_DIR/launcher.sh" "\$@"
EOF
write_if_changed "$PORT_DIR/dsh-launcher" "$BIN_DIR/dsh-launcher" 755

cat >"$PORT_DIR/dshrc.sh" <<'EOF'
# dsh-termux shell 集成（由 dsh0.3/install.sh 生成）
# 目的：让 `dsh` 永远走 dsh-termux 包装器（带 --expose-internals），
# 无参数时打开控制菜单（dsh-launcher），带参数时原样透传。
# 不覆盖 npm 管理的 $PREFIX/bin/dsh。
if command -v dsh-launcher >/dev/null 2>&1 && command -v dsh-termux >/dev/null 2>&1; then
  dsh() {
    if [ "$#" -eq 0 ]; then
      command dsh-launcher
    else
      command dsh-termux "$@"
    fi
  }
fi
EOF
write_if_changed "$PORT_DIR/dshrc.sh" "$STATE_DIR/dshrc.sh" 644
BASHRC="$HOME/.bashrc"
if grep -qF "$STATE_DIR/dshrc.sh" "$BASHRC" 2>/dev/null; then
  ok "~/.bashrc 已包含 dsh-termux 引用"
else
  printf '\n# dsh-termux shell 集成\nexport DSH_HOME="${DSH_HOME:-$HOME/.dsh}"\nsource "%s/dshrc.sh"\n' "$STATE_DIR" >>"$BASHRC"
  ok "已在 ~/.bashrc 追加 dsh-termux 引用"
fi

# 启动器配置只在不存在时生成；升级不覆盖用户用菜单 3 改过的 PORT
if [ -f "$STATE_DIR/launcher.conf" ]; then
  ok "保留已有启动器配置: $STATE_DIR/launcher.conf"
else
  cat >"$STATE_DIR/launcher.conf" <<EOF
# dsh-launcher 配置（安装器首次生成；端口变更会更新 PORT，升级不覆盖）
PORT=${DSH_PORT:-3080}
HOST=127.0.0.1
REPO_URL=https://github.com/notbooknotlife/dsh-termux.git
REPO_BRANCH=main
REPO_DIR=$HOME/dsh-termux
COOKIE_DAYS=30
EOF
  ok "已写入启动器配置: $STATE_DIR/launcher.conf"
fi

# ---------------------------------------------------------------- [7/9] 工作区合并
step "[7/9] 工作区与 profile patch（只合并缺失项，不覆盖用户内容）"
mkdir -p "$DSH_HOME" "$WORKSPACE" "$DSH_HOME/profiles/web"
PATCH="$DSH_HOME/profiles/web/cordis.patch.yml"
if grep -qE '^[[:space:]]*(- )?id:[[:space:]]*fs-sandbox' "$PATCH" 2>/dev/null; then
  ok "cordis.patch.yml 已有 fs-sandbox，保持不变"
elif [ ! -f "$PATCH" ] || [ ! -s "$PATCH" ] || [ "$(tr -d '[:space:]' <"$PATCH")" = "[]" ]; then
  cat >"$PATCH" <<EOF
# dsh0.3/install.sh: 固定工作区到 Termux 私有目录
- id: fs-sandbox
  config:
    cwd: $WORKSPACE
EOF
  ok "已写入 fs-sandbox 工作区配置: $WORKSPACE"
else
  trimmed="$(tr -d '[:space:]' <"$PATCH")"
  case "$trimmed" in
    \[*)
      warn "cordis.patch.yml 是行内 YAML 数组，无法安全追加；请手动把下面的条目并入:"
      warn "  - id: fs-sandbox / config: cwd: $WORKSPACE"
      ;;
    *)
      cp "$PATCH" "$BACKUP_DIR/cordis.patch.$(date +%Y%m%d-%H%M%S).yml"
      [ -z "$(tail -c 1 "$PATCH")" ] || printf '\n' >>"$PATCH"
      printf '- id: fs-sandbox\n  config:\n    cwd: %s\n' "$WORKSPACE" >>"$PATCH"
      ok "已向 cordis.patch.yml 追加 fs-sandbox（原文件已备份到 $BACKUP_DIR）"
      ;;
  esac
fi
ok "工作区: $WORKSPACE"

# ---------------------------------------------------------------- [8/9] 冒烟验证
step "[8/9] 冒烟验证（真实启动 web + 探活 + koffi 加载）"
KOFFI_PJ="$(find "$NPM_ROOT" -maxdepth 8 -type f -path '*/koffi/package.json' -print 2>/dev/null | head -n 1 || true)"
if [ -n "$KOFFI_PJ" ]; then
  KOFFI_DIR="${KOFFI_PJ%/package.json}"
  if node -e 'require(process.argv[1])' "$KOFFI_DIR" >/dev/null 2>"$LOG_DIR/koffi-load.err"; then
    ok "koffi 原生模块可加载（$KOFFI_DIR）"
  else
    errline="$(grep -m1 -E '^(Error|TypeError|ReferenceError):|Cannot find module' "$LOG_DIR/koffi-load.err" 2>/dev/null || true)"
    [ -n "$errline" ] || errline="$(head -n 1 "$LOG_DIR/koffi-load.err" 2>/dev/null || true)"
    warn "koffi 加载失败: $errline"
    die "koffi 原生模块不可用（详见 $LOG_DIR/koffi-load.err）"
  fi
else
  die "未找到 koffi 包，安装不完整"
fi

if [ -n "${PTY_NODE:-}" ]; then
  PTY_DIR="${PTY_NODE%/build/Release/pty.node}"
  PTY_DIR="${PTY_DIR%/prebuilds/*}"
  if node -e 'require(process.argv[1])' "$PTY_DIR" >/dev/null 2>"$LOG_DIR/node-pty-load.err"; then
    ok "node-pty 原生模块可加载（$PTY_DIR）"
  else
    errline="$(grep -m1 -E '^(Error|TypeError|ReferenceError):|Cannot find module|cannot locate' "$LOG_DIR/node-pty-load.err" 2>/dev/null || true)"
    [ -n "$errline" ] || errline="$(head -n 1 "$LOG_DIR/node-pty-load.err" 2>/dev/null || true)"
    warn "node-pty 加载失败: $errline"
    die "node-pty 原生模块不可用（详见 $LOG_DIR/node-pty-load.err）"
  fi
fi

if [ "$SKIP_SMOKE" -eq 1 ]; then
  warn "已指定 --skip-smoke，跳过 web 启动验证"
else
  SMOKE_LOG="$LOG_DIR/smoke-$(date +%Y%m%d-%H%M%S).log"
  SMOKE_JAR="$LOG_DIR/smoke-cookies.txt"
  SMOKE_INDEX="$LOG_DIR/smoke-index.html"
  rm -f "$SMOKE_JAR" "$SMOKE_INDEX"
  SMOKE_PORT="$(node -e '
const net = require("net");
const s = net.createServer();
s.once("error", () => { process.stdout.write("3080"); process.exit(0); });
s.listen(0, "127.0.0.1", () => { const p = s.address().port; s.close(() => process.stdout.write(String(p))); });
')"
  info "启动 dsh web（127.0.0.1:$SMOKE_PORT，最长等待 60s，日志 $SMOKE_LOG）..."
  ( cd "$WORKSPACE" && exec "$BIN_DIR/dsh-termux" web --host 127.0.0.1 --port "$SMOKE_PORT" --no-open >"$SMOKE_LOG" 2>&1 ) &
  SMOKE_PID=$!
  HTTP_CODE=""
  CODE_TOKEN=""
  AUTH_URL=""
  UI_OK=0
  i=0
  while [ "$i" -lt 60 ]; do
    kill -0 "$SMOKE_PID" 2>/dev/null || break
    # DSH 0.3+ 的 web 有访问鉴权：直接 GET / 只会得到 401（页面本身没坏）。
    # 启动日志会打印带 ?token= 的一次性入口 URL：用它换浏览器 cookie（303 + Set-Cookie），
    # 再带着 cookie 访问根路径，返回 200 且是 HTML 才算真正就绪。
    AUTH_URL="$(tr -d '\r' <"$SMOKE_LOG" 2>/dev/null | grep -oE "https?://[^[:space:]]*[?&]token=[A-Za-z0-9_.~%=-]+" | head -n 1 || true)"
    if [ -n "$AUTH_URL" ]; then
      CODE_TOKEN="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 -c "$SMOKE_JAR" "$AUTH_URL" 2>/dev/null || true)"
      HTTP_CODE="$(curl -s -o "$SMOKE_INDEX" -w '%{http_code}' --max-time 3 -b "$SMOKE_JAR" "http://127.0.0.1:$SMOKE_PORT/" 2>/dev/null || true)"
      if [ "$HTTP_CODE" = "200" ] && grep -qiE '<!doctype|<html' "$SMOKE_INDEX" 2>/dev/null; then
        UI_OK=1
        break
      fi
    else
      # 兼容不带 token 鉴权的旧版本：看根路径是否直接给 200/3xx
      HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$SMOKE_PORT/" 2>/dev/null || true)"
      case "$HTTP_CODE" in
        200|301|302|303|307|308) UI_OK=1; break ;;
      esac
    fi
    i=$((i + 1))
    sleep 1
  done
  # 收尾：先杀子进程再杀主进程，避免残留
  pkill -P "$SMOKE_PID" 2>/dev/null || true
  kill "$SMOKE_PID" 2>/dev/null || true
  sleep 0.3
  kill -9 "$SMOKE_PID" 2>/dev/null || true
  wait "$SMOKE_PID" 2>/dev/null || true
  if [ "$UI_OK" -eq 1 ]; then
    if [ -n "$CODE_TOKEN" ]; then
      ok "web 探活成功（入口 token 换票 HTTP $CODE_TOKEN → 带 cookie 访问 HTTP $HTTP_CODE，返回 HTML）"
    else
      ok "web 探活成功（HTTP $HTTP_CODE）"
    fi
  else
    if [ -n "$AUTH_URL" ]; then
      warn "已从日志取到带 token 的入口 URL，但换票/访问未成功（token HTTP=${CODE_TOKEN:-无}，根路径 HTTP=${HTTP_CODE:-无}）"
    elif [ "$HTTP_CODE" = "401" ] || [ "$HTTP_CODE" = "403" ]; then
      warn "web 已在监听但返回 HTTP $HTTP_CODE（需要鉴权），且启动日志里没找到 ?token= 入口 URL"
    fi
    warn "web 冒烟失败（HTTP=${HTTP_CODE:-无响应}），日志末尾:"
    tail -n 25 "$SMOKE_LOG" >&2 || true
    die "DSH 启动失败，请先排障；安装日志: $LOG_FILE"
  fi
fi

# ---------------------------------------------------------------- 收尾：记录版本
node - "$MANIFEST" "$DSH_VERSION" <<'NODE'
const fs = require('fs');
const [m, v] = process.argv.slice(2);
const j = JSON.parse(fs.readFileSync(m, 'utf8'));
j.dshVersion = v;
j.updatedAt = new Date().toISOString();
fs.writeFileSync(m, JSON.stringify(j, null, 2) + '\n');
NODE

# ---------------------------------------------------------------- [9/9] 自动启动并保存 token
step "[9/9] 启动服务并保存 token"
AUTO_START_OK=0
if [ "$START_AFTER" -eq 0 ]; then
  warn "已指定 --no-start，跳过自动启动；之后输入 dsh 打开控制菜单"
elif [ -x "$BIN_DIR/dsh-launcher" ]; then
  if "$BIN_DIR/dsh-launcher" start; then
    AUTO_START_OK=1
    ok "已后台启动 DSH，入口地址已保存到 $DSH_HOME/dsh-web.access"
  else
    warn "自动启动失败（端口 ${DSH_PORT:-3080} 可能被占用）；安装已完成，可稍后输入 dsh 手动启动，或在菜单 3 改端口"
  fi
else
  warn "未找到 dsh-launcher，跳过自动启动"
fi

printf '\n%s===== 安装完成 =====%s\n' "$C_OK" "$C_0"
cat <<EOF
  dsh 版本 : $DSH_VERSION
  控制菜单 : 输入 dsh（无参数）打开菜单；参数透传，如 dsh web --no-open
  后台控制 : dsh-launcher start | stop | status | url | token-update | check-update
  端口配置 : $STATE_DIR/launcher.conf（菜单 3 修改，升级不覆盖）
EOF
if [ "$AUTO_START_OK" -eq 1 ]; then
  ACCESS_URL="$(sed -n 's/^url=//p' "$DSH_HOME/dsh-web.access" 2>/dev/null | tail -n 1 || true)"
  cat <<EOF
  当前入口 : $ACCESS_URL
             Token 仅本次服务进程有效（重启即换）；用该地址打开后登录 Cookie 30 天
  访问说明 : 之后同一浏览器可直接打开 http://127.0.0.1:${DSH_PORT:-3080}/ ；
             不带登录 Cookie 直接访问根路径会返回 401，属 0.3 的访问鉴权，不是故障
EOF
fi
cat <<EOF
  数据目录 : $DSH_HOME
  移植状态 : $MANIFEST   （记录 shim 的上游/产物 sha256，升级时凭它判定重放或冲突）
  安装日志 : $LOG_FILE
EOF

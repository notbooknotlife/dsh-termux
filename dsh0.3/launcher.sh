#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
#  dsh0.3/launcher.sh — DSH 0.3 Termux 启动器 / 控制菜单
#
#  安装位置：~/.dsh-termux/launcher.sh
#  入口：$PREFIX/bin/dsh-launcher（交互式 shell 里 `dsh` 无参数也进这里）
#
#  菜单：
#    1 启动      2 关闭       3 端口变更    4 Token 更新
#    5 检查更新  6 卸载       0 终止所有进程并退出
#
#  子命令（供安装器/脚本调用）：
#    start [--host H] [--port P] [--no-open]
#    stop | status | url | token-update | check-update | kill-all | menu
#
#  状态文件：
#    ~/.dsh-termux/launcher.conf   持久配置（PORT/HOST/仓库地址/COOKIE_DAYS）
#    ~/.dsh/dsh-web.pid            运行态：当前服务 PID
#    ~/.dsh/dsh-web.access         运行态：本次启动的入口 URL + issued/expires
#    ~/.dsh/dsh-web.log            服务日志
#    ~/.dsh/dsh-web.lock           启停互斥锁（mkdir 原子锁）
# ============================================================
LAUNCHER_VERSION="0.3.0"

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
STATE_DIR="$HOME_DIR/.dsh-termux"
CONF="$STATE_DIR/launcher.conf"
DSH_CONF="${DSH_HOME:-$HOME_DIR/.dsh}"
WORKSPACE="${DSH_WORKSPACE:-$DSH_CONF/workspace}"
PIDFILE="$DSH_CONF/dsh-web.pid"
ACCESS="$DSH_CONF/dsh-web.access"
LOGFILE="$DSH_CONF/dsh-web.log"
LOCKDIR="$DSH_CONF/dsh-web.lock"
NPM_ROOT="$PREFIX/lib/node_modules"
DSH_PKG_DIR="$NPM_ROOT/@deepseek-ai/dsh"
DSH_BIN="$PREFIX/bin/dsh-termux"
# 仅用于本地测试时替换 /proc；Termux 上永远是真 /proc
PROC_ROOT="${DSH_LAUNCHER_PROC:-/proc}"

DEFAULT_REPO_URL="https://github.com/notbooknotlife/dsh-termux.git"
DEFAULT_REPO_BRANCH="main"

C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_RED=$'\e[31m'; C_CYA=$'\e[36m'; C_RST=$'\e[0m'
if [ ! -t 1 ]; then C_GRN=''; C_YEL=''; C_RED=''; C_CYA=''; C_RST=''; fi

info() { printf '%s[i]%s %s\n'   "$C_CYA" "$C_RST" "$*"; }
ok()   { printf '%s[OK]%s %s\n'  "$C_GRN" "$C_RST" "$*"; }
warn() { printf '%s[!]%s %s\n'   "$C_YEL" "$C_RST" "$*"; }
err()  { printf '%s[ERR]%s %s\n' "$C_RED" "$C_RST" "$*" >&2; }
die()  { err "$@"; exit 1; }

# ------------------------------------------------------------ 配置 / 键值文件
kv_get() { # <file> <key> [default]
  local f="$1" k="$2" d="${3:-}" v=""
  if [ -f "$f" ]; then
    v="$(sed -n "s/^${k}=//p" "$f" 2>/dev/null | tail -n 1)"
  fi
  [ -n "$v" ] || v="$d"
  printf '%s' "$v"
}

conf_get() { kv_get "$CONF" "$1" "${2:-}"; }

conf_set() { # <key> <value>  （只改这一行，其余内容保留）
  local k="$1" v="$2" tmp
  mkdir -p "$STATE_DIR" 2>/dev/null || return 1
  if [ -f "$CONF" ] && grep -q "^${k}=" "$CONF" 2>/dev/null; then
    tmp="$CONF.tmp.$$"
    sed "s|^${k}=.*|${k}=${v}|" "$CONF" > "$tmp" && mv "$tmp" "$CONF"
  else
    printf '%s=%s\n' "$k" "$v" >> "$CONF"
  fi
}

ensure_conf() { # 只补缺失项：升级不会覆盖用户改过的端口
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  [ -f "$CONF" ] || : > "$CONF"
  local pair k
  for pair in \
    "PORT=${DSH_PORT:-3080}" \
    "HOST=127.0.0.1" \
    "REPO_URL=$DEFAULT_REPO_URL" \
    "REPO_BRANCH=$DEFAULT_REPO_BRANCH" \
    "REPO_DIR=$HOME_DIR/dsh-termux" \
    "COOKIE_DAYS=30"; do
    k="${pair%%=*}"
    grep -q "^${k}=" "$CONF" 2>/dev/null || printf '%s\n' "$pair" >> "$CONF"
  done
}

valid_port() {
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 65535 ] 2>/dev/null
}

dsh_version() { # 读取已安装的 @deepseek-ai/dsh 版本
  local v=""
  if [ -f "$DSH_PKG_DIR/package.json" ]; then
    v="$(node -e 'try{process.stdout.write(require(process.argv[1]).version||"")}catch{}' "$DSH_PKG_DIR/package.json" 2>/dev/null || true)"
  fi
  if [ -n "$v" ]; then printf '%s' "$v"; else printf '未安装'; fi
}

# ------------------------------------------------------------ 进程识别（/proc）
proc_cmdline() { tr '\0' ' ' < "$PROC_ROOT/$1/cmdline" 2>/dev/null; }

proc_ppid() {
  local rest
  rest="$(cat "$PROC_ROOT/$1/stat" 2>/dev/null)" || return 1
  rest="${rest##*) }"
  printf '%s' "${rest%% *}"
}

proc_arg() { # <pid> --port|--host [default]：从命令行取参数值
  local pid="$1" key="$2" def="${3:-}" v=""
  v="$(tr '\0' '\n' < "$PROC_ROOT/$pid/cmdline" 2>/dev/null | awk -v k="$key" '$0==k{getline; print; exit}')"
  if [ -n "$v" ]; then printf '%s' "$v"; else printf '%s' "$def"; fi
}

# 列出当前用户所有 dsh web 实例（含手动前台/后台启动的）
find_instances() {
  local d p cmd
  for d in "$PROC_ROOT"/[0-9]*; do
    p="${d##*/}"
    [ -r "$d/cmdline" ] || continue
    cmd="$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)"
    [ -n "$cmd" ] || continue
    case "$cmd" in
      *"/@deepseek-ai/dsh/lib/bin.js"*" web"*) printf '%s\n' "$p" ;;
    esac
  done
}

declare -A _PPID=()
build_proc_map() {
  local d p rest pp
  _PPID=()
  for d in "$PROC_ROOT"/[0-9]*; do
    [ -r "$d/stat" ] || continue
    p="${d##*/}"
    rest="$(cat "$d/stat" 2>/dev/null)" || continue
    rest="${rest##*) }"
    pp="${rest%% *}"
    _PPID["$p"]="$pp"
  done
}

tree_of() { # 输出 root 及其全部子孙 PID（空格分隔）
  local root="$1" out="$1" seen=" $1 " p changed=1
  build_proc_map
  while [ "$changed" = 1 ]; do
    changed=0
    for p in "${!_PPID[@]}"; do
      case "$seen" in *" $p "*) continue ;; esac
      case "$seen" in
        *" ${_PPID[$p]} "*) seen="$seen$p "; out="$out $p"; changed=1 ;;
      esac
    done
  done
  printf '%s' "$out"
}

# 停止全部 dsh web 实例；返回 0=停了至少一个，1=本来就没有
stop_all() {
  local pids pid trees="" p uniq="" i=0 still=0
  pids="$(find_instances)"
  if [ -z "$pids" ]; then
    rm -f "$PIDFILE" "$ACCESS" 2>/dev/null || true
    return 1
  fi
  for pid in $pids; do
    trees="$trees $(tree_of "$pid")"
  done
  for p in $trees; do
    case " $uniq " in *" $p "*) ;; *) uniq="$uniq $p" ;; esac
  done
  for p in $uniq; do kill -TERM "$p" 2>/dev/null || true; done
  while [ "$i" -lt 30 ]; do
    still=0
    for pid in $pids; do
      if kill -0 "$pid" 2>/dev/null; then still=1; break; fi
    done
    [ "$still" = 0 ] && break
    sleep 0.2
    i=$((i + 1))
  done
  for p in $uniq; do
    if kill -0 "$p" 2>/dev/null; then kill -KILL "$p" 2>/dev/null || true; fi
  done
  rm -f "$PIDFILE" "$ACCESS" 2>/dev/null || true
  return 0
}

# ------------------------------------------------------------ 端口 / 锁 / 浏览器
port_in_use() { # <host> <port>：0=有程序接受连接，1=空闲/未知
  node -e '
const net = require("net");
const s = net.connect({ host: process.argv[1], port: Number(process.argv[2]) });
let done = false;
const fin = (c) => { if (done) return; done = true; try { s.destroy(); } catch {} process.exit(c); };
s.setTimeout(900, () => fin(1));
s.on("connect", () => fin(0));
s.on("error", () => fin(1));
' "$1" "$2" >/dev/null 2>&1
}

LOCK_HELD=0
release_lock() {
  if [ "${LOCK_HELD:-0}" = 1 ]; then
    rm -rf "$LOCKDIR" 2>/dev/null || true
    LOCK_HELD=0
  fi
}

acquire_lock() {
  local i=0 holder
  mkdir -p "$DSH_CONF" 2>/dev/null || true
  while [ "$i" -lt 24 ]; do
    if mkdir "$LOCKDIR" 2>/dev/null; then
      LOCK_HELD=1
      printf '%s\n' "$$" > "$LOCKDIR/pid" 2>/dev/null || true
      trap 'release_lock' EXIT
      trap 'release_lock; exit 130' INT TERM
      return 0
    fi
    holder="$(cat "$LOCKDIR/pid" 2>/dev/null || true)"
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
      rm -rf "$LOCKDIR" 2>/dev/null || true
      continue
    fi
    sleep 0.25
    i=$((i + 1))
  done
  return 1
}

open_browser() {
  local url="$1"
  if command -v termux-open-url >/dev/null 2>&1; then
    ( termux-open-url "$url" >/dev/null 2>&1 & )
  elif command -v am >/dev/null 2>&1; then
    ( am start -a android.intent.action.VIEW -d "$url" >/dev/null 2>&1 & )
  fi
}

# ------------------------------------------------------------ 运行态读取
current_url() { # 仅当 access 里的 pid 仍是当前实例时才返回 URL
  local url pid inst
  [ -f "$ACCESS" ] || return 0
  url="$(kv_get "$ACCESS" url "")"
  pid="$(kv_get "$ACCESS" pid "")"
  [ -n "$url" ] || return 0
  if [ -n "$pid" ]; then
    inst="$(find_instances)"
    printf '%s\n' "$inst" | grep -qx "$pid" || return 0
  fi
  printf '%s' "$url"
}

token_remaining_text() {
  local inst apid exp now left days
  inst="$(find_instances)"
  if [ -z "$inst" ]; then printf '已失效'; return 0; fi
  [ -f "$ACCESS" ] || { printf '未知'; return 0; }
  apid="$(kv_get "$ACCESS" pid "")"
  if [ -n "$apid" ]; then
    printf '%s\n' "$inst" | grep -qx "$apid" || { printf '未知'; return 0; }
  fi
  exp="$(kv_get "$ACCESS" expires_at "")"
  [ -n "$exp" ] || { printf '未知'; return 0; }
  now="$(date +%s)"
  left=$((exp - now))
  if [ "$left" -le 0 ]; then printf '已过期'; return 0; fi
  days=$(( (left + 86399) / 86400 ))
  printf '剩余 %s 天' "$days"
}

status_text() {
  local inst n pid host port
  inst="$(find_instances)"
  if [ -z "$inst" ]; then printf '未运行'; return 0; fi
  n="$(printf '%s\n' "$inst" | grep -c .)"
  pid="$(printf '%s\n' "$inst" | head -n 1)"
  host="$(kv_get "$ACCESS" host "")"
  port="$(kv_get "$ACCESS" port "")"
  if [ -z "$host" ] || [ -z "$port" ]; then
    host="$(proc_arg "$pid" --host 127.0.0.1)"
    port="$(proc_arg "$pid" --port "$(conf_get PORT 3080)")"
  fi
  if [ "$n" -gt 1 ]; then
    printf '运行中 %s:%s（%s 个实例，PID %s）' "$host" "$port" "$n" "$pid"
  else
    printf '运行中 %s:%s（PID %s）' "$host" "$port" "$pid"
  fi
}

# ------------------------------------------------------------ 启动 / 停止
# start_server <host> <port> <open_after:0|1>
start_server() {
  local host="$1" port="$2" open_after="${3:-1}"
  local inst pid url="" log_start=0 i=0 started_pid="" now exp days tmp
  inst="$(find_instances)"
  if [ -n "$inst" ]; then
    pid="$(printf '%s\n' "$inst" | head -n 1)"
    url="$(current_url)"
    warn "DSH 已在运行（PID $pid），不重复启动。"
    if [ -n "$url" ]; then
      printf '  入口地址: %s%s%s\n' "$C_CYA" "$url" "$C_RST"
      printf '  Token 有效期：%s\n' "$(token_remaining_text)"
      [ "$open_after" = 1 ] && open_browser "$url"
    else
      printf '  状态：%s\n' "$(status_text)"
    fi
    return 0
  fi

  [ -x "$DSH_BIN" ] || die "未找到 dsh 启动器: $DSH_BIN（请先运行 bash dsh0.3/install.sh）"
  if port_in_use "$host" "$port"; then
    err "端口 $host:$port 已被其它程序占用，未启动。"
    err "请用菜单 3 更换端口，或先结束占用该端口的程序。"
    return 1
  fi
  acquire_lock || { err "另一个启动/停止操作正在进行，请稍后再试。"; return 1; }

  mkdir -p "$DSH_CONF" "$WORKSPACE" 2>/dev/null || true
  : >>"$LOGFILE" 2>/dev/null || true
  # 保证日志以换行结尾，避免新日志接在旧行长后面导致按行偏移取 token 失败
  if [ -s "$LOGFILE" ] && [ -n "$(tail -c 1 "$LOGFILE" 2>/dev/null)" ]; then
    printf '\n' >>"$LOGFILE" 2>/dev/null || true
  fi
  log_start="$(wc -l < "$LOGFILE" 2>/dev/null || echo 0)"
  log_start=$((log_start + 0))

  info "启动 dsh web --host $host --port $port --no-open ..."
  (
    cd "$WORKSPACE" || exit 1
    DSH_HOME="$DSH_CONF" nohup "$DSH_BIN" web --host "$host" --port "$port" --no-open >>"$LOGFILE" 2>&1 </dev/null &
    printf '%s\n' "$!" > "$PIDFILE"
  )
  started_pid="$(cat "$PIDFILE" 2>/dev/null || true)"

  local token_re='https?://[^[:space:]]*[?&]token=[A-Za-z0-9_.~%=-]+'
  while [ "$i" -lt 80 ]; do
    if [ -n "$started_pid" ] && ! kill -0 "$started_pid" 2>/dev/null; then
      break
    fi
    url="$(tail -n +"$((log_start + 1))" "$LOGFILE" 2>/dev/null | tr -d '\r' \
      | sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' \
      | grep -oE "$token_re" | tail -n 1 || true)"
    [ -n "$url" ] && break
    sleep 0.4
    i=$((i + 1))
  done

  if [ -z "$url" ]; then
    # 兼容无 token 鉴权的旧版本：进程活着且端口可连即当作启动成功
    if [ -n "$started_pid" ] && kill -0 "$started_pid" 2>/dev/null && port_in_use "$host" "$port"; then
      url="http://${host}:${port}/"
    else
      err "服务启动失败（端口 $port 未就绪）。最近日志:"
      tail -n 15 "$LOGFILE" 2>/dev/null | sed 's/^/    /' >&2 || true
      local p
      for p in $(find_instances); do kill -TERM "$p" 2>/dev/null || true; done
      sleep 0.4
      for p in $(find_instances); do kill -KILL "$p" 2>/dev/null || true; done
      rm -f "$PIDFILE" "$ACCESS" 2>/dev/null || true
      release_lock
      return 1
    fi
  fi

  [ -n "$started_pid" ] || started_pid="$(find_instances | head -n 1)"
  now="$(date +%s)"
  days="$(conf_get COOKIE_DAYS 30)"
  case "$days" in ''|*[!0-9]*) days=30 ;; esac
  exp=$((now + days * 86400))

  tmp="$ACCESS.tmp.$$"
  (
    umask 077
    cat > "$tmp" <<EOF
url=$url
host=$host
port=$port
pid=$started_pid
issued_at=$now
expires_at=$exp
EOF
  ) && mv "$tmp" "$ACCESS"
  printf '%s\n' "$started_pid" > "$PIDFILE"
  release_lock

  ok "DSH 已启动（PID ${started_pid:-?}，$host:$port）"
  printf '  入口地址（复制到浏览器打开）:\n    %s%s%s\n' "$C_CYA" "$url" "$C_RST"
  printf '  Token 有效期：%s\n' "$(token_remaining_text)"
  [ "$open_after" = 1 ] && open_browser "$url"
  return 0
}

# stop：工具函数（成功/本来没有都返回 0；锁失败返回 1）
do_stop() {
  if ! acquire_lock; then
    err "另一个启动/停止操作正在进行，请稍后再试。"
    return 1
  fi
  if stop_all; then
    ok "已关闭 DSH 服务。"
  else
    warn "DSH 服务未运行。"
  fi
  release_lock
  return 0
}

# ------------------------------------------------------------ 菜单动作
do_start() {
  start_server "$(conf_get HOST 127.0.0.1)" "$(conf_get PORT 3080)" 1
}

do_port_change() {
  local port host new
  port="$(conf_get PORT 3080)"
  host="$(conf_get HOST 127.0.0.1)"
  printf '\n  当前端口：%s（监听 %s）\n' "$port" "$host"
  if [ -n "$(find_instances)" ]; then
    printf '  当前状态：运行中（修改会先终止当前服务，再用新端口启动）\n'
  else
    printf '  当前状态：未运行（修改后下次启动生效）\n'
  fi
  read -rp "  请输入新端口（1-65535，回车取消）: " new || return 1
  if [ -z "$new" ]; then info "已取消。"; return 0; fi
  if ! valid_port "$new"; then err "端口无效: $new（需要 1-65535 的整数），未修改。"; return 1; fi
  if [ "$new" = "$port" ]; then warn "新端口与当前端口相同（$port），未修改。"; return 0; fi
  if port_in_use "$host" "$new"; then
    err "端口 $host:$new 已被其它程序占用，未修改。"
    return 1
  fi
  if ! acquire_lock; then
    err "另一个启动/停止操作正在进行，请稍后再试。"
    return 1
  fi
  if [ -n "$(find_instances)" ]; then
    stop_all || true
    conf_set PORT "$new"
    release_lock
    ok "端口已改为 $new，正在用新端口启动..."
    start_server "$host" "$new" 1
  else
    conf_set PORT "$new"
    release_lock
    ok "端口已改为 $new（下次启动生效）。"
  fi
}

# Token 更新：重启进程生成全新 token；界面只显示 更新中 → 更新成功 → 回菜单
do_token_update() {
  local port host
  port="$(conf_get PORT 3080)"
  host="$(conf_get HOST 127.0.0.1)"
  info "Token 更新中..."
  if ! acquire_lock; then
    err "Token 更新失败：另一个启动/停止操作正在进行"
    sleep 1
    return 1
  fi
  # 正在运行时沿用当前实例的 host/port（兼容命令行临时 --port 启动的情况），
  # 没运行则用配置里的 host/port 启动一次并生成新 token
  if [ -n "$(find_instances)" ]; then
    host="$(kv_get "$ACCESS" host "$host")"
    port="$(kv_get "$ACCESS" port "$port")"
  fi
  stop_all || true
  release_lock
  if start_server "$host" "$port" 0 >/dev/null 2>&1; then
    ok "Token 更新成功"
    sleep 0.8
    return 0
  fi
  err "Token 更新失败（服务未能重新启动）"
  sleep 1.2
  return 1
}

repo_raw_url() { # 由 REPO_URL 推导 raw.githubusercontent.com 地址
  local base="${REPO_URL%.git}"
  case "$base" in
    https://github.com/*)
      printf 'https://raw.githubusercontent.com/%s/%s/dsh0.3/install.sh' "${base#https://github.com/}" "$REPO_BRANCH" ;;
    *) printf '' ;;
  esac
}

do_check_update() {
  local REPO_URL REPO_BRANCH REPO_DIR local_commit remote_commit local_ver remote_ver dirty raw to=""
  REPO_URL="$(conf_get REPO_URL "$DEFAULT_REPO_URL")"
  REPO_BRANCH="$(conf_get REPO_BRANCH "$DEFAULT_REPO_BRANCH")"
  REPO_DIR="$(conf_get REPO_DIR "$HOME_DIR/dsh-termux")"
  if command -v timeout >/dev/null 2>&1; then to="timeout 12"; fi

  info "检查更新中..."
  if ! command -v git >/dev/null 2>&1; then
    err "未安装 git，无法检查更新（pkg install -y git）"
    return 1
  fi

  if [ -d "$REPO_DIR/.git" ]; then
    local_commit="$(git -C "$REPO_DIR" rev-parse HEAD 2>/dev/null || true)"
    dirty="$(git -C "$REPO_DIR" status --porcelain 2>/dev/null | head -n 1 || true)"
  fi
  remote_commit="$($to git ls-remote --heads "$REPO_URL" "refs/heads/$REPO_BRANCH" 2>/dev/null | awk 'NR==1{print $1}')"

  printf '\n  仓库: %s（分支 %s）\n' "$REPO_URL" "$REPO_BRANCH"
  if [ -z "$local_commit" ]; then
    if [ -d "$REPO_DIR/.git" ]; then
      printf '  本地仓库: %s（无法读取 HEAD）\n' "$REPO_DIR"
    else
      printf '  本地仓库: 未找到 %s\n' "$REPO_DIR"
    fi
  elif [ "$local_commit" = "$remote_commit" ]; then
    printf '  本地脚本: %s（与远端一致）\n' "${local_commit:0:7}"
  else
    printf '  本地脚本: %s\n' "${local_commit:0:7}"
  fi
  [ -n "$dirty" ] && warn "本地仓库有未提交改动，git pull 可能失败或冲突"

  if [ -z "$remote_commit" ]; then
    warn "无法访问远端仓库（网络超时或地址不可达），稍后再试"
  elif [ -n "$local_commit" ]; then
    if [ "$local_commit" = "$remote_commit" ]; then
      ok "脚本已是最新（${remote_commit:0:7}）"
    else
      printf '  远端脚本: %s\n' "${remote_commit:0:7}"
      printf '  脚本更新: %s发现更新%s（本地 %s → 远端 %s）\n' "$C_CYA" "$C_RST" "${local_commit:0:7}" "${remote_commit:0:7}"
    fi
  else
    printf '  远端脚本: %s\n' "${remote_commit:0:7}"
  fi

  local_ver="$(dsh_version)"
  remote_ver=""
  raw="$(repo_raw_url)"
  if [ -n "$raw" ] && command -v curl >/dev/null 2>&1; then
    remote_ver="$($to curl -fsSL --max-time 8 "$raw" 2>/dev/null | sed -n 's/^DEFAULT_VERSION="\([^"]*\)".*/\1/p' | head -n 1)"
  fi
  printf '  本机 DSH: %s\n' "$local_ver"
  if [ -n "$remote_ver" ]; then
    printf '  仓库目标 DSH: %s\n' "$remote_ver"
    if [ "$remote_ver" != "$local_ver" ] && [ "$local_ver" != "未安装" ]; then
      printf '  DSH 更新: %s发现更新%s（%s → %s）\n' "$C_CYA" "$C_RST" "$local_ver" "$remote_ver"
    elif [ "$remote_ver" = "$local_ver" ]; then
      ok "DSH 版本与仓库一致"
    fi
  fi

  printf '\n  升级不会动 ~/.dsh 里的会话/凭据/API Key/工作区/插件；仅替换程序与启动器。\n'
  printf '  升级命令（需手动执行）：\n'
  if [ -z "$local_commit" ]; then
    printf '    git clone %s %s\n' "$REPO_URL" "$REPO_DIR"
  fi
  printf '    cd %s && git pull && bash dsh0.3/install.sh --skip-pkg\n' "$REPO_DIR"
}

# 卸载：主进程把自己拷到 $TMPDIR 再 exec，避免删除正在执行的脚本文件
do_uninstall() {
  local c TMPD TMP
  printf '\n'
  warn "即将完全卸载 DSH：程序本体、dsh / dsh-launcher 命令、~/.dsh（配置/会话/凭据/工作区/插件）、"
  warn "~/.dsh-termux（启动器与日志），并移除 ~/.bashrc 中本仓库写入的引用。"
  read -rp "  确认卸载？输入 y 确认（其他取消）: " c || return 1
  case "$c" in
    y|Y) ;;
    *) info "已取消。"; return 0 ;;
  esac

  TMPD="${TMPDIR:-$PREFIX/tmp}"
  mkdir -p "$TMPD" 2>/dev/null || true
  TMP="$TMPD/dsh-uninstall-$$.sh"
  cat > "$TMP" <<'EOS'
#!/data/data/com.termux/files/usr/bin/bash
# 独立卸载脚本（由启动器菜单 6 生成，从临时文件运行）
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
DSH_CONF="${DSH_HOME:-$HOME_DIR/.dsh}"
STATE_DIR="$HOME_DIR/.dsh-termux"
PIDFILE="$DSH_CONF/dsh-web.pid"
ACCESS="$DSH_CONF/dsh-web.access"
BASHRC="$HOME_DIR/.bashrc"
NPMRC="$HOME_DIR/.npmrc"
NPMRC_BACKUP="$HOME_DIR/.npmrc.dsh.bak"
NPM_ROOT="$PREFIX/lib/node_modules"

find_pids() {
  local d p cmd
  for d in /proc/[0-9]*; do
    p="${d#/proc/}"
    [ -r "$d/cmdline" ] || continue
    cmd="$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)"
    case "$cmd" in
      *"/@deepseek-ai/dsh/lib/bin.js"*" web"*) printf '%s\n' "$p" ;;
    esac
  done
}

# 1) 停止所有 dsh web 进程
for p in $(find_pids); do kill -TERM "$p" 2>/dev/null || true; done
sleep 0.6
for p in $(find_pids); do kill -KILL "$p" 2>/dev/null || true; done
rm -f "$PIDFILE" "$ACCESS" 2>/dev/null || true

# 2) 卸载 npm 全局包（失败时退化为删除本体目录）
if command -v npm >/dev/null 2>&1; then
  npm uninstall -g @deepseek-ai/dsh >/dev/null 2>&1 || true
fi
[ -d "$NPM_ROOT/@deepseek-ai/dsh" ] && rm -rf "$NPM_ROOT/@deepseek-ai/dsh"
rm -f "$PREFIX/bin/dsh-termux" "$PREFIX/bin/dsh-launcher" "$PREFIX/bin/dsh"

# 3) 清理启动器与 DSH 数据（仅在用户确认卸载后执行）
rm -rf "$STATE_DIR" "$DSH_CONF" "$HOME_DIR/.dsh-mobile"
rm -f "$HOME_DIR/.dsh-bootstrap-installer.sh" "$HOME_DIR/.dsh_deploy_manifest.txt"

# 4) 还原 .npmrc
if [ -f "$NPMRC_BACKUP" ]; then
  cp -f "$NPMRC_BACKUP" "$NPMRC" && rm -f "$NPMRC_BACKUP"
fi

# 5) 清理 ~/.bashrc 里本仓库写入的行
if [ -f "$BASHRC" ]; then
  tmp="$BASHRC.dsh-un.$$"
  if sed -e '/dshrc\.sh/d' \
         -e '/# dsh-termux shell 集成/d' \
         -e '/^export DSH_HOME="\${DSH_HOME:-\$HOME\/\.dsh}"$/d' "$BASHRC" > "$tmp" 2>/dev/null; then
    mv "$tmp" "$BASHRC"
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
fi

echo "[OK] 卸载完成：DSH 本体、启动器、~/.dsh 数据与 ~/.dsh-termux 均已删除。"
exit 0
EOS
  chmod 700 "$TMP" 2>/dev/null || true
  exec "$PREFIX/bin/bash" "$TMP"
}

do_kill_all_and_exit() {
  info "正在终止所有 DSH 进程..."
  if acquire_lock; then
    if stop_all; then ok "已终止所有 DSH 进程。"; else info "没有运行中的 DSH 进程。"; fi
    release_lock
  else
    if stop_all; then ok "已终止所有 DSH 进程。"; else info "没有运行中的 DSH 进程。"; fi
  fi
  echo "已退出。"
  exit 0
}

# ------------------------------------------------------------ 菜单界面
menu_banner() {
  local ver status tok
  ver="$(dsh_version)"
  status="$(status_text)"
  tok="$(token_remaining_text)"
  if [ -t 1 ]; then
    clear 2>/dev/null || printf '\033[2J\033[H'
  fi
  cat <<EOF
──────────────────────────────────────────
  DSH 控制菜单
──────────────────────────────────────────
  1) 启动
  2) 关闭
  3) 端口变更
  4) Token 更新
  5) 检查更新
  6) 卸载
  0) 终止所有进程并退出
──────────────────────────────────────────
  DSH 版本：$ver
  状态：$status
  Token 有效期：$tok
──────────────────────────────────────────
EOF
}

run_menu() {
  local opt
  while :; do
    menu_banner
    if ! read -rp "请输入数字: " opt; then
      echo
      break
    fi
    case "$opt" in
      1)
        do_start
        read -rp "按回车返回菜单..." _ || break
        ;;
      2)
        do_stop
        read -rp "按回车返回菜单..." _ || break
        ;;
      3)
        do_port_change
        read -rp "按回车返回菜单..." _ || break
        ;;
      4)
        # 无确认、不打印地址：更新中 → 更新成功 → 直接回菜单
        do_token_update
        ;;
      5)
        do_check_update
        read -rp "按回车返回菜单..." _ || break
        ;;
      6)
        do_uninstall
        ;;
      0|q|Q)
        do_kill_all_and_exit
        ;;
      *)
        warn "无效输入: $opt"
        sleep 0.8
        ;;
    esac
  done
}

# ------------------------------------------------------------ 命令行入口
cmd_start_cli() {
  local host port open_after=1
  host="$(conf_get HOST 127.0.0.1)"
  port="$(conf_get PORT 3080)"
  while [ $# -gt 0 ]; do
    case "$1" in
      --host) [ $# -ge 2 ] || die "start: --host 缺少参数"; host="$2"; shift 2 ;;
      --port) [ $# -ge 2 ] || die "start: --port 缺少参数"; port="$2"; shift 2 ;;
      --no-open) open_after=0; shift ;;
      *) die "start: 未知参数 $1" ;;
    esac
  done
  valid_port "$port" || die "无效端口: $port"
  start_server "$host" "$port" "$open_after"
}

cmd_status() {
  local url
  printf 'DSH 版本: %s\n' "$(dsh_version)"
  printf '状态: %s\n' "$(status_text)"
  printf 'Token 有效期: %s\n' "$(token_remaining_text)"
  url="$(current_url)"
  [ -n "$url" ] && printf '入口地址: %s\n' "$url"
  printf '配置端口: %s\n' "$(conf_get PORT 3080)"
  printf '数据目录: %s\n' "$DSH_CONF"
  printf '日志: %s\n' "$LOGFILE"
}

cmd_url() {
  local url
  url="$(current_url)"
  [ -n "$url" ] || return 1
  printf '%s\n' "$url"
}

usage_cli() {
  cat <<'EOF'
用法: dsh-launcher [命令]（不带命令进入控制菜单）

命令:
  menu                     打开控制菜单（默认）
  start [--host H] [--port P] [--no-open]   后台启动并保存 token
  stop                     关闭所有 dsh web 实例
  status                   显示版本/运行状态/token 有效期/入口地址
  url                      输出当前有效的入口地址（含 token）
  token-update             重启服务生成新 token（不打开浏览器）
  check-update             检查仓库脚本与 DSH 版本更新（只读）
  kill-all                 终止所有 DSH 进程
EOF
}

ensure_conf

case "${1:-menu}" in
  menu) run_menu ;;
  start) shift; cmd_start_cli "$@" ;;
  stop) do_stop ;;
  status) cmd_status ;;
  url) cmd_url ;;
  token-update) do_token_update ;;
  check-update) do_check_update ;;
  kill-all) do_kill_all_and_exit ;;
  uninstall) do_uninstall ;;
  version|-v|--version)
    printf 'dsh-launcher %s\n' "$LAUNCHER_VERSION"
    printf 'DSH %s\n' "$(dsh_version)"
    ;;
  -h|--help|help) usage_cli ;;
  *) usage_cli >&2; exit 2 ;;
esac

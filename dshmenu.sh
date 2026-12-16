#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
#  dshmenu.sh — DSH 控制菜单（适配 DSH 0.3.0+）
#
#  用法：dsh（无参数，经 dshrc.sh 的函数进入）或 bash dshmenu.sh
#  设计：不修改 dsh 本体、不注入 client.js、不使用 caddy。
#        局域网访问直接用 dsh 0.3.0 的 `--host <具体网卡 IP>`。
# ============================================================
set -u

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
DSH_DIR="${DSH_DIR:-$PREFIX/lib/node_modules/@deepseek-ai/dsh}"
# dsh0.3/install.sh 装的是带 --expose-internals 的包外包装器 dsh-termux；
# npm 自带的 $PREFIX/bin/dsh 不带该 flag，shim 下启动会失败，优先用它。
if [ -n "${DSH_BIN:-}" ]; then
  :
elif [ -x "$PREFIX/bin/dsh-termux" ]; then
  DSH_BIN="$PREFIX/bin/dsh-termux"
else
  DSH_BIN="$PREFIX/bin/dsh"
fi
DSH_CONF="${DSH_HOME:-$HOME/.dsh}"
WORKSPACE="${DSH_WORKSPACE:-$DSH_CONF/workspace}"
PIDFILE="$DSH_CONF/dsh-web.pid"
LOGFILE="$DSH_CONF/dsh-web.log"
DEFAULT_PORT="${DSH_PORT:-3080}"
NPMRC="$HOME/.npmrc"
NPMRC_BACKUP="$HOME/.npmrc.dsh.bak"

C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_RED=$'\e[31m'; C_CYA=$'\e[36m'; C_RST=$'\e[0m'

info(){ printf '%s[i]%s %s\n'  "$C_CYA" "$C_RST" "$*"; }
ok(){   printf '%s[OK]%s %s\n' "$C_GRN" "$C_RST" "$*"; }
warn(){ printf '%s[!]%s %s\n'  "$C_YEL" "$C_RST" "$*"; }
err(){  printf '%s[ERR]%s %s\n' "$C_RED" "$C_RST" "$*"; }

menu_banner(){
  clear 2>/dev/null || true
  echo "──────────────────────────────────────────"
  echo "  DSH 控制菜单（适配 DSH 0.3.0+）"
  echo "──────────────────────────────────────────"
  echo "  1) 本机启动        127.0.0.1:${DEFAULT_PORT}"
  echo "  2) 自定义端口启动  127.0.0.1:<端口>"
  echo "  3) 局域网启动      --host <局域网 IP>"
  echo "  4) 停止服务"
  echo "  5) 查看状态"
  echo "  6) 完全卸载"
  echo "  0) 退出"
  echo "──────────────────────────────────────────"
}

valid_port(){
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 65535 ] 2>/dev/null
}

# 读端口到全局变量 ASKED_PORT（不用命令替换，避免子 shell 读 stdin 的差异）
ASKED_PORT=""
ask_port(){
  local def="${1:-$DEFAULT_PORT}" p
  while :; do
    read -rp "端口 [默认 ${def}]: " p || return 1
    [ -z "$p" ] && p="$def"
    if valid_port "$p"; then ASKED_PORT="$p"; return 0; fi
    warn "端口无效: $p（需 1-65535）"
  done
}

# 取局域网 IPv4（优先 ip 命令，其次 ifconfig）
lan_get_ip(){
  local ip=""
  if command -v ip >/dev/null 2>&1; then
    ip=$(ip -4 -o addr show 2>/dev/null | awk '
      $2 != "lo" && $2 !~ /^(docker|tun|virbr|rmnet)/ {
        split($4, a, "/"); print a[1]; exit
      }')
  fi
  if [ -z "$ip" ] && command -v ifconfig >/dev/null 2>&1; then
    ip=$(ifconfig 2>/dev/null | awk '
      /^[a-zA-Z]/ { ifc = $1 }
      /inet / && ifc !~ /^(lo|docker|tun|virbr|rmnet)/ {
        v = $2; sub(/^addr:/, "", v); print v; exit
      }')
  fi
  printf '%s' "$ip"
}

# 返回正在运行的 dsh web 进程 PID（pidfile 优先，其次 pgrep）
server_pid(){
  local pid=""
  if [ -f "$PIDFILE" ]; then
    pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null \
       && tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q "lib/bin.js"; then
      printf '%s' "$pid"
      return 0
    fi
  fi
  pid="$(pgrep -f "$DSH_DIR/lib/bin.js" 2>/dev/null | head -n 1 || true)"
  if [ -n "$pid" ]; then
    printf '%s' "$pid"
    return 0
  fi
  return 1
}

# 从 /proc/<pid>/cmdline 取 --host / --port
proc_arg(){
  local pid="$1" key="$2" def="$3" v=""
  v="$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null | awk -v k="$key" '
    $0 == k { getline; print; exit }')"
  if [ -n "$v" ]; then printf '%s' "$v"; else printf '%s' "$def"; fi
}

probe_once(){
  local host="$1" port="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -s -o /dev/null --connect-timeout 1 --max-time 2 "http://${host}:${port}/" >/dev/null 2>&1
  else
    ( exec 3<>"/dev/tcp/${host}/${port}" ) 2>/dev/null
  fi
}

probe_wait(){
  local host="$1" port="$2" i=0
  while [ "$i" -lt 40 ]; do
    probe_once "$host" "$port" && return 0
    sleep 0.5
    i=$((i + 1))
  done
  return 1
}

open_browser(){
  if command -v termux-open-url >/dev/null 2>&1; then
    ( termux-open-url "$1" >/dev/null 2>&1 & )
  fi
}

# 读取日志里打印的带 token 入口 URL（start 为启动前的日志行数，只看新增行）
read_auth_url(){
  local start="${1:-0}" url=""
  url="$(tail -n +"$((start + 1))" "$LOGFILE" 2>/dev/null | tr -d '\r' \
    | grep -oE "https?://[^[:space:]]*[?&]token=[A-Za-z0-9_.~%=-]+" | tail -n 1 || true)"
  printf '%s' "$url"
}

# 停止当前 dsh web（只按 server_pid 找到的那个 PID 停，不误杀别的进程）
stop_server(){
  local pid i=0
  pid="$(server_pid || true)"
  if [ -z "$pid" ]; then
    rm -f "$PIDFILE"
    warn "没有正在运行的 DSH 服务。"
    return 0
  fi
  kill "$pid" 2>/dev/null || true
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do
    sleep 0.25
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$PIDFILE"
  ok "已停止 DSH 服务（PID $pid）"
}

# start_server <host> <port> [是否自动打开浏览器 0/1]
start_server(){
  local host="$1" port="$2" open_after="${3:-1}"
  if [ ! -x "$DSH_BIN" ]; then
    err "未找到 dsh 命令: $DSH_BIN（请先完成安装）"
    return 1
  fi
  local pid
  pid="$(server_pid || true)"
  if [ -n "$pid" ]; then
    warn "已有 DSH 服务在运行（PID $pid，端口 $(proc_arg "$pid" --port "$DEFAULT_PORT")）。"
    warn "如需换端口/模式，请先选 4 停止服务。"
    return 1
  fi
  mkdir -p "$WORKSPACE" "$DSH_CONF"
  local log_start=0
  [ -f "$LOGFILE" ] && log_start="$(wc -l < "$LOGFILE" 2>/dev/null || echo 0)"
  log_start=$((log_start + 0))
  info "启动 dsh web --host $host --port $port --no-open ..."
  # 必须从工作区目录启动：dsh 以 process.cwd() 作为默认 workspace 根。
  (
    cd "$WORKSPACE" || exit 1
    setsid nohup "$DSH_BIN" web --host "$host" --port "$port" --no-open >>"$LOGFILE" 2>&1 &
    echo $! > "$PIDFILE"
  )
  if ! probe_wait "$host" "$port"; then
    err "服务未能在端口 $port 就绪。最近日志："
    tail -n 15 "$LOGFILE" 2>/dev/null || true
    pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
    rm -f "$PIDFILE"
    return 1
  fi
  ok "服务已就绪（PID $(cat "$PIDFILE" 2>/dev/null || echo '?')）"
  local auth_url=""
  auth_url="$(read_auth_url "$log_start")"
  if [ -n "$auth_url" ]; then
    # DSH 0.3+ 有访问鉴权：根路径裸访问会 401，必须先用日志里打印的 ?token= 地址换 cookie
    echo "  访问地址（含登录 token）: ${C_CYA}${auth_url}${C_RST}"
    echo "  说明: 浏览器用上面完整地址打开（换到 cookie 后，之后可直接 http://${host}:${port}）"
    [ "$open_after" = "1" ] && open_browser "$auth_url"
  else
    echo "  访问地址: ${C_CYA}http://${host}:${port}${C_RST}"
    [ "$open_after" = "1" ] && open_browser "http://${host}:${port}"
  fi
  return 0
}

launch_local(){
  local port="$1" host="127.0.0.1"
  start_server "$host" "$port" 1 || return 1
  echo "  日志: $LOGFILE（停止服务: 菜单 4）"
}

launch_lan(){
  local ip port k pid
  ip="$(lan_get_ip)"
  if [ -z "$ip" ]; then
    err "未获取到局域网 IP（请确认已连接 Wi-Fi）。"
    return 1
  fi
  echo "  局域网 IP: $ip"
  echo "${C_YEL}  ⚠ 开启后同一网络内的其它设备可访问 DSH（含读写文件/执行命令能力），${C_RST}"
  echo "${C_YEL}    请仅在可信的 Wi-Fi 下使用。${C_RST}"
  read -rp "  确认开启？输入 y 继续（其他返回）: " k || return 1
  case "$k" in
    y|Y) ;;
    *) warn "已取消。"; return 0 ;;
  esac
  ask_port "$DEFAULT_PORT" || return 1
  port="$ASKED_PORT"
  pid="$(server_pid || true)"
  if [ -n "$pid" ]; then
    read -rp "  已有实例在运行（PID $pid）。是否停止后以局域网模式重启？(y/N): " k || return 1
    case "$k" in
      y|Y) stop_server ;;
      *) warn "已取消。"; return 0 ;;
    esac
  fi
  start_server "$ip" "$port" 1 || return 1
  echo "  其它设备: 用上面含 token 的完整地址（同一 Wi-Fi）打开；首次必须带 token，之后 cookie 有效。"
  echo "  本机浏览器也用该地址（服务只绑定在 $ip 上，127.0.0.1 不可用）。"
  echo "  服务在后台常驻；停止请回菜单选 4。"
}

cmd_status(){
  local pid port host
  pid="$(server_pid || true)"
  if [ -z "$pid" ]; then
    warn "DSH 服务未运行。"
    return 0
  fi
  port="$(proc_arg "$pid" --port "$DEFAULT_PORT")"
  host="$(proc_arg "$pid" --host 127.0.0.1)"
  ok "运行中: PID $pid，监听 $host:$port"
  echo "  访问地址: http://${host}:${port}"
  local auth_url
  auth_url="$(read_auth_url 0)"
  if [ -n "$auth_url" ]; then
    echo "  入口 URL（最近一次启动日志里含 token 的地址）:"
    echo "    ${C_CYA}${auth_url}${C_RST}"
    echo "  注: 浏览器首次需用带 token 的地址打开；若显示 401 说明 token 已过期，重选 1/2/3 重启即可。"
  fi
  case "$host" in
    127.0.0.1|localhost|::1) ;;
    *) echo "  局域网设备也用同一地址（同一 Wi-Fi 下）" ;;
  esac
  echo "  日志: $LOGFILE"
}

cmd_uninstall(){
  echo
  warn "即将完全卸载 DSH：程序本体、dsh 命令、~/.dsh（配置/会话/凭据/工作区）、~/.dsh-mobile、菜单引用。"
  local c
  read -rp "确认卸载？输入 y 确认（其他返回）: " c || return 1
  case "$c" in
    y|Y) ;;
    *) info "已取消。"; return 0 ;;
  esac
  stop_server
  [ -d "$DSH_DIR" ] && { rm -rf "$DSH_DIR"; ok "已删除本体 $DSH_DIR"; }
  [ -f "$DSH_BIN" ] && { rm -f "$DSH_BIN"; ok "已删除命令 $DSH_BIN"; }
  if [ -f "$PREFIX/bin/dsh-termux" ]; then
    rm -f "$PREFIX/bin/dsh-termux" && ok "已删除启动器 $PREFIX/bin/dsh-termux"
  fi
  rm -rf "$HOME/.dsh-termux" 2>/dev/null || true
  if [ -f "$NPMRC_BACKUP" ]; then
    cp -f "$NPMRC_BACKUP" "$NPMRC" && rm -f "$NPMRC_BACKUP" && ok "已还原 .npmrc"
  fi
  rm -rf "$DSH_CONF" "$HOME/.dsh-mobile" 2>/dev/null || true
  rm -f "$HOME/.dsh-bootstrap-installer.sh" "$HOME/.dsh_deploy_manifest.txt" 2>/dev/null || true
  if [ -f "$HOME/.bashrc" ]; then
    sed -i '/dshrc\.sh/d' "$HOME/.bashrc" 2>/dev/null || true
  fi
  ok "卸载完成（npm 全局包 pnpm/node-gyp 等保留）。"
  echo
  exit 0
}

# ---- 主循环 ----
while :; do
  menu_banner
  if ! read -rp "请输入数字（0=退出）: " opt; then
    echo
    break
  fi
  case "$opt" in
    1)
      launch_local "$DEFAULT_PORT"
      read -rp "按回车返回菜单..." _ || break
      ;;
    2)
      if ask_port "$DEFAULT_PORT"; then
        launch_local "$ASKED_PORT"
      fi
      read -rp "按回车返回菜单..." _ || break
      ;;
    3)
      launch_lan
      read -rp "按回车返回菜单..." _ || break
      ;;
    4)
      stop_server
      read -rp "按回车返回菜单..." _ || break
      ;;
    5)
      cmd_status
      read -rp "按回车返回菜单..." _ || break
      ;;
    6)
      cmd_uninstall
      ;;
    0|q|Q|quit|exit)
      echo "退出。"
      break
      ;;
    *)
      warn "无效输入: $opt"
      sleep 1
      ;;
  esac
done

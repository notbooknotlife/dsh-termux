#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
#  dshmenu.sh — 兼容入口（旧控制菜单已迁移到 dsh0.3/launcher.sh）
#
#  新入口：
#    1) 交互式 shell 直接输入 dsh（无参数）
#    2) dsh-launcher（安装器写入 $PREFIX/bin/dsh-launcher）
#    3) bash ~/dsh-termux/dsh0.3/launcher.sh
# ============================================================
set -u

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

if [ -x "$PREFIX/bin/dsh-launcher" ]; then
  exec "$PREFIX/bin/dsh-launcher" "$@"
fi

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SELF_DIR/dsh0.3/launcher.sh" ]; then
  exec "$PREFIX/bin/bash" "$SELF_DIR/dsh0.3/launcher.sh" "$@"
fi

echo "[!] 未找到已安装的启动器：请先执行 bash dsh0.3/install.sh" >&2
exit 1

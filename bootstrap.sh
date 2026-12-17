#!/data/data/com.termux/files/usr/bin/bash
# ============================================================================
# bootstrap.sh —— 首次安装的「一条命令」引导器
#
# 用途：Termux 刚装好（本地还没有本仓库）时，一条命令完成：
#       确保 git → 克隆/更新仓库到 ~/dsh-termux → 执行 dsh0.3/install.sh
#       （工具链 pkg 安装、npm 安装 DSH、移植层、启动器、自动启动都在 install.sh 里）
#
# 用法（Termux 内任选其一）:
#   curl -fsSL https://raw.githubusercontent.com/notbooknotlife/dsh-termux/main/bootstrap.sh | bash
#   bash <(curl -fsSL https://raw.githubusercontent.com/notbooknotlife/dsh-termux/main/bootstrap.sh)
#   bash bootstrap.sh [install.sh 的参数，如 --no-start / --version 0.3.0-rc.3]
#
# 边界：不覆盖任何已有文件；仓库已存在只做 fast-forward 更新，失败就用现有
#       代码继续；不写 ~/.dsh；不碰正在运行的服务（install.sh 自己负责停旧）。
# ============================================================================
set -euo pipefail

REPO_URL="https://github.com/notbooknotlife/dsh-termux.git"
REPO_BRANCH="main"
REPO_DIR="$HOME/dsh-termux"
INSTALLER="$REPO_DIR/dsh0.3/install.sh"

info() { printf '[bootstrap] %s\n' "$*"; }
warn() { printf '[bootstrap][warn] %s\n' "$*" >&2; }
die()  { printf '[bootstrap][err] %s\n' "$*" >&2; exit 1; }

# 0) 必须是 Termux（且家目录可用）
if [ -z "${PREFIX:-}" ] || [ ! -d "${PREFIX}" ]; then
  die "未检测到 Termux 环境（PREFIX 为空）。请在 Termux App 内运行。"
fi
[ -n "${HOME:-}" ] || die "HOME 未设置"

# 1) 确保 git（Termux 通常自带；缺了才装，不升级已装好的包）
if ! command -v git >/dev/null 2>&1; then
  command -v pkg >/dev/null 2>&1 || die "缺少 git 且找不到 pkg 命令，无法继续。"
  info "未检测到 git，执行 pkg install -y git ..."
  pkg install -y git || die "安装 git 失败，请检查网络后重试。"
fi

# 2) 获取仓库（已有则只做 fast-forward，不覆盖本地改动）
if [ -d "$REPO_DIR/.git" ]; then
  info "已有仓库 $REPO_DIR，尝试更新到最新 $REPO_BRANCH ..."
  if git -C "$REPO_DIR" pull --ff-only origin "$REPO_BRANCH" >/dev/null 2>&1; then
    info "仓库已是最新。"
  else
    warn "仓库更新失败（可能网络异常或存在本地改动）；使用现有代码继续，不改动您的文件。"
  fi
elif [ -d "$REPO_DIR" ]; then
  [ -f "$INSTALLER" ] || die "$REPO_DIR 已存在但不是本仓库（缺少 .git 和 dsh0.3/install.sh）。请先移走该目录再重试。"
  warn "$REPO_DIR 不是 git 仓库，直接使用其中的现有文件继续。"
else
  info "克隆仓库到 $REPO_DIR ..."
  git clone --branch "$REPO_BRANCH" "$REPO_URL" "$REPO_DIR" || die "克隆仓库失败（GitHub 连接问题？换网络或换镜像后重试）。"
fi

[ -f "$INSTALLER" ] || die "仓库内容不完整：未找到 $INSTALLER"

# 3) 交给安装器（pkg 工具链 / DSH / 移植层 / 启动器 / 自动启动全在 install.sh 里）
info "开始安装：bash $INSTALLER $*"
exec bash "$INSTALLER" "$@"

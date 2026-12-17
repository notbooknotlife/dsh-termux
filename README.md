# dsh-termux

在 **Termux / Android** 上安装并运行 **DeepSeek Harness（DSH 0.3 / `dsh web`）** 的薄移植层安装器 + 控制菜单。

DSH 官方假设普通 Linux；Termux 没有传统 root、缺 node-gyp、Android 内核缺 Landlock/bubblewrap、原生模块需现场编译。本仓库只做必要移植，其余交给官方 npm 包原样安装。

当前锁定版本：**`0.3.0-rc.3`**（Node `^24.22.3 || >=26.13.1`，25.x 不满足）。

## 仓库结构

```
dsh-termux/
├─ bootstrap.sh         # 一条命令引导器（装 git → 拉仓库 → 调安装器）
├─ dsh0.3/
│  ├─ install.sh        # 9 步安装器
│  ├─ launcher.sh       # 启动器 / 控制菜单（支持子命令）
│  └─ 新手命令合集.md    # 从装 Termux 到卸载的完整命令流程
├─ README.md
├─ LICENSE
└─ .gitattributes / .gitignore
```

仓库本身只有这些文件。安装后的启动器会复制到 `~/.dsh-termux/launcher.sh`，不再依赖仓库目录。

## 快速开始

在**干净的新装 Termux** 里（先自行更新软件源；网络慢可先 `termux-change-repo` 换清华源）：

```sh
# ① 更新软件源
pkg update -y && pkg upgrade -y

# ② 一条命令安装（约 5~20 分钟，保持 Termux 前台、别锁屏）
#    引导器会：确保 git → 克隆仓库到 ~/dsh-termux → 执行 9 步安装器（含 pkg 工具链）
termux-wake-lock
curl -fsSL https://raw.githubusercontent.com/notbooknotlife/dsh-termux/main/bootstrap.sh | bash
termux-wake-unlock

# ③ 让 dsh 命令生效
source ~/.bashrc   # 或重开一个 Termux 会话

# ④ 打开控制菜单（安装器末尾已自动后台启动并打印过入口地址）
dsh
```

`raw.githubusercontent.com` 连不上时，任选一条替换第 ② 步的命令：

```sh
# 镜像 1：jsDelivr CDN
curl -fsSL https://fastly.jsdelivr.net/gh/notbooknotlife/dsh-termux@main/bootstrap.sh | bash

# 镜像 2：先下载再执行（可检查脚本内容）
curl -fsSL https://raw.githubusercontent.com/notbooknotlife/dsh-termux/main/bootstrap.sh -o ~/bootstrap.sh && bash ~/bootstrap.sh

# 手动方式：自己拉仓库再装（与引导器等价）
pkg install -y git
git clone https://github.com/notbooknotlife/dsh-termux.git ~/dsh-termux
cd ~/dsh-termux && bash dsh0.3/install.sh
```

引导器也接受参数并透传给安装器，例如 `bash ~/bootstrap.sh --no-start`、`--version 0.3.0-rc.3`；仓库已存在时只做 `git pull --ff-only`，有本地改动不会被覆盖。
零基础用户的逐条说明、报错对照表见 [`dsh0.3/新手命令合集.md`](dsh0.3/新手命令合集.md)。

## 安装器做了什么（`dsh0.3/install.sh`）

固定 9 步，任何硬步骤失败立即非零退出：

1. **工具链**：`nodejs python clang make cmake binutils pkg-config git curl libandroid-spawn libandroid-support libandroid-glob`；`pnpm` 为**可选能力**（装失败只警告，不影响 DSH 本体与 `dsh web`，只影响 `dsh plugin` 装第三方插件）。
2. **预检版本**：读取 npm registry 元数据，校验目标版本与 Node `engines`。
3. **官方安装**：`npm install -g @deepseek-ai/dsh@<版本>`，并带 `--allow-scripts=@deepseek-ai/dsh-subprocess-local,koffi,node-pty,protobufjs`（npm 12+ 默认拦截依赖编译脚本，不加则 koffi/node-pty 不会编译）。安装前预下载 Node 头文件并给缓存 `common.gypi` 补 `android_ndk_path`，供 node-pty 编译。
4. **校验安装结果**：所有 `@deepseek-ai/dsh-*` 版本精确一致、无旧版残留；校验 `koffi.node`、`pty.node` 真实存在。
5. **移植层（唯一包内改动）**：把 `node-addon-require-builtin/lib/index.js` 替换为 JS shim；用 sha256 三态校验（`APPLIED / SKIP / REAPPLIED / PATCH_CONFLICT`），上游文件变化时拒绝修改并报冲突，原文件备份为 `*.dsh-upstream`。
6. **包外启动器与 shell 集成**：写入 `$PREFIX/bin/dsh-termux`（带 `--expose-internals` 调官方入口）、`$PREFIX/bin/dsh-launcher`、`~/.dsh-termux/launcher.sh`、`~/.dsh-termux/dshrc.sh`，并在 `~/.bashrc` 幂等追加一行 `source ~/.dsh-termux/dshrc.sh`。`dshrc.sh` 定义 `dsh` 函数：**无参数打开控制菜单，带参数透传给 `dsh-termux`**。
7. **工作区与 profile patch**：`~/.dsh/workspace`；`~/.dsh/profiles/web/cordis.patch.yml` 只合并缺失的 fs-sandbox 配置，已有内容保留并先备份。
8. **冒烟验证**：在随机端口真实启动 `dsh web`，用 `?token=` 换 Cookie 后验证首页返回 200+HTML。
9. **自动启动并保存 token**：按 `launcher.conf`（默认 `127.0.0.1:3080`）后台启动，把本次带 token 的入口地址写入 `~/.dsh/dsh-web.access` 并打印；启动失败只警告，不影响安装成功。`--no-start` 可跳过此步。

升级/重跑安装器（`cd ~/dsh-termux && git pull && bash dsh0.3/install.sh --skip-pkg`）时：

- 安装前先停掉正在运行的旧服务，避免替换文件时旧进程占用；
- `launcher.conf` 已存在则保留（不覆盖改过的端口），`dsh-termux` / `launcher.sh` / `dshrc.sh` 内容未变则跳过重写；
- 不触碰 `~/.dsh` 里的会话、凭据、API Key、工作区、profile 与已装插件；
- `cordis.patch.yml` 只补缺失项，shim 上游变化时中止而不是乱改。

### 安装器选项

| 命令 | 作用 |
|------|------|
| `bash dsh0.3/install.sh` | 默认安装（装完自动启动服务） |
| `bash dsh0.3/install.sh --version 0.3.0-rc.3` | 指定精确版本 |
| `bash dsh0.3/install.sh --skip-pkg` | 不自动 `pkg install`（重跑/升级用） |
| `bash dsh0.3/install.sh --skip-smoke` | 跳过最后的 web 冒烟（不推荐） |
| `bash dsh0.3/install.sh --no-start` | 只安装，不自动后台启动 |
| `bash dsh0.3/install.sh -h` | 查看帮助 |

## 安装后生成的文件

| 路径 | 内容 |
|------|------|
| `~/.dsh-termux/launcher.sh` | 启动器/控制菜单脚本 |
| `~/.dsh-termux/launcher.conf` | 持久配置：`PORT=3080`、`HOST=127.0.0.1`、`REPO_URL`、`REPO_BRANCH`、`REPO_DIR`、`COOKIE_DAYS=30`；菜单 3 改端口写这里，升级不覆盖 |
| `~/.dsh-termux/dshrc.sh` | shell 集成（定义 `dsh` 函数） |
| `~/.dsh-termux/manifest.json`、`logs/` | 移植记录（shim 哈希、版本）与安装/冒烟日志 |
| `~/.dsh/workspace` | DSH 工作区（Web UI 读写文件默认目录） |
| `~/.dsh/profiles/web/cordis.patch.yml` | profile patch（只合并缺失的 fs-sandbox 配置） |
| `~/.dsh/dsh-web.access` | 本次运行的入口 URL（含 token）、host/port/pid、`issued_at/expires_at`（600 权限）；停止服务时删除 |
| `~/.dsh/dsh-web.pid`、`~/.dsh/dsh-web.log` | PID 缓存（判定以 `/proc` 真实进程为准）与服务日志 |
| `$PREFIX/bin/dsh-termux`、`$PREFIX/bin/dsh-launcher` | 命令入口，不占用 npm 的 `dsh` bin |
| `~/.bashrc` 追加的三行 | 注释 + `export DSH_HOME` + `source ~/.dsh-termux/dshrc.sh`，幂等不重复 |

## 控制菜单（`dsh` / `dsh-launcher`）

```text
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
  DSH 版本：0.3.0-rc.3
  状态：运行中 127.0.0.1:3080（PID 12345）
  Token 有效期：剩余 30 天
──────────────────────────────────────────
```

未运行时底部显示 `状态：未运行`、`Token 有效期：已失效`。

| 输入 | 行为 |
|------|------|
| **1 启动** | 未运行：按 `launcher.conf` 的 `HOST:PORT` 后台启动、保存 token、打印入口地址并尝试打开浏览器；已在运行：不重复启动，显示当前地址与有效期 |
| **2 关闭** | 停止当前用户全部 `dsh web` 实例（含手动启动的），清运行态，留在菜单 |
| **3 端口变更** | 子页面显示当前端口与运行状态；输入新端口并校验（1-65535、不同于当前、未被占用；回车取消）。运行中：先停服务 → 写入 `launcher.conf` → 用新端口启动；未运行：只保存，下次启动生效；校验失败不改任何东西 |
| **4 Token 更新** | 无确认、不打印地址：显示「Token 更新中...」→ 停止并用当前 host/port 重启 → 「Token 更新成功」→ 自动回到菜单。旧 token 立即失效，底部有效期重置为 30 天；已登录浏览器的 Cookie 不受影响 |
| **5 检查更新** | 只读：对比本地 `~/dsh-termux` 与远端仓库 commit，并读取远端 `dsh0.3/install.sh` 的 `DEFAULT_VERSION` 对比本机版本；只打印结果与升级命令，不改文件/服务 |
| **6 卸载** | 确认 `y` 后停全部进程，删除 DSH 本体、`dsh-termux`/`dsh-launcher`/`dsh`、`~/.dsh-termux`、`~/.dsh`，清理 `~/.bashrc` 中本仓库写入的行并还原 `.npmrc.dsh.bak`，退出菜单 |
| **0 退出** | 终止所有 DSH 进程（含手动实例与子进程），清运行态，退出菜单；不碰 Termux shell 与其它程序 |

常用子命令：

```sh
dsh-launcher start [--host H] [--port P] [--no-open]
dsh-launcher stop | status | url | token-update | check-update | kill-all
```

前台直接运行：`dsh web --no-open`（`Ctrl-C` 停止）。`dsh` 函数只在交互式 bash 生效；脚本、cron、SSH 非交互环境请用 `dsh-termux` 或 `dsh-launcher`。

## Token 与登录态

- DSH 0.3+ 的 web 有访问鉴权：没有登录 Cookie 时访问 `http://127.0.0.1:3080/` 返回 **401**（不是故障）。
- 每次启动进程生成新的 `?token=`，启动器写入 `~/.dsh/dsh-web.access` 并打印。用带 token 的完整地址打开一次后，服务端签发绑定 `host:port` 的签名 Cookie（默认 **30 天**，签名密钥持久化在 `~/.dsh`），**服务重启后同一浏览器直接打开裸地址仍有效**。
- 菜单底部的 `Token 有效期：剩余 N 天` 是本次启动时刻起的 30 天保守估计（`expires_at` 字段），每次启动或 Token 更新重置为 30 天；不是全局绝对到期时间。
- 会再次 401 的情况：换端口、换访问地址（`127.0.0.1` / `localhost` / 局域网 IP 是不同 Cookie）、换浏览器/无痕、清浏览器数据、超过 30 天、主动退登、删过 `~/.dsh`。此时用 `dsh-launcher url` 或菜单 1 拿最新带 token 地址重新登录一次。
- 桌面快捷方式/书签只存裸地址 `http://127.0.0.1:3080/`，登录过一次后即可直接点开。

## 局域网访问

0.3 拒绝 `--host 0.0.0.0`，只接受具体网卡 IP：

```sh
dsh-launcher stop
dsh-launcher start --host 192.168.1.23 --port 3080
```

其它设备（同一 Wi-Fi）用终端打印的 `http://192.168.x.x:3080/?token=...` 打开；该地址与 `127.0.0.1:3080` 的登录 Cookie 不通用。⚠ 同网段任何设备都能操作你的 DSH（读写文件、执行命令），只在可信网络使用；用完 `dsh` 菜单 2 关闭，再菜单 1 按本机配置启动。

## 卸载

最简单：`dsh` → 菜单 `6` → 输入 `y`。⚠ 会连 `~/.dsh`（会话/凭据/工作区/插件）与 `~/.dsh-termux` 一起删除，重要文件先备份。

想保留 `~/.dsh` 只卸程序：

```sh
dsh-launcher kill-all
npm uninstall -g @deepseek-ai/dsh
rm -f "$PREFIX/bin/dsh-termux" "$PREFIX/bin/dsh-launcher"
rm -rf ~/.dsh-termux
sed -i '/dshrc\.sh/d;/# dsh-termux shell 集成/d' ~/.bashrc
```

## 常见问题

| 现象 | 解决 |
|------|------|
| `npm warn ... install-scripts blocked` 或 `Cannot find the native Koffi module` | npm 12 拦截编译脚本。在仓库目录执行 `git pull && bash dsh0.3/install.sh`（不要加 `--skip-pkg`） |
| 浏览器 401 | 用 `dsh-launcher url` 的带 token 地址打开一次，或 `dsh` 菜单 1 / 4 刷新 |
| `dsh: command not found` | 执行 `source ~/.bashrc` 或重开 Termux 会话 |
| `dsh-launcher: command not found` | 未安装启动器：`cd ~/dsh-termux && git pull && bash dsh0.3/install.sh --skip-pkg` |
| 安装末尾提示自动启动失败 | 安装本身已成功，多半是端口被占用：`dsh` → 菜单 3 换端口 |
| 页面空白 | 确认用最新入口地址并强制刷新；仍不行看 `tail -n 30 ~/.dsh/dsh-web.log` |
| 升级 Node/系统后启动失败 | 重新执行 `bash dsh0.3/install.sh`（不加 `--skip-pkg`），会重新编译并重放 shim |

## 开发

- 所有脚本保持 LF（见 `.gitattributes`）；修改后用 `bash -n dsh0.3/install.sh dsh0.3/launcher.sh` 检查语法。
- 安装器用 `set -euo pipefail`，每一步失败即非零退出；启动器所有启停操作共用 `start_server`/`stop_server`，以 `/proc` 校验进程身份并用目录锁防并发。
- 仓库地址/分支可在 `~/.dsh-termux/launcher.conf` 的 `REPO_URL` / `REPO_BRANCH` 修改，检查更新会读取它。

## 许可证

MIT

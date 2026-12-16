# dsh-termux-deploy

在 **Termux / Android** 上一键部署 **DeepSeek Harness（DSH / `dsh web`）** 的脚本 +
手机端 UI 适配层。目标：**一条命令在干净的 Termux 上装好 DSH 并跑起来**。

> 当前启动器 / 控制菜单已适配 **DSH 0.3.0-rc.3**（`dsh web --host/--port/--no-open`，
> 局域网直接用 `--host <网卡 IP>`，不再用 caddy / 注入 client.js）。

## dsh0.3 薄移植层安装器（推荐）

`dsh0.3/install.sh` = 官方 npm 原样安装 + 最小 Termux 移植层，默认锁 `0.3.0-rc.3`：

- 锁版本 `npm install -g @deepseek-ai/dsh@0.3.0-rc.3`，并带
  `--allow-scripts=@deepseek-ai/dsh-subprocess-local,koffi,node-pty,protobufjs`。
  **npm 12+ 默认拦截依赖的 install 脚本且只 warn 不报错**：不加这个参数时 koffi / node-pty
  根本不会编译，直到运行时才报 `Cannot find the native Koffi module`。
- 安装前预下载 Node 头文件（`node-gyp install`，npmmirror 镜像兜底）并给缓存的
  `common.gypi` 补 `android_ndk_path`，供 node-pty 编译。
- 唯一包内改动：`node-addon-require-builtin` → JS shim（sha256 三态校验 + 原文件备份）。
- 包外启动器 `$PREFIX/bin/dsh-termux` + 控制菜单 `$PREFIX/bin/dsh-launcher` + shell 函数 `dsh`
  （无参数进菜单，带参数透传 `dsh-termux`）；启动器脚本安装在 `~/.dsh-termux/launcher.sh`，
  不依赖仓库目录。
- `[4/9]` 额外校验 `koffi.node`、`pty.node` 真的存在；`[8/9]` 在随机端口做真实 web 冒烟；
  `[9/9]` 冒烟通过后自动后台启动（端口取 `launcher.conf`，默认 3080），把本次带 token 的
  入口地址保存到 `~/.dsh/dsh-web.access` 并打印；启动失败只警告、不影响安装结果
  （`--no-start` 可跳过自动启动）。
- 升级重跑时：先停掉正在运行的旧 DSH 服务再执行 `npm install`；`launcher.conf` 已存在则原样保留
  （端口不会被覆盖）；`dsh-termux` / `launcher.sh` / `dshrc.sh` 内容没变则跳过重写。
- **pnpm 为可选能力**：`[1/9]` 工具链就绪后检测，没有则 `pkg install -y pnpm`；装失败只警告、
  不中止主安装（`--skip-pkg` 时只提示）。DSH 本体运行不需要 pnpm，只有 `dsh plugin add/remove`
  装第三方插件才需要它（桌面版自带 pnpm，Termux 上没有，必须自己装）。
- **打开页面需要 token，但登录态跨重启保留**：DSH 0.3+ 的 web 有访问鉴权，直接访问
  `http://127.0.0.1:3080` 在没有登录 Cookie 时返回 **401**（不是故障）。每次启动进程会生成新的
  `?token=`，由启动器写入 `~/.dsh/dsh-web.access` 并打印；用这个完整地址在浏览器打开一次后，
  服务端会种下绑定 `host:port` 的签名 Cookie（默认 **30 天**，签名密钥持久化在 `~/.dsh`），
  **服务重启后同一浏览器直接开 `http://127.0.0.1:3080/` 仍然有效**。
  - token 本身只对当前进程有效（重启即换）；菜单底部显示的 `Token 有效期：剩余 N 天`
    是从本次启动时刻起算的 30 天窗口（`dsh-web.access` 的 `expires_at`），到期后重新用最新
    入口地址打开一次即可再获得 30 天 Cookie。
  - 换端口、换 `127.0.0.1`/`localhost`/局域网 IP、换浏览器、无痕、清 Cookie、主动退登、
    删过 `~/.dsh` 时会再次 401，需要用最新入口地址重新登录。
  - 取最新入口地址：`dsh-launcher url`（或 `dsh-launcher status`），菜单 `1 启动`（已运行时
    会显示当前地址）、菜单 `4 Token 更新`（重启换新 token，但不打印地址），或
    `grep "?token=" ~/.dsh/dsh-web.log | tail -1`。

```sh
git clone https://github.com/notbooknotlife/dsh-termux.git ~/dsh-termux
cd ~/dsh-termux && bash dsh0.3/install.sh
```

> 若日志里出现 `npm warn install-scripts ... had install scripts blocked`，说明漏了
> `--allow-scripts`：重新 `git pull` 后重跑安装器即可（直接 `npm install -g` 不带该参数会复现同样问题）。

DSH 官方文档假设的是普通 Linux；Termux（无传统 root、缺 node-gyp、Android 内核缺
Landlock/bubblewrap、原生模块需现场编译）无法直接 `npm install -g` 跑起来。
本仓库把这些 Termux 差异、缺包、编译坑全部封装进 `install`，并附手机端适配。

---

## 快速开始（一键）

在**干净的新装 Termux** 里，先做两步准备（**请务必先自己更新 Termux 软件源**，
脚本不再代劳）：

```sh
# ① 刷新并升级 Termux 软件源（确保环境索引正常，网络慢也可先只 update）
pkg update -y && pkg upgrade -y

# ② 可选：授权访问手机存储（默认工作区在 Termux 内部，不强制需要）
# 如要让 DSH 也读写手机存储再执行:
# termux-setup-storage
```

> **🚀 提速 Tip：`pkg update/upgrade` 太慢或卡住？请切换国内镜像源再执行：**
>
> ```sh
> termux-change-repo
> ```
> 1.选择 mirrors.tuna.tsinghua.edu.cn  
> 2.按**回车**确认保存；  
> 3.回终端重新执行：`pkg update -y && pkg upgrade -y`  
> 4.想还原官方源，在列表里选 **`Mirrors by Termux (default repository)`** 即可。


然后一行部署（装缺失依赖→编译→装 DSH→打补丁→验证）：

```sh
bash -c "$(curl -fsSL https://raw.githubusercontent.com/notbooknotlife/DeepSeek-harness-termux/main/bootstrap.sh)" install
```

> **🇨🇳 国内用户（Gitee 镜像）**：大陆网络拉 GitHub raw 常被限速/超时。可用 **Gitee 镜像** 一键安装——同一份代码、稳定直连、不走 GitHub：
>
> ```sh
> RAW_BASE=https://gitee.com/Zyudgitee/Deepseek-harness-termux/raw/main \
> bash -c "$(curl -fsSL --max-time 30 https://gitee.com/Zyudgitee/Deepseek-harness-termux/raw/main/bootstrap.sh)" install
> ```

> **首次运行**：装编译链 + `npm install` DSH + 现场编译 koffi/node-pty 等原生模块
>（下载/编译阶段几分钟，**无输出属正常**，保持屏幕常亮）。
>
> **提速设计**：脚本**不执行 `pkg update/upgrade`**（由你自行维护、更快更可控），
> 只在需要时 `pkg install` 缺失依赖；`npm` 用 `--prefer-offline` 复用缓存；
> 已装的依赖对应步骤直接跳过。

安装器收尾会自动后台启动（可加 `--no-start` 跳过），打印带 token 的入口地址并尝试打开浏览器；
之后：

```sh
source ~/.bashrc     # 首次安装后让 dsh 函数生效；重开会话也可
dsh                  # 打开控制菜单：1 启动 / 2 关闭 / 3 端口变更 / 4 Token 更新 / 5 检查更新 / 6 卸载 / 0 退出
```

菜单底部固定显示当前 `DSH 版本`、运行状态、`Token 有效期：剩余 N 天`。首次进入页面在 **设置 → 模型**
配置 LLM API Key；之后同一浏览器可直接打开 `http://127.0.0.1:3080/`（Cookie 30 天）。
子命令：`dsh-launcher start|stop|status|url|token-update|check-update|kill-all`。

---

## 环境要求（Termux 干净环境需要哪些）

`install` 会自动安装/补齐以下内容（缺哪个补哪个）：

| 类别 | 包/工具 | 用途 |
|------|---------|------|
| **编译链** | `git curl cmake clang make gcc python binutils pkg-config termux-tools` | 编译 koffi/node-pty 等原生模块 |
| **运行时** | `nodejs`（自带 npm） | DSH 运行 |
| **库/头文件** | `libandroid-support`、`libandroid-spawn`、`libandroid-glob` | 提供 `spawn.h` 等 Bionic 缺失的 POSIX 头文件（koffi 编译必需） |
| **包管理** | `node-gyp`、`pnpm` | node-pty 编译；`pnpm` 供 `dsh plugin` 安装第三方插件（可选能力，失败不阻断安装） |
| **存储** | （可选）`termux-setup-storage` | 如需读写手机存储；默认工作区在 Termux 私有 `~/.dsh/workspace`，无需手机存储 |
| **DSH 本体** | `npm install -g @deepseek-ai/dsh` | 主程序 |
| **sharp 运行时** | `@img/sharp-wasm32` + `@emnapi/runtime` | **android-arm64 无 sharp 原生二进制，必须 WASM 兜底** |

> 环境要求版本：Node `^24.22.3 || >=26.13.1`（DSH 0.3.0 的 `engines`；25.x 不在范围内）。

---

## 命令一览

| 命令 | 说明 |
|------|------|
| `install` | 完整安装（自动装依赖/编译/装 DSH/打补丁/验证） |
| `serve [--host <具体本机IP>] [--port]` | 旧部署脚本的启动命令（0.3.0 拒绝 `0.0.0.0`；局域网用具体 `wlan` IP，`dsh0.3` 下用 `dsh-launcher start --host <IP>`） |
| `doctor` | 环境自检（node/编译链/DSH 是否就绪） |
| `status` | 查看服务/进程状态 |
| `mobile` | 重新生成手机端 UI 适配资源到 `~/.dsh-mobile` |
| `uninstall` | 卸载 DSH 并还原 `.npmrc` |

用法：`bash <脚本> 命令 [--host ip] [--port 端口]`。

---

## 安装后生成的文件/文件夹说明

`install` 默认会把工作区、手机端适配、DSH 控制菜单**收到 Termux 内部固定目录**，
方便统一管理/删除，且不污染手机存储。它们分别是什么、为什么生成：

| 路径 | 内容 | 为什么生成 |
|------|------|-----------|
| **`~/.dsh/workspace`** | DSH 的工作区根（fs-sandbox 默认目录） | DSH Web UI 读写文件都在这里，便于删除、不散到手机存储。可用 `DSH_WORKSPACE` 覆盖。 |
| **`~/.dsh/profiles/web/cordis.patch.yml`** | DSH 设置面板的 patch 配置（cwd 指向 workspace） | DSH 启动必需的 profile 配置。 |
| **`~/.dsh-mobile/`** | 手机端 UI 适配资源 | 手机浏览器注入用：`mobile.css`(样式)、`dsh-mobile.user.js`(Tampermonkey)、`bookmarklet.txt`(书签)。**一键安装会从 GitHub 自动下载**，无需 clone。 |
| **`~/.dsh-termux/launcher.sh`** | 控制菜单 / 启动器脚本 | 由安装器复制，脱离仓库目录也能用（`dsh` / `dsh-launcher` 都指向它）。 |
| **`~/.dsh-termux/launcher.conf`** | 启动器持久配置 | 首次安装生成 `PORT=3080` / `HOST=127.0.0.1` / 仓库地址 / `COOKIE_DAYS=30`；菜单 3 改端口写这里，升级不覆盖。 |
| **`~/.dsh-termux/dshrc.sh`** | shell 集成片段（定义 `dsh` 函数） | `dsh` 无参数打开控制菜单，带参数透传 `dsh-termux`。由安装器自动 source 进 `~/.bashrc`。 |
| **`~/.dsh/dsh-web.access`** | 本次启动的运行态 | 保存带 token 的入口地址、`host/port/pid/issued_at/expires_at`（600 权限）；停止服务时删除，每次启动重写。 |
| **`~/.dsh/dsh-web.pid`、`dsh-web.log`** | 运行态与日志 | PID 缓存（判断运行以 `/proc` 真实进程为准）；服务日志追加写入。 |
| **`$PREFIX/bin/dsh-termux`、`dsh-launcher`** | 包外命令入口 | `dsh-termux` 以 `--expose-internals` 启动官方入口；`dsh-launcher` 进入控制菜单/子命令。不占 npm 的 `dsh` bin。 |
| **`~/.bashrc` 追加的三行** | 注释 + `export DSH_HOME` + `source ~/.dsh-termux/dshrc.sh` | 每次开 Termux 自动启用 `dsh` 控制菜单。幂等，不会重复添加。 |
| **`~/.npmrc`** | npm 配置(registry/镜像/超时) | 旧版部署脚本用；安装前会先备份为 `.npmrc.dsh.bak`，卸载可还原。 |

> **为什么放在 `~/.dsh` / `~/.dsh-mobile` 而不是手机存储**：① 删除方便（`rm -rf`）；② 与 DSH 本体一致，数据不散溢；③ 卸载脚本能统一清理。

---

## DSH 控制菜单（dsh-launcher）

安装完成后在交互式 Termux 会话输入 **`dsh`**（不带参数）或 `dsh-launcher` 打开：

```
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

未运行时底部显示 `状态：未运行`、`Token 有效期：已失效`；`剩余 N 天` 由本次启动写入
`~/.dsh/dsh-web.access` 的 `expires_at` 计算（向上取整，1~30 天；已过 30 天显示 `已过期`）。

### 各选项行为

| 输入 | 行为 |
|------|------|
| **1** | 未运行：按 `launcher.conf` 的 `HOST:PORT` 后台启动、保存 token、打印入口地址并打开浏览器；已在运行：不重复启动，显示当前地址与有效期（并尝试打开浏览器） |
| **2** | 关闭当前用户全部 `dsh web` 实例（含手动启动/前台的），清 pidfile/access，留在菜单 |
| **3** | 进入子页面显示 `当前端口：3080（监听 127.0.0.1）` 与运行状态；输入新端口并校验（1-65535、不同于当前、未被占用；回车取消）。运行中：先停止 → 写 `launcher.conf` → 用新端口启动并打开浏览器；未运行：只保存新端口，下次启动生效。校验失败不改任何东西 |
| **4** | 无确认、不显示地址：立即显示「Token 更新中...」→ 停止并用当前 `host/port` 重启 → 「Token 更新成功」→ 自动回到菜单。旧 token 立即失效，有效期重置为 30 天；已登录浏览器的 Cookie 不受影响 |
| **5** | 只读：`git ls-remote` 对比本地仓库 `~/dsh-termux` 与远端分支 commit，并读取远端 `dsh0.3/install.sh` 的 `DEFAULT_VERSION` 对比本机已装版本；只打印结果与升级命令，不自动改文件/服务 |
| **6** | 输入 `y` 确认后，用临时脚本卸载：停全部进程 → `npm uninstall -g @deepseek-ai/dsh` → 删 `dsh-termux`/`dsh-launcher`、`~/.dsh-termux`、`~/.dsh`（含工作区/会话/凭据/插件）→ 还原 `.npmrc.dsh.bak` → 清理 `.bashrc` 中本仓库写入的三行 → 退出 |
| **0** | 停全部 DSH 实例（含子进程，TERM→超时 KILL）、清运行态、退出菜单；不碰 Termux 本身和其它程序 |

### 子命令（脚本 / 安装器）

- `dsh-launcher start [--host H] [--port P] [--no-open]`：幂等启动，成功写 `~/.dsh/dsh-web.access` 并打印地址+有效期
- `dsh-launcher stop | status | url | token-update | check-update | kill-all`
- 前台直接跑：`dsh web --no-open`（`Ctrl-C` 停止）；非交互 shell（cron/ssh/脚本）请用 `dsh-termux` 或 `dsh-launcher`，`dsh` 函数只在交互式 bash 生效

### 局域网访问（命令行）

0.3 拒绝 `0.0.0.0`，只接受具体网卡 IP（`--host <wlan_ip>`）：

```sh
dsh-launcher start --host 192.168.1.23 --port 3080
```

其它设备用终端打印的带 token 地址（同一 Wi-Fi）打开。⚠ 同网段设备都能操作 DSH
（含读写文件/执行命令），只在可信网络使用；用完回到本机：菜单 2 关闭，再菜单 1 按 `launcher.conf` 的本机地址启动。

### 数据安全边界

安装器/升级只替换程序包与 `~/.dsh-termux` 启动器文件，不动 `~/.dsh` 里的会话、凭据、API Key、
工作区、profile 与已装插件；`cordis.patch.yml` 只补缺失的 fs-sandbox 且先备份；`launcher.conf`
只在不存在时生成，已有端口不覆盖；shim 遇到上游变化会报 `PATCH_CONFLICT` 并停止修改。
只有菜单 `6` 经 `y` 确认后才会删除 `~/.dsh`。

---

## 手机端 UI 适配

DSH 的 Web UI 默认只绑 `127.0.0.1`；0.3.0 可用 `dsh-launcher start --host <具体网卡IP>`
供局域网访问，并自动打印访问地址。手机窄屏下设置面板易出现布局问题（左栏过宽、文本竖排、
卡片被截半），仓库提供**本地可编辑**的适配方案（`mobile/`），三种注入方式：

| 方式 | 适用 | 操作 |
|------|------|------|
| **user.js** | Kiwi/Firefox + Tampermonkey | 安装 `mobile/dsh-setting-mobile.user.js`，页面自动注入 |
| **书签** | 任意浏览器 | 把 `mobile/bookmarklet.txt` 存成书签，打开后点一下 |
| **控制台** | 调试 | 浏览器控制台粘贴 `mobile/mobile.css` |

三份内容一致；改 `mobile/mobile.css` 即可调样式。注入默认匹配 `http://*:3080/*`。

---

## 卸载

最简单：`dsh` → 菜单选 `6 卸载` → 输入 `y`。会停掉全部 DSH 进程，并删除 DSH 本体、`dsh-termux`、
`dsh-launcher`、`~/.dsh-termux`、`~/.dsh`（含工作区/会话/凭据/插件），还原 `.npmrc` 备份并清理
`~/.bashrc` 中本仓库写入的行。⚠ 删除前请先导出 `~/.dsh/workspace` 里需要保留的文件。

想保留 `~/.dsh` 数据只卸程序，手动执行：

```sh
dsh-launcher kill-all
npm uninstall -g @deepseek-ai/dsh
rm -f "$PREFIX/bin/dsh-termux" "$PREFIX/bin/dsh-launcher"
rm -rf ~/.dsh-termux
sed -i '/dshrc\.sh/d;/# dsh-termux shell 集成/d' ~/.bashrc
```

旧版 `dsh-termux-deploy.sh uninstall` 仍保留给旧安装方式使用，与 `dsh0.3` 安装互不影响。

---

## 安全加固（可选）

脚本顶部预留 `APPROVED_SHA256`（位于 `bootstrap.sh`）与 `EXPECTED_SHA256`（位于主脚本）。
填上安装器的真实指纹后，分发时强校验，防篡改：

```sh
sha256sum dsh-termux-deploy.sh
```

---

## 开发 / 贡献

- **模块化**：每个功能一个函数（`doctor`/`ensure_tools`/`npm 安装`/`ensure_sharp_wasm`/`patch_*`/`install_launcher`/`setup_workspace`/`verify`/`serve`）。
- **配置区**：脚本顶部集中路径/端口/仓库地址，改这里调行为。
- **子命令**：底部 `case "$COMMAND"` 统一路由。

可直接 Fork 修改后 push。若改动 `dsh-termux-deploy.sh` / `bootstrap.sh`，请**在纯净 Termux 上实测 `install`** 并更新本 README 的「已知坑」表。

---

## 许可证

MIT

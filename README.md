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
- 包外启动器 `$PREFIX/bin/dsh-termux` + shell 函数 `dsh`（`--expose-internals`）。
- `[4/8]` 额外校验 `koffi.node`、`pty.node` 真的存在；`[8/8]` 真实启动 web 探活。
- **pnpm 为可选能力**：`[1/8]` 工具链就绪后检测，没有则 `pkg install -y pnpm`；装失败只警告、
  不中止主安装（`--skip-pkg` 时只提示）。DSH 本体运行不需要 pnpm，只有 `dsh plugin add/remove`
  装第三方插件才需要它（桌面版自带 pnpm，Termux 上没有，必须自己装）。
- **打开页面需要 token**：DSH 0.3+ 的 web 有访问鉴权，直接访问 `http://127.0.0.1:3080`
  会返回 **401**（不是故障）；启动后终端会打印一行 `dsh web: http://127.0.0.1:3080/?token=...`，
  复制整行到浏览器打开即可（用它换到登录 cookie 后，之后可直接访问根路径）。
- **token 每次启动都会变，但登录态能跨重启保留**：`?token=` 是每个进程随机生成的启动令牌
  （源码 `dsh-host-authentication-token` 的 `randomBytes`），不持久化；但它换来的签名 Cookie
  绑定了 `host:port`、有效期默认 30 天，签名密钥持久化在 `~/.dsh` 的凭据里。所以同一浏览器里
  用带 token 地址登录过一次之后，在同一个 `host:port`（如一直用 `http://127.0.0.1:3080/`）
  上直接打开裸地址可跨重启复用，桌面快捷方式/书签只需记裸地址即可；一旦换端口、换
  `localhost`/`127.0.0.1`/局域网 IP、清浏览器 Cookie、超过 30 天或主动退登，就需要重新用带
  token 的地址登录一次。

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

安装完成后启动（首次需用带 token 的地址，之后同一浏览器可直接开 3080）：

```sh
bash ~/dsh-termux/dshmenu.sh     # 选 1 本机启动（或前台执行 dsh web --no-open）
```
用终端打印的 `http://127.0.0.1:3080/?token=...` 首次打开，之后同一浏览器可直接用 `http://127.0.0.1:3080/`；首次进入在 **设置 → 模型** 配置 LLM API Key。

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
| `serve [--host <具体本机IP>] [--port]` | 启动 Web UI（0.3.0 拒绝 `0.0.0.0`；局域网用具体 `wlan` IP，或直接用菜单选项 3） |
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
| **`~/.dsh/dshmenu.sh`** | DSH 交互控制菜单脚本 | 让 `dsh`(无参数) 弹出：本机启动 / 自定义端口 / 局域网启动 / 停止 / 状态 / 卸载 的菜单。 |
| **`~/.dsh/dshrc.sh`** | shell 集成片段（定义 `dsh` 函数） | 让 `dsh` 无参数弹菜单、带参数走原生。由 install 自动 source 进 `~/.bashrc`。 |
| **`~/.bashrc` 追加的一行** | `source ~/.dsh/dshrc.sh` | 每次开 Termux 自动启用 dsh 控制菜单。幂等，不会重复添加。 |
| **`~/.npmrc`** | npm 配置(registry/镜像/超时) | 安装 DSH 时的网络配置，安装前会先备份为 `.npmrc.dsh.bak`，卸载可还原。 |

> **为什么放在 `~/.dsh` / `~/.dsh-mobile` 而不是手机存储**：① 删除方便（`rm -rf`）；② 与 DSH 本体一致，数据不散溢；③ 卸载脚本能统一清理。

---

## DSH 控制菜单（dshmenu）

安装后输入 **`dsh`**（不带参数）弹出交互式控制菜单（适配 DSH 0.3.0+）：

```
──────────────────────────────────────────
  DSH 控制菜单（适配 DSH 0.3.0+）
──────────────────────────────────────────
  1) 本机启动        127.0.0.1:3080
  2) 自定义端口启动  127.0.0.1:<端口>
  3) 局域网启动      --host <局域网 IP>
  4) 停止服务
  5) 查看状态
  6) 完全卸载
  0) 退出
──────────────────────────────────────────
```

### 各选项行为

| 输入 | 行为 |
|------|------|
| **1** | 后台常驻启动本机服务 `127.0.0.1:3080`（`--no-open`），探活就绪后自动打开浏览器；pidfile 记录，退出菜单后继续运行 |
| **2** | 输入端口（1-65535，回车默认 3080）后同选项 1 启动；端口非法会重问；Ctrl-C 返回 |
| **3** | 取局域网 IP → 风险确认（输入 `y`）→ 端口（默认 3080）→ 若有旧实例先确认停止 → `dsh web --host <局域网IP> --port <端口> --no-open`；服务常驻，本机和局域网都用 `http://<IP>:<端口>` 访问 |
| **4** | 停止当前 dsh 服务（按 pidfile / 进程命令行定位，只停该 PID，不误杀其它进程） |
| **5** | 查看运行状态：PID、监听地址/端口、访问地址、日志路径 |
| **6** | 完全卸载（输入 `y` 确认）：停服务，删本体、`dsh` 命令、`~/.dsh`、`~/.dsh-mobile`、`.bashrc` 引用，还原 `.npmrc` |
| **0** | 退出菜单（后台服务不受影响） |

### 局域网访问（选项 3）
dsh 0.2.1+ 拒绝 `0.0.0.0` 等通配监听地址，但允许绑定**具体本机网卡 IP**；0.3.0 的浏览器端也已自带 `randomUuid`。因此局域网不再需要 caddy 反向代理，也不再注入 / 修改 `client.js`：
- 直接 `dsh web --host <wlan_ip> --port 3080 --no-open`；绑定 IP 本身即可通过 Host 校验，无需 `--trusted-host`（若遇 Host/WebSocket 被拒，可手动加 `--trusted-host <ip>:<port>`）。
- 其它设备访问 `http://<wlan_ip>:3080`；本机浏览器也用该地址（服务只绑定 wlan 网卡 IP，不监听 `127.0.0.1`）。
- ⚠ 同一 Wi-Fi/局域网内设备均可访问 DSH（含读写文件、执行命令能力），仅建议在可信网络使用；用完在菜单选 4 停止。
- 切回本机模式：菜单选 4 停止后选 1 或 2。

### 卸载范围（选项 6）
完全卸载会清理：**DSH 本体、`dsh` 命令、`~/.dsh`(配置/会话/工作区/menu)、`~/.dsh-mobile`，并移除 `~/.bashrc` 里的 dsh 菜单引用**，并还原 `.npmrc.dsh.bak`。**npm 全局包（pnpm/node-gyp 等）保留**，不会误删环境工具。

> 启动命令 `dsh web` 由 install 自动启用（写入 `~/.bashrc`）。若手动 clone 使用，请先 `source ~/.dsh/dshrc.sh`。

---

## 手机端 UI 适配

DSH 的 Web UI 默认只绑 `127.0.0.1`；0.3.0 可用 `serve --host <具体网卡IP>`（或菜单选项 3）供手机/局域网访问，
并自动打印访问地址。手机窄屏下设置面板易出现布局问题（左栏过宽、文本竖排、
卡片被截半），仓库提供**本地可编辑**的适配方案（`mobile/`），三种注入方式：

| 方式 | 适用 | 操作 |
|------|------|------|
| **user.js** | Kiwi/Firefox + Tampermonkey | 安装 `mobile/dsh-setting-mobile.user.js`，页面自动注入 |
| **书签** | 任意浏览器 | 把 `mobile/bookmarklet.txt` 存成书签，打开后点一下 |
| **控制台** | 调试 | 浏览器控制台粘贴 `mobile/mobile.css` |

三份内容一致；改 `mobile/mobile.css` 即可调样式。注入默认匹配 `http://*:3080/*`。

---

## 卸载

卸载器就是部署脚本本身（`dsh-termux-deploy.sh`），执行 `uninstall` 子命令。按你脚本所在位置选一条：

```sh
# ① 脚本在本地仓库（clone 源码后）
bash ~/storage/dsh-src/dsh-termux-deploy.sh uninstall

# ② 没保留脚本，用 Gitee 重新下载一份来卸载
curl -fsSL https://gitee.com/Zyudgitee/Deepseek-harness-termux/raw/main/dsh-termux-deploy.sh -o ~/dsh-termux-deploy.sh \
  && bash ~/dsh-termux-deploy.sh uninstall

# ③ 已装 dshmenu 菜单：直接选「6 完全卸载」
dshmenu
```

`uninstall` 删除程序本体并还原 `.npmrc`，但 **保留 `~/.dsh`**（会话/凭据）。要彻底删干净，追加：`rm -rf ~/.dsh`。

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

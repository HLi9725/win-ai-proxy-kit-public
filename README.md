# win-ai-proxy-kit

[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11-0078D6)](#环境要求)
[![Shell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)](#环境要求)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

一套纯 **Windows PowerShell** 编写的 AI 代理环境自动化部署、分流规则生成、模式切换、体检与回滚工具包。

默认只为指定 AI 配置代理。普通应用保留原有网络。首次使用建议依次选择菜单 [2]、[3]。

## 环境要求

- Windows 10 / 11（PowerShell 5.1+）
- 可选：`winget`（用于自动安装 Firefox / Cursor / Node.js / Git）、`Node.js`（用于覆写 JS 语法校验与安装 Claude Code CLI）

---

## 目录结构

```text
win-ai-proxy-kit-public/
├── start.bat                      # 双击入口（启动中文交互菜单）
├── config.example.json            # 配置模板（仅含 RFC 5737 示例 IP 与占位符）
├── config.local.json              # 私有配置（复制模板后自建，已 .gitignore 忽略）
├── installers/                    # 可选：放置 FlClash 离线安装包
├── output/                        # 自动生成的 DPAPI 加密脚本与 Proxifier .ppx（已忽略）
├── templates/
│   ├── flclash-override.js.tpl    # FlClash 覆写脚本模板
│   ├── proxifier-profile.ppx.tpl  # Proxifier v4 规则模板（含防死循环）
│   └── claude-settings.json.tpl   # Claude Code ~/.claude/settings.json 模板
├── scripts/
│   ├── common.ps1                 # 公共函数、输入校验、WebRTC 解析
│   ├── state.ps1                  # DPAPI 状态快照、崩溃保护与冲突安全回滚
│   ├── menu.ps1                   # 交互式菜单（0-7）与非交互 Action 入口
│   ├── 01-install-apps.ps1        # 三级 FlClash 安装（SHA256 校验）+ 常用软件检测
│   ├── 02-flclash.ps1             # 渲染 FlClash 覆写脚本 + 浏览器 PAC + 订阅导入
│   ├── 03-mode-launchers.ps1      # 模式 1：独立代理启动器 + Claude CLI 作用域配置
│   ├── 03-mode-global-env.ps1     # 模式 2：Windows 全局用户环境变量（支持回滚）
│   ├── 03-mode-proxifier.ps1      # 模式 3：Proxifier 检测、官网引导与 .ppx 生成
│   ├── 04-firefox-privacy.ps1     # Firefox user.js 禁用 WebRTC
│   └── 05-doctor.ps1              # 只读环境体检
├── tests/
│   └── regression.ps1             # 隔离回归测试套件
└── LICENSE                        # MIT License
```

---

## 快速上手

1. **克隆仓库**
   ```powershell
   git clone https://github.com/HLi9725/win-ai-proxy-kit-public.git
   cd win-ai-proxy-kit-public
   ```
2. **按需准备私有配置**
   - **普通机场用户（推荐）**：可直接跳过此步，无需手动修改 JSON，双击 `start.bat` 选菜单 `[2]` 即可使用 `follow` / `AI专属出口` 模式。
   - **静态住宅 IP 用户（可选）**：将 `config.example.json` 复制为 `config.local.json`，启用 `residentialProxies` 并填入你的：
     - 静态住宅代理节点（服务器 IP、SOCKS5 端口、账号密码，并将对应 `"enabled"` 设为 `true`）
     - 可选：机场策略组候选名（`flclash.airportGroupCandidates`，留空也可自动识别）、内网绕过域名（`proxy.bypassDomains` / `proxy.winInetBypassExtra`）、订阅链接（`flclash.subscriptionUrls`）、GitHub 加速前缀（`flclash.githubMirror`）
3. **双击运行 `start.bat`**，按菜单提示操作即可：
   ```text
   [1] 环境初始化（装常用软件 + 配 Firefox 防泄露；已有 FlClash 自动跳过）
   [2] 生成 / 更新 FlClash 覆写脚本（首次配置 / 选出口模式 / 改 IP）
   [3] 切换方案 -> 模式 1：独立代理启动器（推荐，默认直连）
   [4] 切换方案 -> 模式 2：Windows 全局用户环境变量（高级，依赖常驻代理）
   [5] 切换方案 -> 模式 3：Proxifier 透明代理（引导下载 + 生成 .ppx）
   [6] 一键环境体检（查代理残留 / 进程直连 / 防泄露）
   [7] 一键回滚（按快照恢复，跳过冲突项）
   [0] 退出
   ```
4. **在 FlClash 中粘贴覆写脚本并重启代理（首次使用或升级时操作）**
   - 运行菜单 **`[2]`** 后：
     - **普通机场模式**（`follow` / `AI专属出口`）：自动生成无凭据脚本 `output\flclash-override.js` 并 **自动复制到剪贴板**。
     - **静态住宅 IP 模式**（`static`）：自动保存 DPAPI 加密副本 `output\flclash-override.js.dpapi`，在终端输入 `y` 确认后复制到剪贴板（粘贴后请及时清空剪贴板及历史记录）。
   - 打开 FlClash，按下面 3 步绑定覆写脚本：
     1. **工具 → 进阶配置 → 脚本**；
     2. 点击右上角 **「添加」**（或编辑已有脚本），`Ctrl+V` 粘贴并保存；
     3. 切到 **「配置」** 页，点当前订阅右侧菜单 → **更多 → 覆写**，勾选绑定刚保存的脚本。

   | ① 工具 → 进阶配置 → 脚本 | ② 右上角「添加」并粘贴保存 | ③ 配置 → 更多 → 覆写并绑定 |
   | :---: | :---: | :---: |
   | ![进阶配置进入脚本](docs/images/flclash-step1-advanced-script.png) | ![添加覆写脚本](docs/images/flclash-step2-add-script.png) | ![绑定覆写脚本](docs/images/flclash-step3-bind-override.png) |

   - 切到「代理」页：
     - 若选 `AI专属出口` 模式，在 `AI专属出口` 组自选稳定节点；
     - 若选 `static` 模式，在 `美国住宅出口` 组确认主力静态住宅 IP；
     - 若选 `follow` 模式，直接跟随当前机场策略组节点。

## 默认直连与旧版升级

1. 已部署用户保留 `config.local.json`，从菜单 `[2]` 重新生成并替换已绑定的旧脚本，避免叠加旧规则。仅更新代码不会改变运行中的配置。
2. 在 FlClash 选择规则模式，关闭它的系统代理和虚拟网卡。不要关闭单位要求使用的代理。若使用过 Proxifier，请停用旧规则，或通过 `[5]` 重新生成并导入。
3. 选择 `[3]`。工具按快照恢复它曾改动的用户级代理变量和系统例外，保留外部修改并提示冲突。找不到快照时不会清空已有变量。退出并重新打开 WorkBuddy、启动器和终端，避免旧进程继续传递代理变量。
4. 用 `[6]` 检查是否还存在指向 FlClash 的系统代理、全局变量或自动代理脚本。若有残留，核对来源后处理。关闭 FlClash，分别测试 WorkBuddy 登录、对话和资源加载。重新开启后，在 FlClash 连接页检查指定 AI 的目标域名和出口。普通 IP 检测网站默认直连，不能用于验证 AI 出口。

### 哪些请求会走代理

- 默认使用独立启动器。Grok Bot、Cursor、Claude Desktop 和 Antigravity 使用新生成的桌面入口。首次切换时应先退出已有实例。Claude CLI 可用配置后的 PowerShell 函数或 `%LOCALAPPDATA%\GrokBotLauncher\claude-proxy.cmd`，Codex CLI 可用同目录的 `codex-proxy.cmd`。
- 可选浏览器分流文件为 `output\ai-only.pac`。在支持独立自动代理配置的浏览器中单独加载该文件，勿将其设为 Windows 全局 PAC。仅列出的 AI 域名及子域名使用代理，其他域名直连。这个文件不会自动接管桌面客户端。
- [目标清单](templates/ai-targets.json) 是 FlClash、PAC 和 Proxifier 的规则来源。FlClash 只处理已送到其端口的流量。列入清单但没有专用启动器的软件需在应用内单独配置本地代理，或使用 `[5]`。通用 node.exe、Git、浏览器整进程、Google 和社交网站不在默认接管范围内。
- WorkBuddy 等国内客户端应使用原版入口。工具不会修改其他软件自带的代理设置。企业代理、TUN、旧版全局变量或第三方网络插件仍可能改变流量路径。

### 高级选项

- `flclash.ipMode` 控制 AI 出口。可选 `follow`、`subscription`（独立选点）、`static`（住宅节点）或 `auto`。出口与其他流量的兜底规则分别配置。
- 默认 `advancedRouting: false`，忽略旧文件中的 `fallbackPolicy` 与 `aiBrowsers`，兜底为 `MATCH,DIRECT`。显式启用 `flclash.advancedRouting` 后，可选 `direct`、`subscription`（继承订阅）、`reject`、`residential`（走 AI 组）及浏览器整进程规则。命令行 `-AiBrowsers` 也可单独指定。这些规则只有在流量进入 FlClash 后才生效。
- `[4]` 保留为高级全局模式，会写入用户代理变量和系统例外。它依赖本地代理服务，未列入例外的新域名可能在关停后不可用。需要随时关闭 FlClash 时使用 `[3]`。
- `[5]` 生成 Proxifier 配置。导入前请备份原配置。默认仅接管清单中的应用，排除国内客户端、局域网和通用运行时。
- `[7]` 依照本地快照恢复工具管理的配置。手动导入第三方软件的规则需在相应软件内恢复。

## 并发保护与故障恢复

若批次写入期间有外部修改，恢复时会跳过本批次尚未写入的目标，保留外部改动。已写入目标若出现未知内容，工具会保留冲突及恢复日志，请先核对原文件，避免直接删除 `batch.txn`。

- 共享同一 Windows 用户状态目录的工具副本使用同一把锁。菜单打开期间，另一个窗口直接运行脚本也会收到提示。退出菜单后可重新运行。
- 覆写脚本和 PAC、全局代理变量和系统例外、启动器相关文件、Firefox 各配置目录分别按批次处理。写入前核对快照，出错时尝试恢复本批次开始前的状态。进程中断时保留用户加密的 `batch.txn`，下一次写入或回滚前尝试恢复。软件安装、剪贴板和手动导入不参加批次恢复。
- 工具可以重建首次部署前不存在、后续被删除的指定输出和专用启动文件，包括桌面上的三个代理快捷方式及 `Antigravity-Clash.cmd`。用户文件、环境变量和注册表发生外部修改时会提示冲突。先备份当前内容，核对菜单 [7] 的恢复范围后再决定是否回滚。请保留损坏或冲突的快照供核查。
- [6] 以当前配置重新渲染并在内存中比对覆写和 PAC，安装了 Node.js 时额外检查语法。没有 Node.js 时，内容匹配后提示跳过语法检查，内容不符仍报错。临时选择不同于配置文件的出口或浏览器时，生成后的自动校验按当次选项执行，后续独立体检按配置文件执行。全量体检仅在检测到模式 1 专属启动文件时核对 Codex 启动器，空目录不算。菜单 [3] 的启动器专项校验仍要求该文件存在。校验过程中不会运行 CLI。
- 体检同时会只读检查 Windows 服务层代理（WinHTTP）是否存在本地代理残留；若企业 VPN（如 FortiClient）在关闭 FlClash 后断连或卡在 91%，可按体检提示以管理员身份运行 `netsh winhttp reset proxy` 清除。

## 运行回归测试

使用 Node.js 24.14 或兼容版本，在独立 PowerShell 进程中运行（全程使用临时目录与隔离适配器，不会修改你的真实环境变量、注册表或配置文件）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/regression.ps1
```

---

## 安全与隐私说明

- `config.local.json`、`output/` 与 `installers/*.exe|*.msi|*.zip` 均已在 `.gitignore` 中忽略，**请勿将真实账密提交到任何远程仓库**。
- `output\flclash-override.js.dpapi` 与 `%LOCALAPPDATA%\win-ai-proxy-kit\state\*.dat` 均使用 Windows 当前用户 DPAPI 加密，仅本机同一账户可解密。
- 从菜单 `[2]` 确认将覆写脚本复制到剪贴板后（其中含代理凭据），粘贴到 FlClash 并保存后请及时覆盖或清空剪贴板及历史记录。
- 本工具**仅包含自动化配置脚本**，不提供任何代理节点、订阅或第三方软件破解授权。请确保在合法合规前提下使用。

## License

[MIT](LICENSE)

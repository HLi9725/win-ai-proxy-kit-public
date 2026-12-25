# win-ai-proxy-kit

[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11-0078D6)](#环境要求)
[![Shell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)](#环境要求)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

一套纯 **Windows PowerShell** 编写的 AI 代理环境自动化部署、分流规则生成、模式切换、体检与回滚工具包。

## 解决什么问题？

现代 AI 桌面端与 CLI 工具（Claude Desktop / Claude Code、Cursor / Grok Build、Grok Bot、Antigravity、ChatGPT / Codex 等）的后端大多基于 **Node.js 24+ / Go / Rust / Python**，**默认忽略 Windows 系统代理（WinINET 注册表）**，导致“浏览器能走代理、AI 软件或子进程却直连失败/泄露真实 IP”。

在 **不开虚拟网卡（TUN）** 的前提下（避免与公司 Fortinet 等 SSL VPN 路由冲突），本项目提供 **3 种可自由切换、可按快照回滚** 的代理方案，**普通机场订阅开箱即用**（支持 `follow` 跟随当前节点或 `AI专属出口` 独立选点），并可选增强 **「高速中转 + 双静态住宅 IP 热备」** 的 FlClash 覆写脚本。

```mermaid
flowchart LR
    A["AI 桌面端 / CLI / Firefox"] --> B["FlClash 本地代理<br/>127.0.0.1:7890"]
    B -->|"AI / 专用浏览器 (开箱即用)"| M["AI专属出口 / 当前策略组<br/>自动识别策略组 / 节点 / Providers"]
    M --> E["目标服务<br/>Claude / OpenAI / Cursor / Grok / Meta"]
    B -->|"AI / 专用浏览器 (可选增强)"| C["第一跳高速中转<br/>自动识别基础策略组"]
    C --> D["美国住宅出口<br/>静态住宅 IP 主备 (SOCKS5)"]
    D --> E
    B -->|"Git / GitHub"| C
    B -->|"其他流量 (默认保留订阅规则)"| F["机场规则 / 国内直连"]
```

---

## 核心特性

- **零额外依赖**：纯 Windows PowerShell 5.1+ 模块 + `start.bat` 双击交互菜单，无需安装 Python 或其他运行环境。
- **FlClash 三级安装策略**（不写死版本号链接）：
  1. 优先使用 `installers\` 目录中的离线安装包（新电脑断网也能装）；
  2. 动态查询 `concord-net/FlClash` 的 GitHub Releases `latest` API（支持可选 `githubMirror` 加速与本地代理），下载至 `.part` 临时文件并校验 **SHA256 摘要**；
  3. 无法访问 GitHub 时自动打开官方 Releases 页面引导手动下载。
- **最新 FlClash 覆写规则生成**：
  - 自动识别任意机场策略组、独立节点与 `proxy-providers` 动态订阅，支持三种出口模式：`follow`（跟随当前机场节点）、`AI专属出口`（独立选点，推荐，自动过滤流量/到期提示节点）与可选的 `美国住宅出口`（静态住宅 IP `dialer-proxy` 链式热备）；
  - **国内外 AI 明确分流**：国外 AI（Codex/ChatGPT/OpenAI、Antigravity/Gemini/Google Cloud SDK、Cursor、Claude 全家桶、Grok/Grok Bot、Meta/Muse from Meta）走指定 AI 出口；国内 AI（WorkBuddy、CodeBuddy、DeepSeek、Kimi、豆包、通义、智谱、元宝、腾讯云 API 等）在 `NO_PROXY` 与 FlClash 顶部规则中双重直连放行；
  - 生成前通过 `node --check -` 标准输入校验语法，避免凭据出现在命令行参数或日志中；
  - 加密副本使用 **.NET 原生 DPAPI（`ProtectedData`，无 65K 长度限制）** 存于 `output\flclash-override.js.dpapi`。
- **三种代理模式自由切换、互斥清理**：可随时在独立启动器、全局用户环境变量、Proxifier 透明代理间切换。
- **Firefox 防 WebRTC 泄露**：自动扫描 `%APPDATA%\Mozilla\Firefox\Profiles\*`，幂等写入 `user_pref("media.peerconnection.enabled", false);`。
- **配置即自动校验（`05-doctor.ps1 -Scope ...`）**：每完成一项配置都会自动核验对应项目是否真正生效（无需用户手动敲命令测试）：
  - 菜单 `[1]` 完成后自动校验 FlClash / Node / Git / Claude CLI 与 Firefox WebRTC 防泄露；
  - 菜单 `[2]` 粘贴并重启 FlClash 后按回车即可自动校验覆写脚本、7890 端口、系统代理、出口 IP 与 AI 专用浏览器接管状态；
  - 菜单 `[3]` / `[4]` / `[5]` 完成后自动校验启动器 / 5 个 User 环境变量（含脱敏与互斥检查）/ `.ppx` XML 与防死循环首条规则；
  - 菜单 `[6]` 仍可随时执行全量只读体检。
- **DPAPI 快照与冲突保护回滚**：使用 `%LOCALAPPDATA%\win-ai-proxy-kit\state` 记录修改前/后快照与 `pending` 写入状态；回滚时自动跳过后续被用户手动修改的文件并保留快照，绝不盲目覆盖。
- **内置隔离回归测试**：`tests/regression.ps1` 使用临时目录和隔离的 Windows 适配器，不改动本机真实环境。

---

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
│   ├── 02-flclash.ps1             # 渲染 FlClash 覆写脚本 + ProxyOverride + 订阅导入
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
     - 期望出口 IP 列表（`expectedExitIps`，用于体检校验固定出口）
     - 可选：机场策略组候选名（`flclash.airportGroupCandidates`，留空也可自动识别）、内网绕过域名（`proxy.bypassDomains` / `proxy.winInetBypassExtra`）、订阅链接（`flclash.subscriptionUrls`）、GitHub 加速前缀（`flclash.githubMirror`）
3. **双击运行 `start.bat`**，按菜单提示操作即可：
   ```text
   [1] 环境初始化（装常用软件 + 配 Firefox 防泄露；已有 FlClash 自动跳过）
   [2] 生成 / 更新 FlClash 覆写脚本（首次配置 / 选出口模式 / 改 IP）
   [3] 切换方案 -> 模式 1：独立代理启动器（推荐，零全局污染）
   [4] 切换方案 -> 模式 2：Windows 全局用户环境变量（免启动器）
   [5] 切换方案 -> 模式 3：Proxifier 透明代理（引导下载 + 生成 .ppx）
   [6] 一键环境体检（查出口 IP / 进程直连 / 防泄露）
   [7] 一键回滚（按快照恢复，跳过冲突项）
   [0] 退出
   ```
4. **在 FlClash 中粘贴覆写脚本并重启代理（只需 10 秒，必做）**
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
   - 切到「仪表盘」确认：**出站模式「规则」+ 系统代理「开启」+ 虚拟网卡「关闭」**，点一次 **「暂停 → 启动」** 生效。
5. **启用代理模式并一键验收**
   - 在菜单中选择 **`[3]` / `[4]` / `[5]`** 启用对应代理模式（并彻底重启已打开的 AI 软件与终端）。
   - 运行菜单 **`[6]` 一键环境体检**，确认端口 `7890` 监听正常、出口 IP 符合预期且 `疑似直连公网 = 0 条`。

> **为什么 FlClash 脚本需要手动粘贴一次？** FlClash 的脚本绑定与启用状态存放在其私有的 `database.sqlite` 中（运行时会锁库且跨版本结构可能变化）。为避免直接改写数据库损坏应用配置，工具采用「自动生成 + 校验语法 + 复制到剪贴板 + 手动粘贴保存」的安全方式；其他配置（环境变量、启动器、内网绕过、Firefox 防泄露）均由工具自动完成。

---

## 已部署用户如何升级更新

> **无需修改旧配置**：如果你的电脑之前已经建过 `config.local.json`，直接保留即可——最新脚本会自动合并内置的国内 AI 根域名 + `*.子域名` 直连清单。

1. **拉取最新代码**
   ```powershell
   git pull
   ```
   （如果是下载 ZIP 使用的，重新下载解压覆盖即可，保留自己的 `config.local.json`。）
2. **双击运行 `start.bat`**
   - **更新 FlClash 规则与 Windows 系统代理例外**：选菜单 **`[2]`** 重新生成覆写脚本，粘贴到 FlClash 覆盖保存后，在仪表盘点一次 **「暂停 → 启动」**，并按回车完成自动校验。
   - **更新本机代理模式（二选一）**：
     - **推荐（关闭 FlClash 也能正常用 WorkBuddy 等国内软件）**：选菜单 **`[3]`（模式 1：独立代理启动器）**，工具会自动清理全局代理环境变量，做到零全局污染。
     - **继续使用模式 2（全局环境变量）**：选菜单 **`[4]`** 重新写入，以更新包含国内 AI 根域名与子域名的最新 `NO_PROXY`。
3. **重启软件生效**
   彻底退出并重开 **WorkBuddy** 及已打开的 AI 软件 / 终端，或随时运行菜单 **`[6]` 一键环境体检** 确认全部生效。

---

## 三种代理模式对比

| 模式 | 不用逐个点启动器？ | 兼容 Fortinet 等 SSL VPN？ | 关 FlClash 后影响命令行？ | 自动更新/自启后仍走代理？ | 成本与门槛 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **模式 1：独立代理启动器** | ❌ 需点 `(代理启动)` | ✅ 完美兼容 | ✅ 互不影响 | ⚠️ 需关自启/重启后重开 | 免费，零全局污染 |
| **模式 2：全局用户环境变量** | ✅ 直接点原版图标 | ✅ 完美兼容 | ❌ 需 FlClash 常驻 | ✅ 自动继承 | 免费，最省心 |
| **模式 3：Proxifier 透明代理** | ✅ 直接点原版图标 | ✅ 通常兼容 | ⚠️ 需停用规则/退出 | ✅ 底层劫持 | 约 \$39.95 买断（31 天试用），用户自行官网下载 |

> **说明**：传统浏览器（如 Firefox / Chrome / Edge）直接读取 Windows 系统代理，无论采用哪种模式，只要 FlClash 系统代理开启都会正常按规则分流。
>
> **国内 AI 统一直连与关闭 FlClash 行为**：`scripts/common.ps1` 内置了统一的国内 AI 域名清单（`workbuddy.cn`、`codebuddy.cn`、`deepseek.com`、`moonshot.cn`、`doubao.com`、`volces.com`、`bigmodel.cn`、`baidubce.com`、`aliyuncs.com`、`tencentcloudapi.com`，可通过 `proxy.bypassDomesticAi: false` 关闭），**老用户已有 `config.local.json` 也会自动合并**，并同时写入 **根域名 + `*.子域名`** 到 `NO_PROXY`、Windows `ProxyOverride`、Proxifier `.ppx` 与 FlClash 顶部 `DIRECT` 规则（已移除过宽的 `tencent.com` / `myqcloud.com`）。
>
> | 应用 / 服务 | FlClash 开启 | FlClash 关闭时 |
> | :--- | :---: | :---: |
> | WorkBuddy / CodeBuddy / DeepSeek / Kimi / 豆包 / 元宝 | 直连 | 正常使用 |
> | 国内办公软件 | 保持原有网络 | 正常使用 |
> | Claude / Codex / Grok / Antigravity | 指定代理 | 依赖代理的功能不可用 |
>
> **模式推荐**：普通用户首选 **模式 1（独立启动器，⭐⭐⭐⭐⭐，零全局污染）**；需要进程级透明接管选 **模式 3（Proxifier，⭐⭐⭐⭐，需注意其 `node.exe` 规则）**；**模式 2（全局环境变量，⭐⭐）** 需保持 FlClash 常驻，否则不在 `NO_PROXY` 中的软件会报 `ECONNREFUSED 127.0.0.1:7890`（体检 `[6]` 会自动告警关闭代理后的残留设置）。

---

## `flclash.ipMode`（三种开箱可用出口模式）与 `fallbackPolicy` 策略

在菜单 **`[2]` 生成 / 更新 FlClash 覆写脚本** 时，可交互选择 **出口模式** 与 **AI 专用浏览器**：
- **出口模式（`flclash.ipMode`）**：
  - **`[1] 跟随当前机场节点`**（`ipMode: "follow"`）：不注入 SOCKS5 节点、不新建额外策略组，AI 与已选专用浏览器直接跟随 FlClash 当前策略组所选节点，无需额外配置。
  - **`[2] AI 独立选择节点（推荐）`**（`ipMode: "subscription"`）：适合只有普通机场订阅或单跳 VPS 的用户——不注入 SOCKS5 节点，自动创建 **`AI专属出口`** 策略组（自动过滤剩余流量/到期提示等非节点条目，支持 `proxy-providers` 动态订阅），无需填写 `residentialProxies` 账密，`expectedExitIps` 可留空 `[]`。
  - **`[3] 静态住宅 IP`**（`ipMode: "static"`）：注入链式 SOCKS5 节点（`dialer-proxy`），创建 **`美国住宅出口`** 策略组实现主备热备；输出文件使用当前用户 DPAPI 加密保存，并自动拦截占位 IP/账号及非法端口。
  - 默认 **`auto`**：仅当存在 `config.local.json` 且含已启用、非占位的有效 `residentialProxies` 时使用 `static`，否则自动使用 `subscription`。公开仓库 `config.example.json` 默认禁用示例住宅节点，复制即用不会误入静态模式。
- **AI 专用浏览器（`flclash.aiBrowsers`，支持多选）**：
  - 可在菜单 `[2]` 交互选择或配置为 `["firefox"]`（默认）、`["chrome"]`、`["edge"]`、`["ie"]`、多选组合（如 `["firefox", "chrome"]`），或 `[]` / `none`（不指定专用浏览器）。
  - **无需按浏览器版本适配**：FlClash 匹配的是固定进程名（`firefox.exe` / `chrome.exe` / `msedge.exe` / `iexplore.exe`），浏览器自动升级后依然生效。
  - 选中的浏览器 **全流量** 走指定 AI 出口（不漏第三方登录/风控/支付子域名）；未选中的浏览器保留机场原有规则，日常国内外分流互不干扰。
  - **WebRTC 防泄露**：Firefox 由初始化 `[1]` 自动写入 `user.js` 禁用 WebRTC；若选用 Chrome / Edge 作为 AI 专用浏览器，建议安装 WebRTC Control 等扩展进一步防泄露。

**机场策略组自动识别**：脚本优先匹配 `airportGroupCandidates`；未命中时自动选择订阅中的首个 `select` 策略组（或首个策略组）；若订阅没有任何 `proxy-groups`、只有独立节点或 `proxy-providers`，会自动创建 `默认代理` 策略组，并清理已有策略组中对 `美国住宅出口` / `AI专属出口` 的循环引用。体检脚本（`05-doctor.ps1`）会区分「动态出口 IP（未限定固定 IP）」与「静态固定出口 IP」。

在 `config.local.json` 的 `flclash.fallbackPolicy` 中可选：

| 取值 | 行为 | 适用场景 |
| :--- | :--- | :--- |
| `subscription`（**默认**） | 优先走 AI 规则，其余保留机场订阅原有具体规则和兜底规则（若原订阅无 `MATCH` 则兜底到基础策略组，不消耗住宅 IP） | **推荐**，Chrome / Edge / Firefox 均能正常刷普通外网且国内直连，同时 AI 流量仍走指定 AI 出口 |
| `direct` | 仅白名单内的 AI / 专用浏览器 / GitHub 走代理，其余全部 `MATCH,DIRECT` 直连 | 极简白名单模式，避免杂流量走代理或污染住宅 IP（未选作专用的浏览器将无法访问白名单外的外网） |
| `residential` | 保留订阅具体规则（不含兜底），其余未匹配流量兜底到当前 AI 出口组 | 强兜底 AI / 住宅出口（可能增加流量消耗与延迟） |
| `reject` | 保留订阅具体规则（不含兜底），其余未匹配流量 `MATCH,REJECT` | 严格防泄露测试环境 |

---

## 运行回归测试

在独立 PowerShell 进程中运行（全程使用临时目录与隔离适配器，不会修改你的真实环境变量、注册表或配置文件）：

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

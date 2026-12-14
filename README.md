<p align="center">
  <a href="./docs/assets/hero.png"><img src="./docs/assets/hero.png" width="960" alt="BatteryHarbor 主窗口与深色菜单栏面板"></a>
</p>

<h1 align="center">BatteryHarbor</h1>

<p align="center"><strong>Every battery, one harbor.</strong><br>
在 Mac 菜单栏查看键鼠、AirPods、iPhone、iPad 和 Apple Watch 的电量，也能调节外接显示器的亮度与音量。</p>

<p align="center"><sub><a href="README.en.md">English</a> · 简体中文</sub></p>

<p align="center">
  <a href="https://github.com/caigg188/batteryharbor/actions/workflows/macos-ci.yml"><img src="https://github.com/caigg188/batteryharbor/actions/workflows/macos-ci.yml/badge.svg" alt="macOS CI"></a>
  <a href="https://github.com/caigg188/batteryharbor"><img src="https://img.shields.io/badge/GitHub-batteryharbor-181717?logo=github" alt="GitHub"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="https://github.com/caigg188/batteryharbor/releases"><img src="https://img.shields.io/github/v/release/caigg188/batteryharbor?label=release&color=yellow" alt="release"></a>
  <a href="docs/COMPATIBILITY.md"><img src="https://img.shields.io/badge/compatibility-matrix-blue" alt="兼容性"></a>
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT">
  <img src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-lightgrey" alt="universal">
</p>

> **0.9.5** 为已连接的蓝牙耳机补读 macOS 配件电量，倍思 Bowie MC2 已通过真机复测。菜单栏图标新增低电量提示，macOS 26 及以上的主窗口、设置和菜单栏面板采用原生液态玻璃，并改善了壁纸上的文字对比度。

三条硬约束，写进代码也写进 review：

- **只读**：只发查询帧，不写设备、不改 DPI、灯效或固件。
- **本地**：无账号、无遥测、无后台服务，设备状态不出这台 Mac；自动更新只请求公开的更新清单，可在设置中关闭。
- **诚实**：读不到就显示未知，不把「没读到」写成「未充电」；代码支持也不写成实测可用。

## 一眼看全

<p align="center">
  <a href="./docs/assets/overview.png"><img src="./docs/assets/overview.png" width="820" alt="设备概览中的电量尺、显示器、键鼠和 Apple 设备"></a>
</p>

在概览中可以同时看到显示器控制、键鼠电量和 Apple 设备。顶部色条为每台电池设备留一格，无当前读数的格子呈灰色。悬停可查看设备详情。

[观看 12 秒界面导览](./docs/assets/demo.gif)

## 目录

[能做什么](#能做什么) · [菜单栏面板](#菜单栏面板) · [系统通知与电量预估](#系统通知与电量预估) · [性能与资源占用](#性能与资源占用) · [主题与外观](#主题与外观) · [安装](#安装) · [权限](#权限) · [兼容与实测](docs/COMPATIBILITY.md) · [支持的协议](#兼容的接收器协议) · [命令行](#命令行) · [已知限制](#已知限制) · [开发](#开发) · [参与贡献](#参与贡献)

三条捷径：

- 只想知道「我的设备行不行」→ [兼容性与真机实测](docs/COMPATIBILITY.md)，按 VID:PID 或型号查，包括已知盲区。
- 只想知道「装完能不能跑」→ [安装](#安装) 与 [已知限制](#已知限制)。
- 已经装了、想让它认你的设备 → [提一份真机测试](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml)，不需要写代码。

## 能做什么

**电量**

- **2.4G 外设**：枚举 USB HID 接收器，按 VID/PID、接口号、Usage Page 与报告描述符匹配协议，只发只读查询。
- **蓝牙外设与耳机**：蓝牙配件可通过 BLE Battery Service（`0x180F / 0x2A19`）报告电量。部分经典蓝牙键鼠可通过标准 HID 电量字段读取。已连接的耳机缺少常规读数时，可从 macOS 配件电量读取一个百分比。AirPods 和支持的 Beats 耳机结合 macOS 读数与已配对设备的邻近广播，显示左耳、右耳和充电盒电量及充电状态。广播读数在 15 分钟内视为当前值，之后最多保留 7 天并标注「上次读数」。
- **iPhone、iPad 与 Apple Watch**：本机已知的 iPhone 和 iPad 可在附近通过蓝牙读取电量。应用内置的 libimobiledevice 可通过 USB 或已配对的 Wi-Fi 连接读取电量与充电状态。Apple Watch 通过配对的 iPhone 读取，设备行会标明来源。两条路径自动启用。首次 USB 连接时在设备上确认「信任」。失联后的读数最多保留 24 小时。
- **剩余续航预估** — 蓝牙和 2.4G 外设共用同一套续航估算。支持的设备优先显示硬件报告的时间。新连接的常见外设先显示同类参考范围，再用本机实际放电记录校准。菜单栏、设备列表和卡片同步显示结果。
- **系统电量映射**：每台 2.4G 设备行尾一枚状态徽标，右键菜单切换，把读数发布到 macOS 配件电源列表。
- **低电量自动提醒**：设备低于充电提醒阈值时通过 macOS 通知中心发送本地通知；可在「通用设置 → 系统通知」开关、查看权限并发送测试通知。同一设备默认每 24 小时最多提醒一次。
- **未识别也能报**：无协议实现的接收器显示占位行；可用 [`--receiver-support`](#usb-接收器支持报告) 生成单个 USB 接收器的元数据报告，核对后随 issue 提交。
- **刷新策略**：30 分钟 / 1 小时 / 2 小时 / 3 小时，支持单设备、单分组（显示器 / 2.4G / 蓝牙）与全部刷新；2.4G 查询失败按 60→120 秒退避重试。应用每轮安排最多 2 秒的查询等待，未完成的 Logitech 探测下轮继续；已进入驱动的同步调用不保证在此限时内返回。
- **设备管理**：右键重命名或删除；在线删除后可重新扫描，离线删除后等真正重连才恢复。
- **应用内自动更新**：启动后 30 秒和每 24 小时在后台检查；菜单栏图标小绿点、侧栏「通用设置」小绿点和菜单栏面板底部虚线升级圆环同时提示。点击圆环即可下载，进度显示在同一条面板底栏，下载完成自动安装并重启；也可在「通用设置 → 软件更新」手动检查。

**显示器**

- **DDC/CI 控制**：`IOAVService` 读写 VCP `0x10` 亮度与 `0x62` 音量，写入后回读确认。
- **读不到时会说清原因**：显示器控制不可用时区分「仅 Apple Silicon」「系统未提供 DDC 通道」「没有匹配到唯一端口」，而不是笼统显示不可用。
- **对不标准的回包宽容**：显示器回包常见填充、截断、换校验和基准；这些按分级接受并标记，数值不猜、越界不夹取（校验和坏了要连读两次一致才采信）。
- **媒体键转发**：每台显示器独立映射亮度 / 音量 / 静音键，支持内建屏幕亮度同步。

<p align="center">
  <a href="./docs/assets/peripherals-and-display.png"><img src="./docs/assets/peripherals-and-display.png" width="820" alt="罗技和 ROG 键鼠电量，以及 ROG Swift OLED 显示器的亮度与音量控制"></a>
</p>

**界面**

- **菜单栏面板**：浅色与深色桌面均有对应的玻璃底色和文字颜色。顶部汇总在线设备与电量提醒，下方按组展示设备和显示器控制。
- **AirPods 布局**：菜单栏和主窗口列表将左耳、右耳与充电盒并排放在行尾，每列先显示百分比，再显示部件图标、简称和电量条。卡片将两只耳机并排放在第一行，充电盒独占第二行。AirPods 与 AirPods Pro 使用各自的图标，AirPods Max 显示单个电量。
- **侧栏分组**：按连接方式或设备类型分组，只显示非空分组并按数量排序。
- **概览首屏**：全宽设备电量尺，悬停分段查看设备名称、电量与类目。
- **主题与布局**：四套主题色 + 8 个策展色 + 系统取色器，右侧整窗实时预览；跟随系统 / 浅色 / 深色三种外观模式；一行一台或一台一张卡片；即时生效。
- **应用内壁纸**：四款内置成片（晨雾 · 珍珠丝缎 / 深海 · 青玻璃 / 沙丘 · 雾中沙脊 / 极夜 · 极光雪原，统一调色与胶片颗粒），或自己的 JPG / PNG / HEIC，可调模糊与暗度；侧栏、页头文字与卡片覆盖度会按壁纸实际明暗自动适配。
- **登录时启动**：默认开启，可在「通用设置 → 刷新与启动」关闭；系统要求批准时行内直接跳转登录项设置。
- **两种页面风格**：外观页可在「预览优先」（顶部一扇实时预览窗）与「精简」（一行一项）之间切换，选择会记住。
- **原生菜单与快捷键**：完整的主菜单（关于 / 设置 ⌘, / 服务 / 隐藏 / 退出 ⌘Q）、编辑菜单让重命名输入框的 ⌘X / ⌘C / ⌘V / ⌘A 照常工作、窗口菜单（⌘W / ⌘M）；状态栏图标左键开面板、右键出菜单。
- **无障碍**：跟随系统「减少动态效果」「减少透明度」「增强对比度」；开启增强对比度时白字与主题色的对比自动提到 7:1。
- **本地优先**：无账号、无遥测、无后台服务，设备状态不出这台 Mac；自动更新只请求公开的更新清单，可在设置中关闭。

<p align="center">
  <a href="./docs/assets/apple-devices.png"><img src="./docs/assets/apple-devices.png" width="820" alt="AirPods 4 和 AirPods Pro 3 的左右耳与盒电量，在卡片和列表中的排布"></a>
</p>

[完整设备列表](./docs/assets/apple-device-list.png) · [完整卡片视图](./docs/assets/main-window-cards.png)

## 菜单栏面板

<p align="center">
  <a href="./docs/assets/menu-battery-status.png"><img src="./docs/assets/menu-battery-status.png" width="820" alt="浅色和深色菜单栏面板，以及立即充电、电量关注和电量健康三种状态"></a>
</p>

[浅色面板原图](./docs/assets/status-panel.png) · [深色面板原图](./docs/assets/status-panel-dark.png)

顶部左侧显示「在线 / 总数」。右侧只统计有当前电量读数的在线设备，AirPods 按最低部件电量计为一台。低于 20% 时用红色显示需立即充电的台数。没有红色提醒时，橙色显示 20%–39% 的台数。当前读数均达到 40% 时显示绿色「电量健康」，没有有效读数时留空。

设备行显示更新时间，显示器行内嵌亮度与音量滑块。设备行不响应点击，只有「打开主界面」进入主窗口。

## 系统通知与电量预估

**低电量自动提醒**：设备低于「充电提醒阈值」时，BatteryHarbor 通过 macOS 通知中心发送本地通知。开关在「通用设置 → 系统通知」，首次开启时请求权限，也可以发送测试通知。只提醒在线、有当前读数且未充电的设备；同一设备默认每 24 小时最多一次。应用退出后不会继续监测，通知还会受系统通知设置与专注模式影响。

<p align="center">
  <a href="./docs/assets/settings-notifications.png"><img src="./docs/assets/settings-notifications.png" width="720" alt="通用设置中的低电量通知、提醒阈值与权限"></a>
</p>

**剩余续航预估** — 遥控器首次可以显示「6–21 周」这样的同类参考范围。读数足以估算耗电速度后，直接显示预计剩余连接时长，如「27 d」或「18 h」。悬停可查看来源和简短的观测说明。左右耳独立学习，充电盒单独显示电量。离线或充电时收起相应估算。本机仅保留近 30 天的放电摘要。[算法、数据来源与验证](docs/analysis/peripheral-runtime-estimate.md)

## 性能与资源占用

HARBOR WATCH 小条和电量条内的充电柔光由 Core Animation 合成。窗口隐藏、最小化或被完全遮挡时暂停，开启「减少动态效果」时使用静态显示。

本机 release 实测（Apple M4，macOS 27.2.1）：

- 菜单栏常驻、无主窗口：CPU 约 0.1–0.3%，常驻内存约 70 MB
- 主窗口可见、空闲：CPU 约 0.3%
- 主窗口最小化：CPU 约 1.3%

可用 [scripts/perf_window_cpu.sh](scripts/perf_window_cpu.sh) 在本机复测；实际数值会随 Mac、窗口尺寸和设备数量变化。

## 主题与外观

「外观与主题 → 界面材质」默认跟随系统，也可以选「实色」。macOS 26 及以上的菜单栏面板、主窗口侧栏和顶部操作使用原生液态玻璃。玻璃程度可在 macOS 26.1 及以上的「系统设置 → 外观」调整。macOS 14 和 15 自动使用经典材质，开启「减少透明度」时使用实色。

<p align="center">
  <a href="./docs/assets/themes.png"><img src="./docs/assets/themes.png" width="880" alt="四套主题下的 Apple 设备卡片"></a>
</p>

主题色用于设备图标、滑块、开关和选中项。所有当前电量数字和进度条共用五档纯色，0%–19% 为红色，20%–39% 为橙色，40%–59% 为黄色，60%–79% 与 80%–100% 分别使用两档饱和绿。浅色、深色和增强对比度外观各有对应色值，数字和进度条均无描边。充电时，小闪电旁的电量条会从左向右扫过一道柔光。

<p align="center">
  <a href="./docs/assets/charging-pulse.gif"><img src="./docs/assets/charging-pulse.gif" width="376" alt="充电中的 G915 X LIGHTSPEED，柔光沿电量条从左向右移动"></a>
</p>

<p align="center">
  <a href="./docs/assets/appearance.png"><img src="./docs/assets/appearance.png" width="720" alt="外观设置中的主题、强调色与实时预览"></a>
</p>

四款内置壁纸是成片而非渐变：统一调过黑位、高光滚降与胶片颗粒，浅色两款配浅色界面、深色两款配深色界面，侧栏与文字按壁纸实际明暗自动适配。

<p align="center">
  <a href="./docs/assets/wallpapers.png"><img src="./docs/assets/wallpapers.png" width="880" alt="同一设备列表在晨雾、沙丘、深海和极夜壁纸上的外观"></a>
</p>

## 安装

### 用 DMG

从 [Releases](https://github.com/caigg188/batteryharbor/releases) 下载 `BatteryHarbor-0.9.5.dmg`，拖进 Applications。正式版用**固定自签名证书签名，未公证**。首次打开时可按[下节的步骤](#打不开提示无法验证开发者怎么办)允许本次启动。签名身份固定，升级可保留输入监控授权。

> 不想用预编译二进制，或者 Releases 里还没有你要的版本 → [从源码构建](#从源码构建)，只多两三分钟。

### 用 Homebrew

```sh
brew tap caigg188/batteryharbor https://github.com/caigg188/batteryharbor
brew install --cask batteryharbor
```

cask 就在本仓库的 `Casks/batteryharbor.rb`，所以不需要单独的 tap 仓库。升级、卸载（含 `--zap`）和提交到 Homebrew 上游的条件见 [docs/HOMEBREW.md](docs/HOMEBREW.md)。

### 打不开、提示「无法验证开发者」怎么办

正式版没有经过 Apple 公证，macOS 会拦第一次。三条路，任选一条。

**图形界面**

1. 双击 BatteryHarbor，弹窗点「完成」；
2. 打开 **系统设置 → 隐私与安全性**，往下滚到「安全性」；
3. 看到「已阻止使用 BatteryHarbor」时点 **仍要打开**，输入密码；
4. 再双击一次，弹窗里点 **打开**。

**命令行**（更快）

```sh
# 先把 app 拖进 /Applications，再执行
xattr -dr com.apple.quarantine /Applications/BatteryHarbor.app
open /Applications/BatteryHarbor.app
```

下载的 DMG 带的隔离标记会跟着 app 一起复制过去，删掉它系统就不再拦。**只对你自己下载、确认过来源的包这么做**——这一步等于跳过系统的恶意软件检查。

**Homebrew**

```sh
brew install --cask --no-quarantine batteryharbor
```

### 权限只能点一次，命令行给不了

输入监控、蓝牙这类授权，macOS 不允许任何程序（包括命令行）替用户勾选，只能在系统设置里点一次。命令行能做的是查看和重置：

```sh
/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor --diagnose-permissions   # 0 已授予 / 1 被拒 / 2 未确定
/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor --reset-input-monitoring  # 只删本应用自己的那条记录
```

官方发布的包用固定证书签名，升级不会丢授权。如果你装的是从源码构建的临时签名版本，那每次构建签名都会变，系统按签名认人——换成证书签名即可，见 [docs/SIGNING.md](docs/SIGNING.md)。

### 从源码构建

应用声明的最低运行系统是 **macOS 14**。从源码构建需要 **Xcode 26+（macOS 26 SDK 或更新）** 及其支持的 macOS。原生液态玻璃 API 通过运行版本检查启用，旧系统使用 `NSVisualEffectView` 和 SwiftUI Material。

发布候选是 **universal 二进制**（`arm64` + `x86_64`，两个切片的最低系统都是 14.0）：

| | Apple Silicon | Intel (`x86_64`) |
|---|---|---|
| 2.4G / 蓝牙电量、菜单栏、主题壁纸 | ✅ | ✅ |
| 显示器 DDC 控制 | ✅ | ❌ 仅 Apple Silicon |

DDC 走高版本才有的 `IOAVService` 私有 SPI 和 Apple Silicon 的显示栈；Intel 上应用照常运行，显示器页会明确说明「仅支持 Apple Silicon」，而不是笼统地显示不可用。

CI 在三个 runner 上跑：`macos-26`（arm64 主构建）、`macos-15`（最老的托管系统，跑启动与快照，覆盖材质回退）、`macos-26-intel`（x86_64 真机测试）。macOS 14 没有托管 runner，只能靠部署目标检查、弱链接静态门禁和真机清单验证——这不等于已在 macOS 14 上实测。

```sh
git clone https://github.com/caigg188/batteryharbor.git
cd batteryharbor
swift test
./build.sh
open build.noindex/BatteryHarbor.app
```

装到 `/Applications`：

```sh
ditto --noextattr --norsrc build.noindex/BatteryHarbor.app /Applications/BatteryHarbor.app
xattr -cr /Applications/BatteryHarbor.app
```

### 构建发布候选 DMG

发布候选仅供验证，**不是上方已发布的正式版**。

```sh
CODE_SIGN_IDENTITY=- RELEASE=1 ./package-swift.sh release
```

校验完成后，脚本才在 `release` 下原子新增候选目录，内含同名 DMG 和 `SHA256SUMS`，不会覆盖同名目录或既有发布包。可用 `RELEASE_OUTPUT_DIR` 指定绝对输出路径。候选默认用临时签名；设置 `RELEASE_SIGN_IDENTITY` 时改用本机钥匙串里的自签名证书（正式发布就是这么签的）。两种模式都不做公证、不创建 tag 或 GitHub Release，也不接触 Apple 凭据。

[macOS Release Candidate](<.github/workflows/release-candidate.yml>) 工作流只在 `main` 手动运行，只保存带 commit SHA 的临时 Actions artifact。正式分发须单独审批，包括 Developer ID 签名（启用 Hardened Runtime）、公证、装订（staple）、按最终字节重算校验和及正式发布。操作与验证细节见[发布候选指南](<docs/RELEASE-CANDIDATE.md>)，正式发布、更新清单、Homebrew 与 GitHub Release 的完整流程见 [docs/RELEASE.md](docs/RELEASE.md)。

## 第一次启动

1. 应用驻留菜单栏，首次启动会打开概览；关闭主窗口后，可点菜单栏图标打开面板。没有当前电量时显示「暂无电量读数」，缓存和显示器不计入平均电量。
2. **按需授权**：已识别的 2.4G 接收器和经典蓝牙 HID 电量读取需要「输入监控」。低功耗蓝牙电量读取单独使用「蓝牙」权限。「辅助功能」仅用于已启用的显示器媒体键转发；手动调亮度或音量不需要它。可在「通用设置 → 权限」查看状态。
3. 想让 2.4G 电量出现在系统电池菜单，打开设备的 **映射** 开关。菜单栏选了「仅在线」时，可临时查看隐藏记录，关闭面板后恢复原筛选。
4. 显示器要在 OSD 菜单启用 **DDC/CI**，优先直连 HDMI / DisplayPort / USB-C。亮度和音量各自确认读数，只有对应控件可用时才显示滑块数值。
5. 要用媒体键，打开显示器的 **媒体键与亮度同步**，再点「授权快捷键…」授予辅助功能权限。

也可用诊断命令查看权限状态（不会请求授权）：

```sh
/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor --diagnose-permissions
# inputMonitoringAccess: 0 = 已授予，1 = 拒绝，2 = 未确定
# adHocSigned: 当前构建是否为临时签名
```

## 权限

| 权限 | 何时需要 | 用途 |
| --- | --- | --- |
| 输入监控 | 读取 2.4G 接收器或经典蓝牙 HID 电量 | 查询接收器或读取标准 HID 电量字段 |
| 辅助功能 / 设备控制 | 显示器媒体键映射 | 安装 `CGEvent` 监听并转发亮度 / 音量 / 静音 |
| 蓝牙 | 扫描 BLE 电量 | 读取 Battery Service |
| 通知 | 开启「低电量通知」时 | 通过 macOS 通知中心提醒低于阈值的在线设备 |
| 登录项 | 打开「登录时启动」 | `SMAppService` 注册 |

> 系统把「输入监控」记录绑在**索取授权的那份代码签名**上。官方发布包用固定证书签名，升级不受影响；但**临时签名**的构建（CI、以及没有证书时的 `./build.sh`）每次重新构建签名都会变：系统设置里的开关还是打开的，应用却依然被拒绝。这时在「通用设置 → 权限 → 输入监控」点「**重置并重新授权…**」，或运行 `BatteryHarbor --reset-input-monitoring`——它只删除本应用自己的那条记录，再重新授权一次即可。`./build.sh` 在本机存在 Apple Development 证书时会优先用它签名，就是为了让这份授权跨构建保留。通知授权也按 App 身份记录，固定证书同样能避免升级后重新允许。

## 真机测试

**14 组实测、11 台设备**，包括设备型号、适用的 VID:PID、测试条件和读数。[兼容性与真机实测](docs/COMPATIBILITY.md)

实测设备包括 Logitech PRO X Wireless / G304 / MX Master 3S、ATK A9 Pro、VGN S99、Keychron K3 Max、PMO80、MCHOSE K87 V3、小米蓝牙语音遥控器、倍思 Bowie MC2，以及 VX2457-2K-PRO 显示器（DDC 亮度与音量）。

**没列出的型号都没有实机验证**——代码支持不等于能用。你的设备不在里面也没关系：[提一份实测](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml)，10 分钟，不需要写代码；读不到的结果同样有用，它能让下一个人不用再试一遍。

## 兼容的接收器协议

**「支持」指代码里有对应解码器，不等于真机验证过**；真机结果见 [兼容性与真机实测](docs/COMPATIBILITY.md)。

| 协议组 | 支持的设备 |
| --- | --- |
| Logitech HID++ 2.0 | LIGHTSPEED / Unifying / Bolt；PRO X Wireless、G304、G502、MX Keys、MX Master 等 |
| Compx | ATK / VXE、Pulsar、VGN Dragonfly、Teevolution、Corsair SABRE v2 PRO、Hitscan Hyperlight |
| Evision 平台 | VGN S99、ATK V75X，及共用 `0x320F` 的 CIDOO / IQUNIX / Ajazz / EPOMAKER |
| Razer HyperSpeed | 黑寡妇 V3/V4、噬魂金蝎 V2 Pro、毒蝰 V2/V3/V4、蝰蛇 V3/V4、巴塞利斯 V3、眼镜蛇 Pro / HyperSpeed |
| SteelSeries | Aerox 3 / 5 / 9 Wireless、Prime 系列 |
| Keychron | Link dongle（K3 Max 实测仅状态，无电量）、Ultra-Link 8K |
| PMO / WOBKEY | PMO80（`36b0:3002`，PMO HUB `0xAA/0x10/0x30/0x11`） |
| AULA | F75 键盘、SC580 鼠标 |
| MCHOSE | K87 V3、L7 / M7、A7 V2 Ultra、A5 Pro Max |
| ASUS ROG | Azoth 系列、Falcata、Strix Scope II 96、Harpe II Ace / Extreme |
| Glorious 系 | Model O Wireless、LAMZU Maya X 8K、WLmouse Beast X |
| YJX / XUNSHE | 迅声系鼠标 |
| Endgame Gear | XM2w / OP1W 无线接收器 |
| VAXEE / ZYGEN | 无线系列（含 4K 接收器） |
| Nordic | VID `0x1915` 通用 2.4G 接收器 |
| 标准 HID 电量 | 报告描述符明确声明单字节 Feature 电量字段的接收器；已回放验证，尚无真机覆盖 |

匹配依据与逐型号细节见 [docs/PROTOCOL-REFERENCE.md](docs/PROTOCOL-REFERENCE.md)。

设备识别是**数据**：`Devices/*.devices` 里一条记录就是一条匹配规则（VID/PID、接口号、Usage Page、报告描述符形状断言），由 `scripts/device_registry.py` 校验并编译进二进制。加一个已有协议的型号通常 4–8 行，见 [CONTRIBUTING](CONTRIBUTING.md#加一款设备) 与 [docs/DEVICE-REGISTRY.md](docs/DEVICE-REGISTRY.md)。

**同品牌不等于全系兼容**：ATK V75X 的 31 字节帧、VGN Dragonfly / VXE R1 等目前只有代码 + 测试，没有实机。

**还没覆盖**：QMK 系 2.4G 键盘（NuPhy / iQunix / Akko / Ducky / Varmilo / MelGeek）、Corsair Slipstream、HyperX，以及各厂 2.4G 手柄与飞行摇杆。蓝牙盲区包括没有标准 HID 电量字段的经典蓝牙键鼠、不暴露 `0x180F` 的低功耗蓝牙游戏外设、已配对但未连接的设备。完整清单见[盲区表](docs/COMPATIBILITY.md#5-已知不支持与盲区)。

## 命令行

### USB 接收器支持报告

`--receiver-support` 每次只为一个 USB 接收器收集报告，不扫描 BLE 或 DDC。以下以 Logitech `046d:c53f` 为例：

```sh
APP=/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor

"$APP" --receiver-support list                                    # 只列候选 VID:PID 和同型号数量
"$APP" --receiver-support preview 046d:c53f                       # 只将这一个接收器的元数据输出到 stdout
"$APP" --receiver-support preview 046d:c53f 1                     # 加槽号才尝试只读查询
"$APP" --receiver-support export receiver-report.json 046d:c53f 1  # 核对 JSON，再决定是否保存
```

- `list` 和不带槽号的 `preview` / `export` 都不打开 HID 接口。候选列表没找到目标时，可以直接指定已知的 VID:PID。同一 VID:PID 有多个接收器，或无法区分物理位置时，不会猜选；断开其他同型号接收器后再试。
- 不指定槽号就只收集元数据。指定槽号也只会尝试现有的只读电量查询：Logitech 用 `1`…`6`，且仅查询选定槽；其他单设备协议用 `0`。未知协议或无法核实的接口只给元数据，不尝试查询。多个接口都匹配时请省略槽号，工具不会任选一个接口打开。
- `preview` 只输出到 stdout，不写文件。`export` 收集同样的信息，并显示将要写入的精确 JSON；只有在终端明确键入 `yes` 才创建新文件。确认只控制写文件，不控制此前的采集。`export` 不会覆盖已有文件，也不会自动上传。省略最后的槽号可只导出元数据。

报告只包含版本信息、输入监控状态、VID/PID、接口号与 Usage Page / Usage、协议、标准 HID 电量字段的逻辑最大值、按方向列出的报告 ID 与有效载荷位数（不计 ID 前缀），以及选定槽位的读数或类型化失败。不包含用户设置的设备名、序列号或 UUID、IORegistry ID 或 USB 地址、路径、时间戳、原始报告描述符、其他外设数据或原始帧。核对后，只在需要时手动分享这份报告。

### 设备识别诊断

只读：枚举 HID 接口，不打开设备、不发帧。

```sh
BatteryHarbor --probe decide          # 每台接口命中了哪条记录、没命中的首条缺失条件
BatteryHarbor --probe list            # 编译进二进制的完整设备表
BatteryHarbor --probe explain --record compx.pulsar
```

设备没被识别时，`--probe decide` 的输出可以直接贴进 issue。

### 本地调试（输出不可直接分享）

以下命令仍可在本地使用。**不要把 `--dump`、`--hid`（含 `--hid --descriptors`）、`--ble`、`--apple`、`--idevice`、`--probe`、`--ddc` 或 `BB_DEBUG` 的输出直接贴到公开报告中。** 它们可能包含全设备信息、标识符、描述符或原始帧。

```sh
"$APP" --version                  # 版本
"$APP" --dump 12                  # 等 12 秒，输出设备快照 JSON
"$APP" --hid                      # 枚举 HID 接口与协议识别结果
"$APP" --hid --descriptors        # 另打印完整 HID 报告描述符
"$APP" --ble 8                    # 列出已连接 BLE 设备的 GATT 服务与可读特征
"$APP" --apple                    # 查看系统识别的 Apple 设备、允许读取的耳机与个人设备，以及 USB / Wi-Fi 组件状态
"$APP" --idevice                  # 执行一次 USB / Wi-Fi / Watch 读取并打印解析结果
"$APP" --keychron                 # Keychron Link 接收器只读诊断
"$APP" --pmo                      # PMO80 2.4G 接收器电池探测
"$APP" --ddc                      # 显示器、DDC 通道与 IORegistry 细节
"$APP" --probe                    # 罗技接收器逐槽位特性表与原始回包
"$APP" --diagnose-permissions     # 权限状态
```

本地查看原始 HID 帧：`BB_DEBUG=1 "$APP" --dump 5 2>hid.log`。新版正常运行时不再自动生成 `diagnostics.json`，也不会自动读取、迁移或删除旧文件；请勿公开分享旧版留下的诊断文件。

## 已知限制

- **预览适配不等于兼容**：没在真机跑过的协议，即使代码和测试齐了也可能被固件差异打回。
- **外设会自动休眠**：没有应答不等于已断开。引擎保留最后一次读数；明确收到设备离线回复或拔掉接收器时会撤下系统电量映射，不会在读到新电量前重新发布缓存。
- **DDC 不一定透传**：部分 Mac HDMI 端口、扩展坞、KVM、DisplayLink 不传 DDC，HDR 也可能锁亮度；失败时控件自动停用。
- **多显示器按身份匹配**：用 UUID、EDID 型号 / 序列号和 IORegistry 位置定位，无法唯一对应时禁用。
- **DDC 只用 Apple Silicon 的显示栈**：走 `IOAVService` 私有 SPI 与 Apple Silicon 的 `DCPAVServiceProxy` 路由，Intel Mac 上电量和蓝牙照常工作，显示器控制不可用并给出原因。私有 SPI 也可能随 macOS 版本消失，届时同样会说明原因而不是静默失效。
- **macOS 14 未做真机实测**：发布候选的 Mach-O 两个切片最低系统都是 14.0，CI 在 macOS 15 与 26 上验证启动、材质回退与快照，但 14.0 只做过部署目标与弱链接静态检查。
- **蓝牙只读**：不参与系统电量映射，也不伪造充电状态。
- **iPhone / iPad 的蓝牙路径依赖系统已知设备与设备广播**：只有 `system_profiler` 已列出的个人设备才会被连接；设备不广播或不在附近时保留上次读数，不猜测。
- **USB / Wi-Fi / Watch 读取需要设备信任本机**：首次 USB 连接需在 iPhone 上确认「信任」；Watch 经配对 iPhone 读取，iPhone 不在 USB / Wi-Fi 链路时无法刷新。
- **libimobiledevice 是可选内置组件**：约 12 MB，LGPL-2.1-or-later；缺失时只影响 USB / Wi-Fi / Watch 路径，其余功能不受影响。
- **Keychron K3 Max 只能通过 BLE 读电量**：2.4G 接收器能确认在线，但原厂固件没有电量上报。
- **系统通知依赖刷新周期与运行状态**：BatteryHarbor 退出后不会继续监测；2.4G 设备的提醒最多延迟一个自动更新周期，且会受系统「通知」设置与专注模式影响。
- **测 2.4G 前先断开蓝牙**：同一台设备保持蓝牙链路时，2.4G 厂商通道可能只回错误帧。

## 开发

```sh
swift test
```

默认测试无需外设或系统授权。HID 回放测试通过模拟接收器和时钟运行实际引擎，覆盖识别、查询和快照；不访问宿主设备。会操作系统电源源的集成测试默认跳过；运行方式见[贡献指南](CONTRIBUTING.md#开发环境)。

macOS CI 在三个 runner 上跑同一套步骤——`macos-26`（arm64 主构建）、`macos-15`（最老的托管系统，顺带覆盖材质回退的快照）、`macos-26-intel`（x86_64）——并额外做两道静态门禁：架构切片必须与预期一致，macOS 26 的符号必须仍是**弱链接**（硬链接会让旧系统启动即崩）。

改主题色或界面后，两个离屏诊断值得跑一遍：

```sh
APP=build.noindex/BatteryHarbor.app/Contents/MacOS/BatteryHarbor
"$APP" --contrast-audit          # 四套主题 × 明暗 × 4.5:1 / 7:1，不达标退出码非零
"$APP" --snapshot-demo out.png --scene first-use --theme lagoon
```

```text
Package.swift                     SwiftPM 清单（macOS 14+，Swift 6）
Sources/BatteryHarborCore/        无 UI，可单独测试：引擎、协议、HID、DDC、显示器、蓝牙、偏好、策略
Sources/BatteryHarbor/            进程外壳与 SwiftUI：菜单栏、主窗口、面板、主题、截图工具
tests/BatteryHarborTests/         默认测试与显式开启的宿主集成测试
Assets/                           应用图标、菜单栏图标、设备字形
Sources/BatteryHarbor/Resources/  内置壁纸（SwiftPM 资源，打包时拷入 Contents/Resources）
Devices/                          设备表：一条记录 = 一条匹配规则
scripts/                          设备表生成与校验、兼容文档校验、发布候选
docs/                             兼容性与实测、协议参考、设备表设计、品牌规范、截图
```

约定：Core 不包含界面，协议与策略可脱离硬件测试；设备回复必须校验长度、ID、序号 / 校验和与取值范围；DDC 写入必须回读确认；不加网络请求、遥测、账号系统或后台服务。

截图由应用离屏渲染，数据来自 `DemoData.swift`，可用 `--snapshot-demo` / `--snapshot-panel-demo` 复核。

## 参与贡献

最需要的不是代码，是**实测数据**——一台没测过的设备就是一份有价值的报告。

| 想做的事 | 从哪开始 | 需要准备什么 |
| --- | --- | --- |
| 报告我的设备能不能读 | [真机测试报告](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml) | 型号、macOS 版本、一条现象；约 10 分钟 |
| 报告 bug | [Bug 报告](https://github.com/caigg188/batteryharbor/issues/new?template=bug_report.yml) | 版本、复现步骤、授权状态 |
| 让某个型号被识别 | [CONTRIBUTING.md](CONTRIBUTING.md#补兼容协议) | 已有协议的型号，通常 4–8 行记录 |
| 改代码 / 改文档 | [CONTRIBUTING.md](CONTRIBUTING.md) | `swift test` 通过 |

真机结果会进 [兼容性与真机实测](docs/COMPATIBILITY.md)，并由 CI 校验它和设备表一致——「表里说实测过、文档里没写」这种漂移会被构建拦住。读不到的结果同样收：它能让下一个人不用再试一遍。

参与本项目即表示同意 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)。

## 致谢

- <a href="https://linux.do/"><img src="./docs/assets/linux-do.svg" width="16" alt="linux.do"></a> [linux.do](https://linux.do/)
- [rivalcfg](https://github.com/flozz/rivalcfg)
- [sanshoku](https://github.com/ushineko/sanshoku)
- [2.4G-battery-viewer](https://github.com/yszyszysz233/2.4G-battery-viewer)
- [deviceBridge](https://github.com/zjyg1993/deviceBridge)

## 许可证

[MIT](./LICENSE)

---

<p align="center"><sub>Every battery, one harbor.</sub></p>

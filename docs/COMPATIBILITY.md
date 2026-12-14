# 兼容性与真机实测

这份文档回答一个问题：**这台设备，在什么条件下，被谁测出了什么。**

- 识别规则在 [`Devices/*.devices`](DEVICE-REGISTRY.md)，解码在 [`Protocols.swift`](../Sources/BatteryHarborCore/Protocols.swift)。
- 各厂商的帧格式、校验方式和踩坑记录在 [PROTOCOL-REFERENCE.md](PROTOCOL-REFERENCE.md)。
- 这里只放**实测结论**：谁测过、测出了什么、还有哪些从没上过真机。

当前：**14** 组实测（**11** 台设备）· **63** 条识别规则 · **19** 个协议族

> 想查自己的设备行不行 → 按 VID:PID 看 [§3](#3-已实机验证) 和 [§4](#4-代码支持待实机)。
> 没找到也不影响用 → 先看 [§5 盲区](#5-已知不支持与盲区)，再按 [§6](#6-提交一份实测不需要会写代码) 提一份，10 分钟。

## 1. 这张表怎么读

| 标记 | 含义 | 依据 |
| --- | --- | --- |
| ✅ | 实机验证：有人真的接过这台设备，读到了符合预期的值 | 本条记录，或链接的 issue |
| ⚠️ | 部分可用：能识别、链路正常，但某项做不到（例如只报在线、不报电量） | 本条记录，或链接的 issue |
| 🔶 | 待复核：用户提交了报告，维护者还没在真机上确认 | issue 链接 |
| ⚪ | 仅代码：解码器和合成帧测试齐全，没上过真机 | `Verified = code:` 或 `test:` |
| ❌ | 不支持，或已知读不到 | 原因写在备注里 |
| — | 不适用 | — |

**「代码支持」不等于「实测可用」。** 固件版本、地区型号、接收器批次都会改变回包，没上过真机的协议一律标 ⚪，不会因为「代码写完了」就改成 ✅。

## 2. 三种链路分别能读到什么

| 链路 | 电量 | 充电状态 | 在线状态 | 备注 |
| --- | --- | --- | --- | --- |
| 2.4G（USB 接收器） | 取决于厂商协议 | Razer 收到有效充电应答时显示状态，Endgame / VAXEE / Nordic 不报 | 少数协议能直接问 | 接收器插着 ≠ 外设在线 |
| 蓝牙 | 标准 Battery Service、经典蓝牙 HID 标准电量字段、已连接耳机的 macOS 配件电量，以及已配对 AirPods / Beats 的邻近广播 | AirPods / Beats 可读逐耳和充电盒的充电状态，iPhone / iPad 暴露 `0x2BEE` 时可读充电状态 | 以系统连接状态为准，AirPods 未连接时以广播新鲜度为准，个人设备保留上次读数 | 配件电量要求在已连接设备中唯一匹配，个人设备按名称与型号确认归属 |
| USB / Wi-Fi（libimobiledevice） | iPhone / iPad 电量；Apple Watch 经配对 iPhone 读取 | iPhone / iPad 可读充电状态；Watch 可读充电位 | 以 usbmuxd 能否发现设备为准 | 需设备已信任本机；Watch 需要配对 iPhone 在线 |
| 显示器（DDC/CI） | 不适用 | 不适用 | 以通道是否可用为准 | 只做亮度 / 音量，仅 Apple Silicon |

充电状态读不到时，界面**不显示**任何充电图标——「未知」不会被写成「未充电」。

## 3. 已实机验证

### 3.1 2.4G（USB 接收器）

| 设备 | 接收器 | 协议 | 实测结果 | 识别记录 | 来源 |
| --- | --- | --- | --- | --- | --- |
| Logitech PRO X Wireless | `046d:c547` LIGHTSPEED | HID++ `0x1004` | ✅ 电量 94% | `logitech.named` | 开发机 |
| Logitech G304 | `046d:c53f` nano | HID++ `0x1000` | ✅ 电量 90–99% | `logitech.known` | 开发机 |
| Logitech MX Master 3S | `046d:c548` Bolt | HID++ | ✅ 电量 | `logitech.known` | 设备表 `model:` |
| ATK A9 Pro | `373b:11d9` | Compx report 8 | ✅ 电量 85% | `compx.atk-a9` | 开发机 |
| VGN S99 | `320f:5088` | Evision / ATK 63 字节帧 | ✅ 电量 99–100% | `atk.vgn-s99` | 开发机 |
| Keychron K3 Max | `3434:d031` Link | Keychron Link `0xB1–0xB3` | ⚠️ 只报在线，不报电量（原厂固件无电量命令） | `keychron.link` | 开发机 |
| PMO80 | `36b0:3002` | PMO HUB `0xAA/0x10/0x30/0x11` | ✅ 电量 90% → 89%，充电位可读 | `pmo.pmo80` | 开发机 |
| MCHOSE K87 V3 | `3837:1015` | QHW `0x4D` | ✅ 电量 | `mchose.k87v3` | 设备表 `model:` |

### 3.2 蓝牙

| 设备 | 读取来源 | 实测结果 | 识别记录 | 来源 |
| --- | --- | --- | --- | --- |
| VGN S99 | `0x180F / 0x2A19` | ✅ 电量 98–100% | — | 开发机 |
| Keychron K3 Max | `0x180F / 0x2A19` | ✅ 电量 60–63%，固件 0.2.2；无厂商控制服务 | — | 开发机 |
| PMO80 | `0x180F / 0x2A19` + `0x180A` | ✅ 电量 89% → 88% | — | 开发机 |
| 小米蓝牙语音遥控器 | `0x180F / 0x2A19` | ✅ 电量 77%，归类为「遥控器」 | — | 开发机 |
| 倍思 Bowie MC2 | macOS 配件电量 | ✅ 一个电量百分比，与系统一致。断开后条目消失，重连后恢复。固件 1.1.07，macOS 27.2.1，测试包 build 34 | — | [mj0729 · Issue #5](https://github.com/caigg188/batteryharbor/issues/5#issuecomment-7615621383) |

蓝牙设备可通过标准 Battery Service 提供电量。对于已连接且缺少常规读数的耳机，应用会尝试匹配 macOS 配件电量，显示系统提供的一个百分比。[耳机配件电量读取方式](PROTOCOL-REFERENCE.md#314-macos-蓝牙耳机配件电量实机)

AirPods / Beats 不走 GATT：电量与充电位来自 BLE 邻近广播（`0x07` / `0x12` 报文），并用 `system_profiler` 的已配对名称做归属校验。广播读数 15 分钟内算实时，之后 7 天内保留为「上次读数」，不会因为盒盖合上就消失。该路径目前是 ⚪ 仅代码 + 合成帧测试，尚未在真机 AirPods 上复核；协议细节见 [PROTOCOL-REFERENCE §3.12](PROTOCOL-REFERENCE.md#312-airpods--beats-的-ble-邻近广播仅代码)。

iPhone / iPad / Watch 是另一条路径：iPhone / iPad 在 `system_profiler` 已列出，且广播 Apple 个人热点报文（`0x10` / `0x0C`）或 macOS 已保持连接时，应用才连接并读取标准 Battery Service；USB 或同一 Wi-Fi 下则用内置 libimobiledevice 读取 `com.apple.mobile.battery`，Apple Watch 经配对 iPhone 的 companion-proxy 读取。该路径同为 ⚪ 仅代码 + 合成测试，尚未在真机 iPhone / Watch 上复核；协议细节见 [PROTOCOL-REFERENCE §3.13](PROTOCOL-REFERENCE.md#313-iphone--ipad--watch-的个人设备路径仅代码)。

### 3.3 显示器（DDC/CI）

| 显示器 | 接线 | 亮度 | 音量 | 识别记录 | 来源 |
| --- | --- | --- | --- | --- | --- |
| VX2457-2K-PRO | 直连 | ✅ 可读可写 | ✅ 可读可写 | — | 开发机 |

只测了 Apple Silicon。Intel Mac 上 DDC 不可用，见 [§5](#5-已知不支持与盲区)。

## 4. 代码支持、待实机

下面每一族都有解码器，但**大部分没有真机覆盖**。标记 ⚪ 的意思是：代码和合成帧测试都在，固件一换就可能失效。

| 协议族 | `Protocol` | 记录数 | 已知 VID:PID | 覆盖型号 | 状态 |
| --- | --- | --- | --- | --- | --- |
| Logitech HID++ 2.0 | `logitech` | 3 | `046d:c52b` `c532` `c539` `c548` `c53f` `c54d`，以及 `046d:*` 产品名规则 | Unifying / Bolt / LIGHTSPEED / Superstrike；G 系列与 MX 系列 | ✅ 部分实机 |
| Compx | `compx` | 11 | `3554:f508` `f509` `f58a` `f505` `f523`；`373b:1085` `101a` `101b` `11d9`；`3710:5406`；`1b1c:2b2a`；`3770:0200` | Pulsar / VXE / VGN / ATK / Teevolution / Corsair SABRE v2 PRO / Hitscan | ✅ 部分实机 |
| Evision 平台 | `atkKeyboard` | 3 | `320f:5088`（31 字节与 63 字节两种固件） | VGN S99、ATK V75X，及共用 `0x320F` 的 CIDOO / IQUNIX / Ajazz / EPOMAKER | ✅ 部分实机 |
| Razer HyperSpeed | `razer` | 19 | `1532:025c` `0271` `02ba` `02d5` `0290` `0296` `00a6` `00c1` `00b7` `00c5` `00e6` `00f0` `00ab` `00cd` `00d7` `00b0` `00db` `009f` `00bf` | 黑寡妇 V3/V4、噬魂金蝎 V2 Pro、毒蝰 V2/V3/V4、蝰蛇 V3/V4、巴塞利斯 V3、眼镜蛇 Pro、眼镜蛇极速版 | ⚪ 仅代码 |
| SteelSeries | `steelSeries` | 3 | `1038:1838` `1878` `1852` `185c` `1860` `1858` `1874` | Aerox 3 / 5 / 9 Wireless、Prime 系列 | ⚪ 仅代码 |
| Keychron Ultra-Link | `keychron` | 1 | `3434:d028` | Ultra-Link 8K（M5 / M6 8K） | ⚪ 仅代码 |
| Keychron Link | `keychronLink` | 1 | `3434:d030` `d031` | K3 Max 等 Link 接收器 | ⚠️ 实机只报在线 |
| PMO | `pmo` | 1 | `36b0:3002` | PMO80 | ✅ 实机 |
| AULA | `aulaF75` `aulaSC580` | 2 | `3554:fa09`；`089d:062f` | F75 键盘、SC580 鼠标 | ⚪ 仅代码 |
| MCHOSE | `mchose` `qhw` | 5 | `5253:1020`；`3837:100b`；`3837:1015` | L7 / M7、A7 V2 Ultra、K87 V3 | ✅ 部分实机 |
| ASUS ROG | `asusMouse` `asusOmni` | 3 | `0b05:1ad0`；`0b05:1ace` | Harpe II Ace / Extreme、OMNI 键盘 | ⚪ 仅代码 |
| Glorious 系 | `glorious` | 7 | `258a:2022`；`373e:001e`；`36a7:a880` `a887` `a868`；`2023:f013` `f015` | Model O Wireless、LAMZU Maya X 8K、WLmouse Beast X、MCHOSE A5 Pro Max | ⚪ 仅代码 |
| YJX / 迅声 | `yjx` | 1 | `a8a5:2255` | 迅声系鼠标 | ⚪ 仅代码 |
| Endgame Gear | `endgameGear` | 1 | `3367:*` | XM2w / OP1W 无线接收器 | ⚪ 仅代码 |
| VAXEE / ZYGEN | `vaxee` | 1 | `3057:*` | 无线系列（含 4K 接收器） | ⚪ 仅代码 |
| Nordic | `nordicDongle` | 1 | `1915:*` | 通用 2.4G 接收器 | ⚪ 仅代码 |
| 标准 HID 电量 | — | 0 | 任意声明 `0x0006/0x0020` 或 `0x0085/0x0064` 的接收器 | 不需要记录，走兜底读 IOKit 元素树 | ⚪ 回放验证 |

`3367:*`、`3057:*`、`1915:*` 这类按厂商 ID 通配的规则只保证「同厂同形态」，具体型号仍需要实测。

## 5. 已知不支持与盲区

| 类别 | 现状 | 原因 |
| --- | --- | --- |
| QMK 系 2.4G 键盘（NuPhy / iQunix / Akko / Ducky / Varmilo / MelGeek） | ❌ 未覆盖 | 各家自定 Raw HID 命令，没有统一的电量查询 |
| Corsair Slipstream、HyperX | ❌ 未覆盖 | 协议未调研 |
| 2.4G 手柄与飞行摇杆 | ❌ 未覆盖 | 协议未调研 |
| 经典蓝牙键鼠 | ⚠️ 部分支持 | 需要输入监控授权，设备须提供唯一可识别的 `Battery Strength` 或 `Relative State of Charge` 标准 HID 电量字段 |
| 不暴露 `0x180F` 的 BLE 游戏外设 | ❌ 未覆盖 | 没有标准电量特征 |
| 已配对但未连接的 BLE 设备 | ❌ 读不到（AirPods / Beats、本机已知的 iPhone / iPad 例外） | 系统不给未连接设备开 GATT；AirPods 可从邻近广播读到电量与充电位，iPhone / iPad 在广播个人热点报文时可连接读取 Battery Service |
| iPhone / iPad / Watch 未信任本机或不在 USB / Wi-Fi 链路 | ⚠️ 读不到 | libimobiledevice 需要设备已信任本机；Watch 经配对 iPhone 读取 |
| 保持蓝牙连接的 2.4G 设备 | ⚠️ 假阴性 | 厂商通道常只回错误帧，**测 2.4G 前先断蓝牙** |
| 外设自动休眠 | ⚠️ 读不到 | 没应答不等于已断开；保留最后一次读数 |
| Intel Mac 上的 DDC | ❌ 不可用 | 只用 Apple Silicon 的 `IOAVService` 路由 |
| 经扩展坞 / KVM / DisplayLink 的 DDC | ⚠️ 常失败 | 链路不透传，HDR 还可能锁亮度 |
| macOS 14 | ⚠️ 未真机实测 | 部署目标 14.0，CI 只覆盖 macOS 15 与 26 |

## 6. 提交一份实测（不需要会写代码）

用 [真机测试报告](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml) 提交，**每份只报一类**：USB 接收器 / 蓝牙 / DDC 亮度 / DDC 音量。同一台设备测了两条链路就开两份。

### 6.1 USB 接收器（2.4G）

报告之前先确认三件事，否则结果没有意义：

1. **断开这台设备的蓝牙**——两条链路同时在线时，2.4G 厂商通道经常只回错误帧。
2. **接收器插在直连 USB 口**——经扩展坞或 KVM 时，报告描述符可能被改写。
3. **外设已开机、已切到 2.4G**，不是休眠状态。

采集（只读，不开接口也能跑）：

```sh
APP=/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor

"$APP" --receiver-support list                    # 找到目标 VID:PID
"$APP" --receiver-support preview 046d:c53f       # 只读元数据，不打开 HID 接口
"$APP" --receiver-support preview 046d:c53f 1     # 加槽号才尝试只读电量查询
```

把 `preview` 输出的 JSON 贴进 issue。拿不到 JSON 也能报，写清三件事就够：

- VID:PID，以及输入监控是否已授权；
- 现象属于哪一类：**没识别** / **识别了但读不到** / **读到了但数值不对**；
- 当时的条件：接收器在位、外设是否休眠、蓝牙是否已断开。

### 6.2 蓝牙

写清：型号、测试时是否已连接、macOS 自己有没有显示电量、BatteryHarbor 的蓝牙授权状态、读到的数值。
不要贴 GATT 内容或设备 UUID。

### 6.3 显示器（DDC）

亮度、音量分开报。写清：型号、接线（HDMI / DisplayPort / USB-C，直连还是经扩展坞 / KVM）、能否读到当前值、调节后是否真的生效、Mac 是 Apple Silicon 还是 Intel。
不需要 EDID 或序列号。

### 6.4 可以分享 / 不要分享

| 可以 | 不要 |
| --- | --- |
| 核对过的单接收器 `--receiver-support` JSON | `--dump`、`--hid`（含 `--descriptors`）、`--ble`、`--probe`、`--ddc` 的输出 |
| VID:PID、接口号、Usage Page、报告 ID 与长度 | 完整报告描述符、原始帧、`BB_DEBUG` 日志 |
| 型号、固件版本、macOS 版本、芯片 | 序列号、UUID、自定义设备名、USB 路径、时间戳 |
| 现象、复现步骤、读数范围 | 旧版留下的 `diagnostics.json` |

### 6.5 提交之后

1. 维护者按 [§7](#7-维护者合入清单) 复核，可能请你补一条信息；
2. 合入后你的结果会出现在 [§3](#3-已实机验证)，对应记录改成 `Verified = model:"…"`；
3. 如果报告推翻了某条「仅代码」的结论，会在 [§5](#5-已知不支持与盲区) 记下反例——**负面结果同样有价值**，它让下一个人不用再试一遍。

## 7. 维护者合入清单

1. **复核**：是不是实机、链路条件写清了没有、读数是否可能（例如显示 0% 但设备正在用）。
2. **更新 [§3](#3-已实机验证)**：设备、ID、协议、结果、识别记录、来源（issue 编号）。
3. **回写设备表**：如果这条记录还没有 `model:`，在 `Devices/*.devices` 里改成

   ```ini
   Verified = model:"<型号>"; test:<已有测试名>
   ```

   `model:` 表示「有人上过真机」，`test:` 表示「有可执行证据」，两者都要有。
4. **重新生成并跑测试**：

   ```sh
   ./scripts/device_registry.py && swift test
   ```

5. **校验本文与设备表一致**：

   ```sh
   ./scripts/compat_doc.py --check
   ```

6. 新增协议族时在 [§4](#4-代码支持待实机) 补一行；文首的四个数字由脚本核对，不要手改。
7. 关闭 issue，在评论里贴合入的 commit。

## 8. 自动校验

```sh
./scripts/compat_doc.py --check
```

CI 在 macOS 的「Check the compatibility document matches the device table」步骤里跑同一份检查，它保证四件事：

1. [§3](#3-已实机验证) 里引用的每个记录 id 都真实存在——手写 id 打错会失败，而不是静默指向空气；
2. 设备表里所有 `Verified = model:` 的记录都出现在 §3——「表里说实测过、文档里没写」会失败；
3. [§4](#4-代码支持待实机) 覆盖设备表里的每个 `Protocol`，且每行的 `记录数` 与实际一致——新增协议族却忘了写文档会失败；
4. 文首的实测组数、设备数、记录数、协议族数，以及 README 里重复的那两个数字，都与实际一致。

这不是形式主义：README 曾经漏掉两台已经标了 `model:` 的设备，两份文档各写一套真机表，靠人眼对齐迟早出错。

> 只改 `**.md` 的 PR 不会触发 macOS 矩阵（workflow 的 `paths-ignore`），所以纯文档改动请在本地先跑一次 `--check`，别等 CI。

## 9. 两处记载需要统一

- **`046d:c547`（PRO X Wireless 的 LIGHTSPEED 接收器）** 不在 `logitech.known` 的 ID 列表里，靠 `logitech.named` 的产品名规则（`*receiver*`）命中。`RegistryDecisionTests` 已经把这条路径固定下来，所以这是**有意的**，不是漏配——`named` 规则不要求 HID++ 短报文，代价是它依赖产品串含 `receiver`；某地区固件改名就会退回「未识别」。
- **`046d:c53f`** 在 `Devices/logitech.devices` 的注释里写作 Pro，在实测记录里写作 G304 nano。同一个 PID 可能同时供给多款产品，匹配不受影响；建议统一写成「G304 / G Pro Wireless 等」。

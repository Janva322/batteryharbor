# 协议与硬件资料索引

这份文档记录引擎开发过程中积累的协议事实、开源实现和官方工具，供后续扩展使用
（电量之外的 DPI、灯光、按键、宏、轮询率等设置）。**它不是 API 文档，也不是兼容性承诺**：
每条都标了「实机验证 / 仅代码测试 / 仅资料参考」，引用前先看状态。

> 维护约定：新增一个协议或查到一份关键资料，就在这里补一条，并写明「来源」和「验证程度」。
> 不确定的字段宁可留 `?`，不要凭印象填。

---

## 1. 支持报告与内部工具速查

以下命令里的 `$APP` 指 `/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor`。

### USB 接收器支持报告

| 命令 | 采集范围 |
| --- | --- |
| `"$APP" --receiver-support list` | 仅列 USB 接收器候选的 VID:PID 和同型号数量，不开接口 |
| `"$APP" --receiver-support preview 046d:c53f` | 单接收器元数据到 stdout，不开接口；加槽号（例如 `1`）才尝试只读电量查询 |
| `"$APP" --receiver-support export receiver-report.json 046d:c53f 1` | 同样采集并显示精确 JSON；终端明确键入 `yes` 后才写新文件，不覆盖、不上传。省略槽号仅导元数据 |

只处理 USB，不扫描 BLE 或 DDC。候选列表没找到目标时可直接指定已知 VID:PID；同 VID:PID 有多个接收器或无法区分其物理位置时，不猜选，断开其他同型号设备再试。Logitech 只允许槽 `1`…`6`，且只查询指定槽；其他已识别的单设备协议用 `0`。未指定槽号不读电量。未知协议只提供元数据，不探测硬件；请求读数时可记录 `notSupported`。

定位问题时看 VID/PID、接口与 Usage、协议、按方向列出的报告 ID／长度和选定槽的读数或类型化失败。不要把结构摘要当成描述符或原始帧。完整字段范围和分享操作见 [USB 接收器支持报告](<../README.md#usb-接收器支持报告>)。

### 本地调试（输出不可直接分享）

这些旧入口仍保留，**不要直接分享 `--dump`、`--hid`（含 `--hid --descriptors`）、`--ble`、`--probe`、`--ddc` 或 `BB_DEBUG` 的输出**。公开 issue 和 PR 不需要全设备日志、原始帧或旧版留下的 `diagnostics.json`。

| 工具 | 本地用途 |
| --- | --- |
| `"$APP" --hid` | 每个 HID 接口一行：VID/PID、接口号、Usage、传输方式、识别到的协议 |
| `"$APP" --hid --descriptors` | 同上，并打印完整报告描述符（十六进制） |
| `"$APP" --ble 8` | 列出已连接 BLE 设备的 GATT 服务、特征属性与可读值；只读，不写入 |
| `"$APP" --keychron` | Keychron Link 接收器只读诊断：`0xFF60` Raw HID 命令与 `0xB1/0xB2/0xB3` 接收器状态 |
| `"$APP" --pmo` | PMO80 2.4G 接收器只读电池探测：PMO HUB `0xAA/0x10/0x30/0x11` |
| `"$APP" --probe` | 罗技接收器逐槽位诊断：`0x0005/0x1000/0x1001/0x1004` 特性索引、电量原始回包、HID++ 1.0 寄存器 0x07/0x0D |
| `"$APP" --dump 12` | 无界面跑 12 秒，输出设备快照 JSON（2.4G / 蓝牙 / 显示器 / 权限） |
| `BB_DEBUG=1 "$APP" --dump 5 2>hid.log` | 在本地文件记录收发的 HID 帧 |
| `"$APP" --ddc` | 显示器 DDC 通道发现细节 |

代码入口：

- `Sources/BatteryHarborCore/ReceiverTable.swift`：VID/PID/Usage/描述符 → 协议族
- `Sources/BatteryHarborCore/Protocols.swift`：各厂商帧的编解码
- `Sources/BatteryHarborCore/BatteryEngine.swift`：按接收器调度、查询、缓存
- `Sources/BatteryHarborCore/BluetoothBattery.swift`：BLE `0x180F/0x2A19`

---

## 2. 实机验证状态

真机结果统一记在 [兼容性与真机实测](COMPATIBILITY.md)，这里不再单独维护一份表——两份表曾经对不上，
README 还漏掉过两台已经标了 `model:` 的设备。协议细节写得再完整，没上过真机也只能算「仅代码」。

这一节只保留一条判断标准：**代码 + 合成帧测试通过 ≠ 实机可用**。固件版本、地区型号、接收器批次
都会改变回包；写「已验证」之前，先确认有人真的把那台设备插上过。

---

## 3. 厂商协议索引

### 3.1 Logitech HID++ 2.0（最成熟的一条）

**传输**：短报文 report `0x10`（6 字节）、长报文 `0x11`（19 字节）。请求格式：

```
[slot, featureIndex, (function<<4)|0x0D, p0, p1, p2]
```

**关键特性**（`featureIndex` 要先通过 feature `0x0000` function 0 查出来）：

| Feature | 名称 | 用途 | 备注 |
| --- | --- | --- | --- |
| `0x0000` | Root | 查特性索引、配对信息 | 每台设备必须先查 |
| `0x0005` | Device Name | 设备名 / 设备类型 | function 0 取长度，1 取分片，2 取类型 |
| `0x1000` | Battery Status | 电量 + 状态 | 只有 4 档状态的旧设备；payload `[level, next, status]` |
| `0x1001` | Battery Voltage | 电压（mV） | 不直接给百分比 |
| `0x1004` | Unified Battery | 精确百分比 | payload `[charge, next, status]`，function 1 |
| `0x1B00–0x1B04` | Reprog Controls | 按键重映射 | 后续做按键设置的主要入口（来自 openlogi/Solaar 资料，未实机） |
| `0x2201` | Adjustable DPI | DPI 档位 | 后续做 DPI 设置的主要入口（未实机） |
| `0x2121` | HiRes Wheel | 滚轮分辨率 / 反向 | 未实机 |
| `0x8070` | Color LED Effects | 灯效 | 未实机 |
| `0x8080` | Per-Key Lighting | 单键灯效 | 未实机 |
| `0x8100` | Onboard Profiles | 板载配置 | 未实机 |

**状态字节**（`0x1000` / `0x1004` 共用）：`0` 放电、`1` 充电、`2` 接近充满、`3` 已充满、`4` 慢充、
`5` 电池类型无效、`6` 温度异常、`7` 充电异常。`5–7` 不应发布成电量。

**错误帧**：feature 字段为 `0x8F`，payload 首字节是请求的 subID、第二字节是错误码。
「空槽位」在约 10 ms 内就回这个，必须当作确定性否定，不能等超时。

**注意**：`0x1004` 不是所有设备都有（G304 只有 `0x1000`）；必须两个都试，
且不能因为 `0x1004` 报错就跳过 `0x1000`（本项目踩过这个坑）。

**资料**：
- Solaar（设备/特性大全，Python，GPL-2.0）：https://github.com/pwr-solaar/solaar
- `sanshoku` 的 logitech 包（Go，MIT，电池语义说明清楚）：https://pkg.go.dev/github.com/ushineko/sanshoku/logitech
- Linux 内核 `hid-logitech-hidpp.c`（GPL-2.0，最权威的状态机）：https://github.com/torvalds/linux/blob/master/drivers/hid/hid-logitech-hidpp.c
- `openlogi-hidpp`（Rust，特性枚举与 DPI/灯效封装）：https://docs.rs/openlogi-hidpp

### 3.2 Compx（ATK / VXE / VGN 鼠标、Pulsar、Corsair、Hitscan）

**传输**：report `8`，16 字节特性报文（本项目按 8 字节输入报告处理）。

**命令**（来自 GOMM 的 `compx.js`，本项目实现了 3 和 4）：

| 命令 | 含义 | 说明 |
| --- | --- | --- |
| `0x01` | Identify | 设备识别 |
| `0x03` | Online | 设备是否在线 |
| `0x04` | Battery | 电量：payload[5]、充电 payload[6] |
| `0x07` | Write Flash | **写操作，勿轻易发** |
| `0x08` | Read Flash | 读配置（DPI/灯光等设置的入口） |

校验：所有字节求和后 `& 0xFF == 0x55`；`payload[0]` 回显命令、`payload[4]` 为命令对应的子类型。

**资料**：
- GOMM（WebHID，支持 Logitech/VGN/ATK/MCHOSE，含 Compx 命令表）：https://sunya0804.github.io/logitech_omm/
- 2.4G-battery-viewer（Nordic 方案鼠标的实测帧）：https://github.com/yszyszysz233/2.4G-battery-viewer

### 3.3 Evision 平台（VGN S99 / ATK V75X / CIDOO / IQUNIX / Ajazz / EPOMAKER / Rainy）

**身份**：VID `0x320F`（Evision 半导体平台，多家共用）。典型 PID：`0x5055`（有线）、`0x5088`（2.4G dongle）。

**结构**：接口主 Usage 往往是键盘（`0x0001/6`），真正的厂商集合是描述符里的**次级集合**：

```
06 1c ff 09 92 a1 01 85 04 …   → Usage Page 0xFF1C / Usage 0x92 / Report ID 4
```

**电量帧（本项目实机验证）**：

```
请求：[seq_lo, seq_hi, 0x1A, 0, 0, 0, 0]        （补零到 31 或 63 字节）
回复：[seq_lo, seq_hi, 0x1A, 0, 0, 0, 0, level, status, …]
                                      ↑ bit7  ↑ 0 放电 / 1 充电 / 2 充满
```

- VGN S99：report 4，**63 字节**，实测 99–100%
- ATK V75X：report 4，**31 字节**，仅代码 + 测试
- 关键前提：**键盘的蓝牙链路必须先断开**，否则厂商通道对所有命令都回 `01 00 FF`

**同平台的其它协议**（来自 WOB 驱动逆向文档，未实机）：

- 通用帧格式：`0xBE … 0xED`
- 读：`[0xBE, 0x04, len_lo, len_hi, addr0..3, dlen_hi, dlen_lo, 0xED]`
- 写：`[0xBE, 0x03, plen_lo, plen_hi, addr0..3, dlen_hi, dlen_lo, data…, chk, 0xED]`
- 特殊命令：心跳 `[BE,00,05,00,ED]`、保存 `[BE,02,05,00,ED]`、查固件 `[BE,74,05,00,ED]`
- **危险命令，禁止随手发**：`[BE,FC,…]` 进 DFU、`[BE,EE,…]` 恢复出厂
- 灯的设置走 packet-based 命令序列（`AllDataCom` / `KeyMapCom` 等），格式未完全解析

**资料**：
- WOB 驱动逆向分析（三种 Evision 协议、命令表、地址映射）：
  https://github.com/scholzri/rainy75-zmk/blob/main/docs/wob-driver-analysis.md
- VGN 官方网页驱动：https://hub.vgnclub.com/ （访问时证书已过期，前端资源未直接抓到）
- ATK 官方网页驱动：https://hub.atk.pro/ ，资源在
  `https://bpcdn.atkgear.com/hub-v3/production/<ver>/static/`（已混淆，含键盘电量路径，可作对照）
- PeriPilot（Windows 托盘工具，声明支持 VGN VXE75 `320F:5088`）：https://tzzs.github.io/projects/peri-pilot/
  （仓库 `tzzs/peri-pilot` 不公开，无法参考实现）

### 3.4 Razer HyperSpeed

- 90 字节 feature report（`report ID 0`），数据长度 `0x02`，命令类 `0x07`，命令 `0x80`（电量）和 `0x84`（充电状态）
- 事务 ID：鼠标 `0x1F`、键盘 `0x9F`（本项目按此区分）
- 电量原始值 0–255，按 `(raw*100+127)/255` 缩放。`0x84` 返回 0/1，查询失败时保留电量，充电状态未知。
- XOR 校验在 payload[88]
- 设置（DPI / 灯效 / 轮询率）参考 OpenRazer 的命令表

**资料**：
- OpenRazer（GPL-2.0，最全的雷蛇命令表）：https://github.com/openrazer/openrazer
- `mouse_tray` 的 Razer 实现（Python，90 字节报文构造）：https://github.com/Fan4Metal/mouse_tray
- libratbag（多品牌鼠标设置）：https://github.com/libratbag/libratbag

### 3.5 SteelSeries

- `0x92`（旧）/ `0xD2`（新）两个命令，应答同构：`[echo, value]`
- 电量 = `((value & 0x7F) - 1) * 5`，5% 步长；bit7 为充电；`0` 值是空应答不是 0%
- 键盘 / 鼠标 / 耳机分属不同协议；Arctis Nova Pro 基站另走 `06 b0`
- 设置（DPI / 灯效）参考 rivalcfg

**资料**：
- rivalcfg（SteelSeries 鼠标配置，Python）：https://github.com/flozz/rivalcfg
- `sanshoku` steelseries 包（解码语义与支持表）：https://pkg.go.dev/github.com/ushineko/sanshoku/steelseries
- HeadsetControl（耳机侧协议）：https://github.com/Sapd/HeadsetControl

### 3.6 ASUS ROG

- OMNI 接收器：先 `0xA0` 配对查询拿到键盘型号，再走键盘通道 report 2（63 字节）
- 鼠标接收器：report 3，`0x12 07` 请求
- 已支持 Azoth / Azoth Extreme / Azoth 96 HE / Falcata / Strix Scope II 96 / Morph 96 / Harpe II
- 设置（灯效 / DPI）未实现

### 3.7 其它已实现协议

| 协议 | 关键点 |
| --- | --- |
| MCHOSE QHW（K87 V3） | report `0x4D`，XOR 校验，`[1,3,2,4,9,0,seq,…]` |
| MCHOSE 通用 | report `0x11`（20 字节）或 `0x12`（64 字节），payload 全部按位取反后解析 |
| Keychron Ultra-Link 8K | report `0xB3` 请求 / `0xB4` 应答，63 字节 |
| Keychron Link（QMK raw HID） | report `0`，`0xA7 0x30/0x31`；多数固件只主动推送不应答（K3 Max 的 `0xA7 0x31` 无应答，只支持接收器 `0xB1/0xB2/0xB3`，见 3.9） |
| PMO80（PMO HUB） | `0xAA` 头，32 字节；`0x10` start、`0x30` battery、`0x11` stop；电量@8，充电@9 |
| AULA F75 | report `0x13`，19 字节，末字节校验和 |
| AULA SC580 | report `0x0F`，33 字节，回复含 `"M137"` 标识 |
| Glorious / LAMZU / WLmouse | report `0`，64 字节特性报文 |
| Endgame Gear | feature `0xA1`，状态@1、电量@16、电压@17–18（mV），首读只唤醒 |
| VAXEE / ZYGEN | feature `0x0E`，电量@5，5% 步长 |
| Nordic `0x1915` | feature 5，32 字节，电量@9 |
| YJX / XUNSHE | 描述符签名匹配，report `0xAB` / `0xF0` |
| 标准 HID 电量 | 对声明 `0x0006/0x0020`（Battery Strength）等、独占单字节 Feature 报文的字段直接 GetReport，不发送 SetReport；按 Logical Max 缩放。复合字段、短帧、错误 ID 和越界值不采信。仅回放验证 |

### 3.8 Keychron K3 Max 的 BLE GATT（实机）

设备 `3434:0A38`，广播名 `Keychron K3 Max`，固件 `0.2.2`。`--ble` 实测：

| 服务 | 特征 | 属性 | 实测值 / 用途 |
| --- | --- | --- | --- |
| `0x180A` Device Information | `2A24` / `2A25` / `2A26` / `2A29` / `2A50` | read | 型号 `Keychron K3 Max`、序列号（不记录具体值）、固件 `0.2.2`、厂商 `Keychron`、PnP `3434:0A38` |
| `0x180F` Battery Service | `2A19` Battery Level | read / notify | `0x3C` → `0x3C`（60%）；多次采样 60–63%，稳定 |
| `00010203-0405-0607-0809-0A0B0C0D1912` | `…2B12` / `…2B14` / `…2B15` | read / writeNoResp / notify | Telink SPP/OTA 通道；读到 `00`、`00000000`、20 字节状态；不是键位/灯效控制 |

结论：

- 没有 `0x1812` HID GATT 暴露给 CoreBluetooth；系统 IOHID 里是标准键盘 / 消费 / 鼠标集合，报告描述符没有 `0xFF00` 厂商集合，因此 BLE 下没有可用的厂商控制通道。
- 没有 `0x2B18` / `0x2BED` Battery Level Status，BLE 只报百分比，不报充电状态。
- QMK/VIA/Keychron Launcher 的改键、宏、RGB 背光只支持有线 USB（官方文档明确 Launcher 不识别蓝牙/2.4G）；2.4G dongle 不转发 QMK Raw HID（见 3.9）。

### 3.9 Keychron K3 Max 的 2.4G（实机）

设备 Keychron Link 接收器 `3434:d031`，接收器固件 `c.3.0`。`--keychron` 实测：

| 命令 | 通道 | 回复 | 说明 |
| --- | --- | --- | --- |
| `0xB1` | `0xFF60/0x61`（report 0，32 字节） | `b1 01 00…` | 接收器协议 v1.0 |
| `0xB2` | 同上 | `b2 01 34 34 00 00 01 …` | slot0 `3434:0000`，status=1（在线） |
| `0xB3` | 同上 | `b3 63 2e 33 2e 30 …` | `c.3.0 Jun 13 2024 10:28:05` |
| `0xA0 / A1 / A2 / A3 / A4 / A7 / AB / C0.01` | 同上 | 全部 timeout | QMK/VIA Raw HID 未透传（`C0 01` 是社区固件的状态命令） |

结论：

- 2.4G 连接本身正常（接收器 slot status=1），但 `0xB2` 状态只有 VID/PID/在线位，没有电量字段。
- `0xA7 0x31` 电量查询无应答，`--dump` 也没有 Keychron 电量；K3 Max 的 2.4G 固件不提供电量上报。
- **根因不是命令写法**：`0xA7 + 0x31` 是 Keychron Launcher 里的 `KC_USER_CMD_NAPE_GET_BAT_REPORT`，但 Keychron 官方 QMK `keychron_raw_hid.c` 没有电池命令（见 issue #471）；2.4G dongle 不转发 host→keyboard 的 Raw HID 下行，主机“问”、键盘“答”的模式在 2.4G 不成立。社区 PR #504/#505 通过新增 `KC_GET_BATTERY_LEVEL = 0xA4` + 无线 push 解决，K10 HE 的 [k10he-battery-firmware](https://github.com/OutersGIT/k10he-battery-firmware) 也验证了这条路；另有 K3 Max 专用社区固件 [bluish/keychron-k3-max-firmware](https://github.com/bluish/keychron-k3-max-firmware)，补丁后 2.4G Raw HID 可用，`C0 01` 返回电量、USB 供电和传输方式。但 K3 Max 原厂固件未包含，且该项目只在 ANSI RGB（`0x0A30`）验证，本机 ANSI White（`0x0A38`）需自行移植。
- 原厂固件下，改键/灯效等 QMK 控制只能有线 USB；2.4G dongle 的 `0xFF60` 只是接收器命令通道，不是键盘 Raw HID。刷社区固件后才可把 Raw HID 透传到 2.4G。

### 3.10 PMO80 的 2.4G（实机）

设备：`Wireless 2.4G Dongle`，VID:PID `36b0:3002`；实际键盘为 PMO80。接口 1 是 raw HID `0xFF60/0x61`，32 字节报告，report ID 0。

PMO HUB 的 32 字节帧格式：

| 字节 | 含义 |
| --- | --- |
| 0 | `0xAA` 固定头 |
| 1 | 命令：`0x10` start、`0x30` 取 24 字节电池记录、`0x11` stop |
| 2–3 | 偏移（电池命令为 0） |
| 4 | 长度（电池命令为 `24`） |
| 5… | 数据，按需填充 |

实测应答：`aa 30 00 00 18 00 00 55 5a 00 …` → `payload[7] == 0x55` 成功，`payload[8] == 90`（电量 90%），`payload[9] == 0`（未充电）。四次采样 90% → 89%，`--dump` 已能显示 `PMO80 键盘`。

PMO HUB 使用同一通道还可做改键、灯光等控制，但本项目只实现只读电量。

### 3.11 PMO80 的 BLE（实机）

蓝牙名称以 `RGB-3` 结尾，GATT 只有标准 Device Information `0x180A` 和 Battery Service `0x180F`：

- Battery Level `0x2A19`：read / notify，四次采样 89% → 88%
- 没有 `0x1812` HID GATT、`0x2B18` / `0x2BED` 充电状态或厂商控制服务
- 因此蓝牙侧只能读电量；改键、灯光等配置走 PMO HUB / VIA 的有线 USB 或 2.4G 通道

### 3.12 AirPods / Beats 的 BLE 邻近广播（仅代码）

AirPods 在不连接时仍会广播 Apple 厂商数据（company ID `4C 00`），其中包含左右耳与充电盒电量，以及逐组件充电位。应用被动监听这些广播，不建立连接，因此不会和系统音频链路竞争。

| 报文 | 长度 | 关键字节 |
| --- | --- | --- |
| open | 29 字节，`[2]=0x07` | `[5..6]` 型号（小端）；`[7]` 高半字节 bit `0x02` 为翻转位，低半字节 `5` = 双耳在盒 / `1` = 至少一只在外；`[14]` / `[15]` 左右耳，`[16]` 充电盒 |
| close | 25 字节，`[2]=0x12` | `[4]` 耳状态：`0x2E` 双耳在盒、`0x2C` 左耳在外、`0x26` 右耳在外、`0x24` 双耳在外；`[12]` 充电盒、`[13]` 左耳、`[14]` 右耳 |

电量字节：`0xFF` = 未知；bit7 = 充电；低 7 位 = 百分比。翻转位为 0 时左右字节互换。未知或大于 100 的值按未知处理，不猜。AirPods Max、Beats Solo / Studio Pro 等头戴型号只有一组电量，按单值显示，不拆成左右耳。

归属校验：广播按设备名匹配，且只接受 `system_profiler` 已列出的 Apple 音频名称；邻居的 AirPods 广播同样的报文也不会被采纳。读数 15 分钟内有效；超过 15 分钟仍保留 7 天，标注「上次读数」而不是假装实时。个人设备（iPhone / iPad / Watch / Mac）即使被系统保持连接，也不会进入蓝牙外设列表。

协议事实参考 [AirBattery](https://github.com/lihaoyun6/AirBattery)（AGPL-3.0）与 ibattery-mcp 的公开说明；本实现按报文重写，未复制其代码。

### 3.13 iPhone / iPad / Watch 的个人设备路径（仅代码）

个人设备不走外设白名单，而是按设备类型走独立路径。归属校验有两层：`system_profiler` 必须已经把设备列为个人设备（名称归一化后匹配），BLE 连接后再读 Device Information `0x180A / 0x2A24`（Model）确认不是 Watch / Mac / HomePod。陌生 iPhone 即使广播同样的报文，也不在允许列表里。

**iPhone / iPad（BLE）**

- 广播：Apple 厂商数据 `4C 00`，消息类型 `0x10`（iPhone）或 `0x0C`（蜂窝 iPad）。报文本身不带电量，只作为「附近」信号；macOS 已经保持连接的设备也会从 `retrieveConnectedPeripherals` 进入同一白名单。
- 连接后读 Battery Service `0x180F`：Battery Level `0x2A19` 为 1 字节百分比；Battery Time Status `0x2BEE` 可给出充电位与剩余时间。没有 `0x180F` 的设备立即断开，不保留空行。
- 只接受 `system_profiler` 已列出的 phone / tablet 目标；读数保留 24 小时，超过 5 分钟标注「暂无新读数」，断链后标注「上次读数」。

**iPhone / iPad（USB / Wi-Fi）与 Apple Watch**

内置的可选 libimobiledevice 以独立进程调用，不链接进应用：

| 命令 | 用途 |
| --- | --- |
| `idevice_id -l` / `idevice_id -n` | 列出 USB / 已配对 Wi-Fi 设备的 UDID |
| `ideviceinfo -u <udid>` | 读 `DeviceName` / `ProductType` / `DeviceClass` |
| `ideviceinfo -u <udid> -q com.apple.mobile.battery` | 读 `BatteryCurrentCapacity` / `BatteryIsCharging` |
| `wificonnection -u <udid> true` | 让 USB 设备记住 Wi-Fi 链路；每个会话成功一次即可 |
| `comptest <udid>` | 经 iPhone 的 companion-proxy 读配对 Watch 的 `ProductType` / 电量 / 充电位 |

USB 优先于 Wi-Fi；同一设备同时被 BLE 和 USB 读到时合并为一行，优先新鲜读数，其次 USB / Wi-Fi（带充电状态），再按时间。`comptest` 每 5 分钟最多执行一次；两次之间的轮询沿用上一次 Watch 读数，避免在「已连接」和「上次读数」之间闪烁。任何来源的读数中断后保留 24 小时。

组件来源与许可证见 `Sources/BatteryHarbor/Resources/libimobiledevice/NOTICE-BatteryHarbor.md`。

---

### 3.14 macOS 蓝牙耳机配件电量（实机）

每 120 秒刷新 `system_profiler SPBluetoothDataType -json`。已连接的耳机缺少电量字段时，读取与 `pmset -g accps` 同源的 IOKit 配件电量。匹配要求两边归一化后的设备名各自唯一，两边都有可比对的蓝牙地址时还要求地址一致。已有实时 BLE 读数或系统读数优先。该来源提供一个百分比，断开后随系统连接状态撤下。

倍思 Bowie MC2 固件 1.1.07 在 macOS 27.2.1 上验证了这一通道。测试包 build 34 的电量和系统一致，断开后条目消失，重连后恢复为一条。[Issue #5 真机复测](https://github.com/caigg188/batteryharbor/issues/5#issuecomment-7615621383)

## 4. 开源项目与资料索引（按用途）

| 项目 | 语言 | 用途 | 我们用了什么 | 许可证 |
| --- | --- | --- | --- | --- |
| [pwr-solaar/solaar](https://github.com/pwr-solaar/solaar) | Python | 罗技设备管理，特性大全 | HID++ 特性语义、设备支持表 | GPL-2.0 |
| [ushineko/sanshoku](https://github.com/ushineko/sanshoku) | Go | 多品牌电量读取 | 罗技状态位、SteelSeries 五步长 | MIT |
| [yszyszysz233/2.4G-battery-viewer](https://github.com/yszyszysz233/2.4G-battery-viewer) | Python | 2.4G 外设电量逆向工具 | Endgame / VAXEE / Nordic 参数、标准 HID Usage 列表 | 未核实 |
| [Fan4Metal/mouse_tray](https://github.com/Fan4Metal/mouse_tray) | Python | 鼠标电量托盘 | Razer 90 字节报文结构 | 未核实 |
| [flozz/rivalcfg](https://github.com/flozz/rivalcfg) | Python | SteelSeries 鼠标配置 | 5% 步长、`0x92`/`0xD2` 双命令 | 未核实 |
| [scholzri/rainy75-zmk](https://github.com/scholzri/rainy75-zmk) | JS/Markdown | WOB 驱动逆向 | Evision 三种协议、`0xBE…0xED` 帧、危险命令列表 | 未核实 |
| [sunya0804/logitech_omm](https://sunya0804.github.io/logitech_omm/) | JS (WebHID) | 多品牌板载配置 | Compx 命令表（1/3/4/7/8）、VIA 命令表 | 未核实 |
| [openrazer/openrazer](https://github.com/openrazer/openrazer) | C/Python | 雷蛇设备驱动 | 命令类 / 电池 / 后续 DPI 灯光参考 | GPL-2.0 |
| [libratbag/libratbag](https://github.com/libratbag/libratbag) | C | 多品牌鼠标配置 | 后续 DPI / 按键 / 灯效参考 | 未核实 |
| [torvalds/linux hid-logitech-hidpp.c](https://github.com/torvalds/linux/blob/master/drivers/hid/hid-logitech-hidpp.c) | C | 罗技内核驱动 | 电池状态机、错误处理 | GPL-2.0 |
| [Sapd/HeadsetControl](https://github.com/Sapd/HeadsetControl) | C++ | 耳机控制 | SteelSeries 耳机侧协议 | 未核实 |
| [lihaoyun6/AirBattery](https://github.com/lihaoyun6/AirBattery) | Swift | AirPods / Beats 电量 | BLE 邻近广播的报文布局、翻转位与耳状态语义（按报文重写，未复制代码）；内置 libimobiledevice 通用二进制的来源 | AGPL-3.0 |
| [libimobiledevice](https://github.com/libimobiledevice/libimobiledevice) | C | iOS 设备通信 | `idevice_id` / `ideviceinfo` / `wificonnection` 与运行库（未修改，独立进程调用） | LGPL-2.1-or-later |
| [nikias/comptest](https://gist.github.com/nikias/ebc6e975dc908f3741af0f789c5b1088) | C | Watch companion-proxy 探测 | 读取配对 Watch 的型号、电量与充电位 | 见 gist |
| [tzzs/peri-pilot](https://tzzs.github.io/projects/peri-pilot/) | 未知 | Windows 电量托盘 | 仅确认它支持 `320F:5088`，仓库不公开 | — |

> **许可证提醒**：本项目的协议实现全部是按公开报文重写的，没有直接搬运上述代码。
> 但后续如果要复用具体实现（尤其是 GPL-2.0 的 Solaar / OpenRazer / 内核驱动），
> 必须先确认许可证兼容性，不能直接抄进本仓库。

---

## 5. 未来可扩展的能力与协议入口

| 能力 | 罗技 HID++ | Compx | Evision / VGN | Razer | SteelSeries | VIA / QMK |
| --- | --- | --- | --- | --- | --- | --- |
| DPI 档位 | `0x2201` | 读 Flash `0x08` | packet 配置 | OpenRazer | rivalcfg | — |
| 轮询率 | 查 Solaar 特性表 | Flash | packet 配置 | OpenRazer | rivalcfg | — |
| 按键重映射 | `0x1B00` | Flash | `KeyMapCom` | OpenRazer | rivalcfg | VIA `SET_KEYCODE` |
| 灯效 | `0x8070` / `0x8080` | Flash | `AllDataCom` 灯光命令 | OpenRazer | rivalcfg | VIA custom |
| 板载配置 | `0x8100` | Flash | packet | — | — | — |
| 宏 | `0x1B00` | — | `SetKeyMapCom` | — | — | VIA 宏命令 |
| 休眠 / 省电 | 查特性表 | — | `setSleepTime` | — | — | — |

**优先级建议**：先做罗技 HID++ 的 DPI 和灯效（资料最全、有 Solaar 参考、风险最低），
再做 VIA 键盘（协议公开、无厂商风险），最后才碰需要读 Flash 的 Compx / Evision。

**风险分级**：

- 🟢 只读查询（电量、名称、在线状态）：随时可做
- 🟡 可逆设置（DPI、灯效、休眠）：先确认写入后能回读验证
- 🔴 不可逆 / 高风险（Flash 写入 `0x07`、DFU `0xBE 0xFC`、恢复出厂 `0xBE 0xEE`）：默认不做，必须实机确认

---

## 6. 新增一个设备的流程

1. 先看经审阅的单接收器报告和文字现象：VID/PID、接口 Usage、协议、报告方向／ID／长度、选定槽的读数或类型化失败。没有读数时，区分未查询、不支持和查询失败。
2. 测 2.4G 时确认设备处于目标模式，**并且另一条链路（蓝牙）已断开**。如需核对厂商集合（Usage Page ≥ `0xFF00`）或报告布局，在本地调试，原始描述符和帧不要上传。只使用确认过的只读查询，不发写 Flash / DFU / 恢复出厂命令。
3. 根据类型化现象，在 [ReceiverReplayFixtures.swift](<../tests/BatteryHarborTests/ReceiverReplayFixtures.swift>) 为相关协议与槽位构造定向合成帧或模拟响应。用模拟接收器和时钟复现读取、失败和重试；报告 JSON 只提供定位线索，不发送到硬件，也不是可自动回放的录制文件。
4. 解码必须校验长度、序号回显、命令回显、校验和与取值范围，并补拒绝非法帧的测试。按需在 [ReceiverTable.swift](<../Sources/BatteryHarborCore/ReceiverTable.swift>) 加 profile、在 [Protocols.swift](<../Sources/BatteryHarborCore/Protocols.swift>) 加 codec、在引擎加查询分支。
5. 在获准的测试环境中实机确认，再更新 [兼容性与真机实测](COMPATIBILITY.md)（§3 实测、§4 协议族），如实标注验证程度；改完跑 `./scripts/compat_doc.py --check`。

---

## 7. 踩过的坑

- **蓝牙没断，2.4G 探测全是假阴性**：VGN S99 在蓝牙仍连接时，2.4G 厂商通道对 `0x00–0x20` 全部命令都回 `01 00 FF`；蓝牙断开后 `0x1A` 立即返回电量。测 2.4G 前必须确认蓝牙已断。
- **`channel.rejected` 是粘性状态**：查询 `0x1004` 失败会把整个通道标记为 rejected，导致跳过 `0x1000`（G304 偶发读不到）。要区分「特性不存在」和「槽位没有设备」。
- **报告描述符的 HID 标签**：Logical Maximum 是全局项 tag `0x2`，不是 `0x6`（`0x6` 是 Unit）。写错会导致标准电量字段永远解析不到。
- **键盘形态的 dongle**：主 Usage 是键盘，厂商集合在次级集合里；只按主 Usage 匹配会整个漏掉（VGN S99 一开始连占位行都没有）。
- **占位行要算进 present**：否则 dongle 插着却显示「接收器未连接」。
- **`0x1004` 不是标配**：G304 只有 `0x1000`；两个特性必须都试。
- **SteelSeries 的 0 值**：`(v & 0x7F) - 1` 在 0 时得 −5，是「空应答」不是空电池。
- **罗技 `0x1004` 状态 4** 是慢速充电，不是非法值；`5–7` 才是故障。

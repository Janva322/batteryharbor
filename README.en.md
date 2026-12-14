<p align="center">
  <a href="./docs/assets/hero.png"><img src="./docs/assets/hero.png" width="960" alt="BatteryHarbor main window and dark menu bar panel"></a>
</p>

<h1 align="center">BatteryHarbor</h1>

<p align="center"><strong>Every battery, one harbor.</strong><br>
See battery levels for your keyboard, mouse, AirPods, iPhone, iPad and Apple Watch in the Mac menu bar, alongside brightness and volume controls for external displays.</p>

<p align="center"><sub><a href="README.md">简体中文</a> · English</sub></p>

<p align="center">
  <a href="https://github.com/caigg188/batteryharbor/actions/workflows/macos-ci.yml"><img src="https://github.com/caigg188/batteryharbor/actions/workflows/macos-ci.yml/badge.svg" alt="macOS CI"></a>
  <a href="https://github.com/caigg188/batteryharbor"><img src="https://img.shields.io/badge/GitHub-batteryharbor-181717?logo=github" alt="GitHub"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="https://github.com/caigg188/batteryharbor/releases"><img src="https://img.shields.io/github/v/release/caigg188/batteryharbor?label=release&color=yellow" alt="release"></a>
  <a href="docs/COMPATIBILITY.md"><img src="https://img.shields.io/badge/compatibility-matrix-blue" alt="compatibility"></a>
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT">
  <img src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-lightgrey" alt="universal">
</p>

> **0.9.5** reads macOS accessory battery levels for connected Bluetooth headsets, verified on the Baseus Bowie MC2. The menu bar icon can signal low battery. On macOS 26 and later, the main window, settings, and menu panel use native Liquid Glass with improved contrast over wallpapers.

Three hard rules, enforced in code and in review:

- **Read-only** — it only sends query frames. No firmware writes, no DPI or lighting changes.
- **Local** — no account, no telemetry, no background service. Device state never leaves the Mac.
- **Honest** — a value it cannot read is shown as unknown, never as "not charging"; "code supports it" is never written as "verified on hardware".

## At a glance

<p align="center">
  <a href="./docs/assets/overview.png"><img src="./docs/assets/overview.png" width="820" alt="Overview with the battery ruler, display controls, keyboards, mice and Apple devices"></a>
</p>

The overview brings display controls, keyboards, mice and Apple devices into one window. Each segment of the battery ruler represents one battery-powered device and appears grey when its current level is unknown. Hover over a segment for details.

[Watch the 12-second interface tour](./docs/assets/demo.gif)

## Contents

[What it does](#what-it-does) · [Menu bar panel](#menu-bar-panel) · [Notifications and runtime estimates](#notifications-and-runtime-estimates) · [Performance and footprint](#performance-and-footprint) · [Themes](#themes-and-appearance) · [Install](#install) · [Permissions](#permissions) · [Compatibility](docs/COMPATIBILITY.md) · [Supported protocols](#supported-receiver-protocols) · [Command line](#command-line) · [Limitations](#known-limitations) · [Development](#development) · [Contributing](#contributing)

Three shortcuts:

- "Will my device work?" → [hardware compatibility](#hardware-compatibility) below, or the full matrix (in Chinese) in [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md).
- "Will it even run?" → [Install](#install) and [Known limitations](#known-limitations).
- "I want it to recognise my device" → [file a hardware report](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml). No code needed.

## What it does

**Batteries**

- **2.4 GHz peripherals** — enumerates USB HID receivers and matches a protocol by VID/PID, interface number, Usage Page and report-descriptor shape. Read-only queries only.
- **Bluetooth peripherals and headsets** — accessories can report battery levels through the BLE Battery Service (`0x180F / 0x2A19`). Some Bluetooth Classic keyboards and mice expose a standard HID battery field instead. When regular readings are unavailable, connected headsets can show a single level from macOS accessory power. AirPods and supported Beats models combine macOS readings with proximity advertisements from paired devices to show individual earbud and case levels and charging states. Advertisement readings are current for 15 minutes and stay visible as “last reading” for up to seven days.
- **iPhone, iPad and Apple Watch** — an iPhone or iPad already known to this Mac can report its level over Bluetooth while nearby. The bundled libimobiledevice reads battery level and charging state over USB or a paired Wi-Fi connection. Apple Watch readings come through its paired iPhone, which is named in the device row. Both sources start automatically. Choose Trust on the first USB connection. Last readings are kept for up to 24 hours after a connection drops.
- **Estimated runtime** — Bluetooth and 2.4 GHz peripherals use the same estimate. Supported devices supply their own remaining time. Recognized accessories start with a typical range, then learn from discharge observed on this Mac. The menu panel, list and cards share the result.
- **System battery mapping** — each 2.4 GHz row carries a status badge; the context menu toggles it, publishing the reading to the macOS accessory power list.
- **Low-battery notifications** — when a device drops below the charge-reminder threshold, BatteryHarbor sends a local notification through Notification Center. Toggle it, inspect permission and send a test notification under General → System Notifications. Each device is reminded at most once every 24 hours.
- **Unrecognised receivers still show up** — a placeholder row appears, and [`--receiver-support`](#usb-receiver-support-report) produces a metadata report for a single receiver that can be attached to an issue.
- **Refresh** — 30 min / 1 h / 2 h / 3 h, per device, per group (displays / 2.4 GHz / Bluetooth) or all. Failed 2.4 GHz queries back off from 60 to 120 seconds. Each round allows up to two seconds of query wait; unfinished Logitech probes continue next round, while synchronous calls already inside the driver are not bounded by it.
- **Device management** — rename or delete from the context menu. Deleting an online device allows a rescan; deleting an offline one only comes back on a real reconnect.

**Displays**

- **DDC/CI** — `IOAVService` reads and writes VCP `0x10` (brightness) and `0x62` (volume), with a read-back after every write.
- **Says why it cannot** — distinguishes "Apple Silicon only", "the system exposes no DDC channel" and "no unique port matched", instead of a generic "unavailable".
- **Tolerant of non-standard replies** — padding, truncation and different checksum bases are accepted and flagged by grade; values are never guessed and never clamped. A bad checksum must read the same twice before it is believed.
- **Media keys** — per-display brightness / volume / mute mapping, with optional built-in display sync.

<p align="center">
  <a href="./docs/assets/peripherals-and-display.png"><img src="./docs/assets/peripherals-and-display.png" width="820" alt="Logitech and ROG peripheral batteries and ROG Swift OLED display controls"></a>
</p>

**Interface**

- **Menu bar panel** — the glass background and text adapt to light and dark desktops. The header shows the online device count and charge status above the grouped devices and display controls.
- **AirPods layouts** — the menu panel and main list place left earbud, right earbud and case together at the end of the row. Each percentage sits above its component icon, label and battery bar. In cards, the earbuds share the top row and the case spans the second. AirPods and AirPods Pro have distinct icons. AirPods Max show a single level.
- **Sidebar grouping** — groups devices by connection or type and shows only nonempty groups, ordered by device count.
- **Overview** — a full-width battery ruler; hover a segment to see the device, level and category.
- **Themes and layout** — four theme colours, eight curated colours and the system colour picker, with a live full-window preview; follow system / light / dark; one row per device or one card per device; applied instantly.
- **In-app wallpapers** — four curated images (Morning Mist · pearl satin, Deep Sea · teal glass, Dune · mist over sand, Polar Night · aurora snow, all colour-graded with film grain), or your own JPG / PNG / HEIC with adjustable blur and dimming. Sidebar and text adapt to the wallpaper's actual lightness.
- **Launch at login** — on by default, switchable in General settings.
- **Two page styles** — "preview first" (a live preview window at the top) or "compact" (one line per setting); the choice is remembered.
- **Native menus and shortcuts** — full main menu (About / Settings ⌘, / Services / Hide / Quit ⌘Q), an Edit menu so ⌘X / ⌘C / ⌘V / ⌘A work in the rename field, and a Window menu (⌘W / ⌘M). Left click opens the panel, right click opens the menu.
- **Accessibility** — follows Reduce Motion, Reduce Transparency and Increase Contrast; with increased contrast, white text on theme fills is pushed to 7:1.
- **Local first** — no account, no telemetry, no background service.

<p align="center">
  <a href="./docs/assets/apple-devices.png"><img src="./docs/assets/apple-devices.png" width="820" alt="Left earbud, right earbud and case levels for AirPods 4 and AirPods Pro 3 in cards and in the list"></a>
</p>

[Full device list](./docs/assets/apple-device-list.png) · [Full card view](./docs/assets/main-window-cards.png)

## Menu bar panel

<p align="center">
  <a href="./docs/assets/menu-battery-status.png"><img src="./docs/assets/menu-battery-status.png" width="820" alt="Light and dark panels with the urgent, attention and healthy charge badges"></a>
</p>

[Full light panel](./docs/assets/status-panel.png) · [Full dark panel](./docs/assets/status-panel-dark.png)

The header shows the online and total device counts. The charge badge uses only current readings from online devices. AirPods count as one device at the lowest reported component level. Red shows how many devices are below 20%. If none are below 20%, orange counts those at 20–39%. Green means every current reading is at least 40%. The badge is hidden when no current readings are available.

Device rows show when they were last read, and display rows embed brightness and volume sliders. Rows are not clickable; only "Open main window" leaves the panel.

## Notifications and runtime estimates

**Low-battery notifications** — when a device drops below the charge-reminder threshold, BatteryHarbor sends a local notification through macOS Notification Center. The switch lives under General → System Notifications; the first enable asks for permission, and a test notification can be sent from the same row. Only online devices with a current reading and no charging indication are notified; each device is reminded at most once every 24 hours. Monitoring stops when the app quits, and notifications obey macOS Notification and Focus settings.

<p align="center">
  <a href="./docs/assets/settings-notifications.png"><img src="./docs/assets/settings-notifications.png" width="720" alt="General settings for low-battery notifications, the alert threshold and permissions"></a>
</p>

**Estimated runtime** — A new remote can show a typical range, such as 6–21 weeks. Once measured discharge supports a rate, the row shows a compact connected-time estimate such as “27 d” or “18 h”. Hover for its source and a short observation summary. Each earbud learns independently and the case shows its own charge. Estimates are hidden while the corresponding device is offline or charging. Only 30 days of local discharge summaries are retained. [Model, sources and validation (Chinese)](docs/analysis/peripheral-runtime-estimate.md)

## Performance and footprint

Core Animation drives the HARBOR WATCH bars and the highlight inside a charging battery bar. They pause when the window is hidden, minimized or fully covered. Reduce Motion keeps the indicators static.

Measured on a release build (Apple M4, macOS 27.2.1):

- Menu bar only, no main window: about 0.1–0.3% CPU and ~70 MB resident memory
- Main window visible and idle: about 0.3% CPU
- Main window minimized: about 1.3% CPU

Re-run locally with [scripts/perf_window_cpu.sh](scripts/perf_window_cpu.sh); numbers vary with Mac, window size and device count.

## Themes and appearance

Under Appearance & Themes → Interface Material, follow the system or choose a solid appearance. On macOS 26 and later, the menu bar panel, main sidebar and header actions use native Liquid Glass. Adjust the glass appearance in System Settings → Appearance on macOS 26.1 and later. macOS 14 and 15 use classic materials automatically, and Reduce Transparency selects solid surfaces.

<p align="center">
  <a href="./docs/assets/themes.png"><img src="./docs/assets/themes.png" width="880" alt="Apple device cards in the four built-in themes"></a>
</p>

Themes colour device icons, sliders, toggles and selections. Battery percentages and bars share five solid bands. Levels of 0–19% are red, 20–39% orange and 40–59% yellow. Levels of 60–79% and 80–100% use two shades of saturated green. Each band has light, dark and increased-contrast colours. Numbers and bars have no outlines. When charging, a soft pulse moves left to right along the bar beside a small bolt.

<p align="center">
  <a href="./docs/assets/charging-pulse.gif"><img src="./docs/assets/charging-pulse.gif" width="376" alt="A charging G915 X LIGHTSPEED with the highlight moving along the battery bar"></a>
</p>

<p align="center">
  <a href="./docs/assets/appearance.png"><img src="./docs/assets/appearance.png" width="720" alt="Appearance settings with the live preview, themes and accent colours"></a>
</p>

The four built-in wallpapers are finished images rather than gradients: black level, highlight roll-off and film grain are graded consistently, the two light ones pair with the light UI and the two dark ones with the dark UI, and the sidebar and text adapt to the actual lightness of the image.

<p align="center">
  <a href="./docs/assets/wallpapers.png"><img src="./docs/assets/wallpapers.png" width="880" alt="The same device list on Morning Mist, Dune, Deep Sea and Polar Night wallpapers"></a>
</p>

## Install

### DMG

Download `BatteryHarbor-0.9.5.dmg` and drag the app into Applications. The stable build uses a fixed self-signed certificate and requires you to [allow the first launch in macOS](#if-macos-refuses-to-open-it). The signing identity preserves the Input Monitoring grant across upgrades. [Releases](https://github.com/caigg188/batteryharbor/releases)

> Prefer to build it yourself, or the release you want is not there yet → [build from source](#build-from-source). It takes two or three minutes.

### With Homebrew

```sh
brew tap caigg188/batteryharbor https://github.com/caigg188/batteryharbor
brew install --cask batteryharbor
```

The cask lives in this repository (`Casks/batteryharbor.rb`), so there is no separate tap repository. Upgrading, uninstalling (including `--zap`) and what upstream submission still needs are covered in [docs/HOMEBREW.md](docs/HOMEBREW.md) (Chinese).

### If macOS refuses to open it

The stable build is not notarized by Apple, so macOS blocks the first launch. Pick one of three ways out.

**Through the UI**

1. Double-click BatteryHarbor and dismiss the dialog;
2. Open **System Settings → Privacy & Security** and scroll down to Security;
3. When "BatteryHarbor was blocked" appears, press **Open Anyway** and authenticate;
4. Double-click again and press **Open** in the dialog.

**From the command line** (faster)

```sh
# Move the app into /Applications first, then:
xattr -dr com.apple.quarantine /Applications/BatteryHarbor.app
open /Applications/BatteryHarbor.app
```

The quarantine flag on the downloaded DMG is copied along with the app; removing it stops macOS from checking the bundle. **Only do this for a build you downloaded yourself and trust** — it skips the system's malware check.

**With Homebrew**

```sh
brew install --cask --no-quarantine batteryharbor
```

### Permissions cannot be granted from the command line

macOS does not let any program — including a shell command — tick Input Monitoring or Bluetooth for the user; that has to happen once in System Settings. The command line can only inspect and reset:

```sh
/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor --diagnose-permissions   # 0 granted / 1 denied / 2 undetermined
/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor --reset-input-monitoring  # removes only this app's record
```

The published build is signed with a fixed certificate, so updates keep the grant. A build from source is ad-hoc signed unless you sign it yourself, and an ad-hoc signature changes on every build — see [docs/SIGNING.md](docs/SIGNING.md) (Chinese).

### Build from source

The app targets **macOS 14**. Building it needs **Xcode 26+ (macOS 26 SDK or newer)** and a macOS version that Xcode supports. The app checks for native Liquid Glass at runtime and uses `NSVisualEffectView` and SwiftUI materials on earlier releases.

Release candidates are **universal binaries** (`arm64` + `x86_64`, both slices with a 14.0 deployment target):

| | Apple Silicon | Intel (`x86_64`) |
|---|---|---|
| 2.4 GHz / Bluetooth batteries, menu bar, themes, wallpapers | ✅ | ✅ |
| Display DDC control | ✅ | ❌ Apple Silicon only |

DDC goes through `IOAVService`, a private SPI that only exists on newer systems, and the Apple Silicon display stack. On Intel the app runs normally and the display page says "Apple Silicon only" instead of pretending the feature is missing.

CI runs on three runners: `macos-26` (arm64, primary), `macos-15` (the oldest hosted system — launch and snapshot coverage for the material fallback) and `macos-26-intel` (x86_64). There is no hosted macOS 14 runner, so 14.0 is covered only by the deployment target, the weak-linking gate and this checklist — that is not the same as having run on macOS 14.

```sh
git clone https://github.com/caigg188/batteryharbor.git
cd batteryharbor
swift test
./build.sh
open build.noindex/BatteryHarbor.app
```

Install into `/Applications`:

```sh
ditto --noextattr --norsrc build.noindex/BatteryHarbor.app /Applications/BatteryHarbor.app
xattr -cr /Applications/BatteryHarbor.app
```

### Build a release candidate DMG

Release candidates are for verification only. They are **not** the published stable build above.

```sh
CODE_SIGN_IDENTITY=- RELEASE=1 ./package-swift.sh release
```

Only after verification does the script atomically add a candidate directory under `release`, containing a DMG of the same name and a `SHA256SUMS`. It never overwrites an existing directory or published package. `RELEASE_OUTPUT_DIR` takes an absolute output path. Candidates are ad-hoc signed by default, or signed with a self-signed certificate when `RELEASE_SIGN_IDENTITY` is set — that is how the published build is signed. Neither mode notarizes, tags or creates a GitHub release, and neither touches Apple credentials.

The [macOS Release Candidate](<.github/workflows/release-candidate.yml>) workflow runs manually on `main` only and stores a temporary Actions artifact stamped with the commit SHA. Real distribution needs separate approval: Developer ID signing with Hardened Runtime, notarization, stapling, checksums recomputed over the final bytes, and the actual release. See the [release candidate guide](<docs/RELEASE-CANDIDATE.md>).

## First launch

1. The app lives in the menu bar and opens the overview on first launch. Close the main window and the menu bar icon opens the panel. With no current readings it shows "no readings yet"; cached values and displays are excluded from the average.
2. **Ask for permissions only when needed** — 2.4 GHz receivers and Bluetooth Classic HID battery readings use Input Monitoring. Bluetooth Low Energy readings use the separate Bluetooth permission. Accessibility is only used for display media-key forwarding; adjusting brightness or volume by hand does not need it. Check state under General settings → Permissions.
3. To get 2.4 GHz levels into the system battery menu, turn on **mapping** for that device. When the menu bar is filtered to "online only", hidden records can be shown temporarily; the filter is restored when the panel closes.
4. Displays need **DDC/CI** enabled in their OSD menu, and are happiest on a direct HDMI / DisplayPort / USB-C connection. Brightness and volume are confirmed separately, and a slider only shows a value when its control is available.
5. For media keys, enable **media keys and brightness sync** on the display, then press "Authorize shortcuts…" to grant Accessibility.

Permission state can be inspected without prompting:

```sh
/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor --diagnose-permissions
# inputMonitoringAccess: 0 = granted, 1 = denied, 2 = undetermined
# adHocSigned: whether this build is ad-hoc signed
```

## Permissions

| Permission | When it is needed | What it is for |
| --- | --- | --- |
| Input Monitoring | 2.4 GHz receivers and Bluetooth Classic HID devices | Querying a receiver or reading its standard HID battery field |
| Accessibility / Device control | Display media-key mapping | Installing a `CGEvent` tap and forwarding brightness / volume / mute |
| Bluetooth | Scanning BLE batteries | Reading the Battery Service |
| Notifications | Turning on low-battery notifications | Delivering local alerts through Notification Center |
| Login item | Turning on "launch at login" | `SMAppService` registration |

> macOS ties the Input Monitoring record to **the code signature that asked for it**. The published build uses a fixed certificate, so updates are fine; an **ad-hoc** build (CI, and `./build.sh` without a certificate) gets a new signature every time it is rebuilt: the switch in System Settings stays on, yet the app is still denied. Fix it under General settings → Permissions → Input Monitoring with **Reset and re-authorize…**, or run `BatteryHarbor --reset-input-monitoring` — it only removes this app's own record. `./build.sh` prefers an Apple Development certificate when one exists, precisely so the grant survives rebuilds.

## Hardware compatibility

**14** test reports cover **11** devices, including the Baseus Bowie MC2. The compatibility matrix lists receiver IDs where relevant, test conditions, and reported readings. [Compatibility matrix (Chinese)](docs/COMPATIBILITY.md)

Tested so far: Logitech PRO X Wireless / G304 / MX Master 3S, ATK A9 Pro, VGN S99, Keychron K3 Max, PMO80, MCHOSE K87 V3, Xiaomi Bluetooth voice remote, and a VX2457-2K-PRO display (DDC brightness and volume).

**Anything not listed has not been verified on hardware** — code support is not the same as working. That includes your device, most likely, and it is easy to change: [file a report](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml), ten minutes, no code. A "cannot read it" result is just as useful as a success — it saves the next person the same experiment.

Known blind spots:

- QMK-family 2.4 GHz keyboards (NuPhy / iQunix / Akko / Ducky / Varmilo / MelGeek), Corsair Slipstream, HyperX, and 2.4 GHz gamepads or flight sticks.
- Bluetooth Classic mice and keyboards without a standard HID battery field, and BLE peripherals that do not expose `0x180F`.
- Devices that are paired but not connected.
- DDC on Intel Macs, and usually through docks, KVMs or DisplayLink.
- macOS 14 has not been tested on real hardware.

## Supported receiver protocols

**"Supported" means a decoder exists in code, not that it has been verified on hardware.** Real-device results are in [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md).

| Protocol family | Devices |
| --- | --- |
| Logitech HID++ 2.0 | LIGHTSPEED / Unifying / Bolt; PRO X Wireless, G304, G502, MX Keys, MX Master and more |
| Compx | ATK / VXE, Pulsar, VGN Dragonfly, Teevolution, Corsair SABRE v2 PRO, Hitscan Hyperlight |
| Evision platform | VGN S99, ATK V75X, and CIDOO / IQUNIX / Ajazz / EPOMAKER sharing `0x320F` |
| Razer HyperSpeed | BlackWidow V3/V4, DeathStalker V2 Pro, Viper V2/V3/V4, DeathAdder V3/V4, Basilisk V3, Cobra Pro / HyperSpeed |
| SteelSeries | Aerox 3 / 5 / 9 Wireless, Prime series |
| Keychron | Link dongle (K3 Max reports link state only, no battery), Ultra-Link 8K |
| PMO / WOBKEY | PMO80 (`36b0:3002`, PMO HUB `0xAA/0x10/0x30/0x11`) |
| AULA | F75 keyboard, SC580 mouse |
| MCHOSE | K87 V3, L7 / M7, A7 V2 Ultra, A5 Pro Max |
| ASUS ROG | Azoth series, Falcata, Strix Scope II 96, Harpe II Ace / Extreme |
| Glorious family | Model O Wireless, LAMZU Maya X 8K, WLmouse Beast X |
| YJX / XUNSHE | Xunsheng mice |
| Endgame Gear | XM2w / OP1W wireless receiver |
| VAXEE / ZYGEN | wireless series (including 4K receivers) |
| Nordic | generic 2.4 GHz receivers with VID `0x1915` |
| Standard HID battery | receivers whose descriptor declares a single-byte Feature battery field; replay-verified, no hardware coverage yet |

Matching rules and per-model details are in [docs/PROTOCOL-REFERENCE.md](docs/PROTOCOL-REFERENCE.md) (Chinese).

Device recognition is **data**: one record in `Devices/*.devices` is one match rule (VID/PID, interface number, Usage Page, report-descriptor shape assertions), validated by `scripts/device_registry.py` and compiled into the binary. Adding a model on an existing protocol usually takes 4–8 lines — see [CONTRIBUTING](CONTRIBUTING.md#加一款设备) and [docs/DEVICE-REGISTRY.md](docs/DEVICE-REGISTRY.md).

**Same brand does not mean the whole family works**: the ATK V75X 31-byte frame, VGN Dragonfly and VXE R1 exist in code plus tests only.

## Command line

### USB receiver support report

`--receiver-support` collects a report for one USB receiver at a time. It never scans BLE or DDC. Logitech `046d:c53f` as an example:

```sh
APP=/Applications/BatteryHarbor.app/Contents/MacOS/BatteryHarbor

"$APP" --receiver-support list                                    # candidate VID:PID and how many of each
"$APP" --receiver-support preview 046d:c53f                       # metadata for this one receiver, stdout only
"$APP" --receiver-support preview 046d:c53f 1                     # add a slot to attempt a read-only query
"$APP" --receiver-support export receiver-report.json 046d:c53f 1 # review the JSON, then decide to save
```

- `list`, and `preview` / `export` without a slot, never open a HID interface. If the candidate list does not contain your receiver, pass a known VID:PID directly. When several receivers share a VID:PID, or the physical one cannot be told apart, the tool refuses to guess — unplug the others and try again.
- Without a slot only metadata is collected. With a slot it attempts the existing read-only battery query: Logitech uses `1`…`6` and queries only that slot; other single-device protocols use `0`. Unknown protocols, or interfaces that cannot be verified, get metadata only. When several interfaces match, omit the slot — the tool will not pick one.
- `preview` writes to stdout only. `export` collects the same data and shows the exact JSON before writing; a file is created only after you type `yes`. The confirmation governs the write, not the collection. `export` never overwrites and never uploads.

The report contains only version information, Input Monitoring state, VID/PID, interface number and Usage Page / Usage, protocol, the logical maximum of a standard HID battery field, report IDs and payload bits per direction, and the reading or typed failure for the chosen slot. It contains no device names you chose, serial numbers or UUIDs, IORegistry IDs or USB addresses, paths, timestamps, raw descriptors, other peripherals or raw frames.

### Device recognition diagnostics

Read-only: enumerates HID interfaces without opening them or sending a frame.

```sh
BatteryHarbor --probe decide          # per interface: which record matched, and the first condition it missed
BatteryHarbor --probe list            # the whole device table compiled into the binary
BatteryHarbor --probe explain --record compx.pulsar
```

When a device is not recognised, `--probe decide` output can go straight into an issue.

### Local debugging (output is not shareable)

These still work locally. **Do not paste the output of `--dump`, `--hid` (including `--hid --descriptors`), `--ble`, `--apple`, `--idevice`, `--probe`, `--ddc` or `BB_DEBUG` into a public report** — it can contain full device information, identifiers, descriptors or raw frames.

```sh
"$APP" --version                  # version
"$APP" --dump 12                  # wait 12 seconds, print a device snapshot as JSON
"$APP" --hid                      # enumerate HID interfaces and recognition results
"$APP" --hid --descriptors        # also print the full HID report descriptors
"$APP" --ble 8                    # list GATT services and readable characteristics of connected BLE devices
"$APP" --apple                    # show known Apple devices, audio and personal-device allowlists, and USB / Wi-Fi bridge availability
"$APP" --idevice                  # run one USB / Wi-Fi / Watch poll and print the parsed readings
"$APP" --keychron                 # Keychron Link receiver, read-only
"$APP" --pmo                      # PMO80 2.4 GHz receiver battery probe
"$APP" --ddc                      # displays, DDC channels and IORegistry details
"$APP" --probe                    # Logitech per-slot feature table and raw replies
"$APP" --diagnose-permissions     # permission state
```

To watch raw HID frames locally: `BB_DEBUG=1 "$APP" --dump 5 2>hid.log`. Current builds no longer write `diagnostics.json`, and never read, migrate or delete an old one — do not share files left by older builds.

## Known limitations

- **Working in a preview is not the same as being compatible.** A protocol with code and tests can still be rejected by a firmware difference.
- **Peripherals sleep.** No reply does not mean disconnected. The engine keeps the last reading; an explicit offline reply or unplugging the receiver withdraws the system mapping, and a cached value is never republished before a fresh reading.
- **DDC is not always passed through.** Some Mac HDMI ports, docks, KVMs and DisplayLink do not carry DDC, and HDR can lock brightness. Controls disable themselves when it fails.
- **Displays are matched by identity** — UUID, EDID model / serial and IORegistry location; when that is ambiguous the control is disabled.
- **DDC only uses the Apple Silicon display stack** — `IOAVService`, a private SPI routed through `DCPAVServiceProxy`. On Intel Macs batteries and Bluetooth work normally and display control is unavailable with a reason. A future macOS may remove the SPI; the app will then say so rather than fail silently.
- **macOS 14 has not been run on hardware.** Both Mach-O slices target 14.0 and CI covers macOS 15 and 26, but 14.0 is only covered by the deployment target and the weak-linking gate.
- **Bluetooth is read-only** — it does not participate in system battery mapping and does not fake a charging state.
- **The iPhone / iPad Bluetooth path depends on system-known devices and advertisements** — only personal devices already listed by `system_profiler` are connected; if the device is not advertising or not nearby, the last reading stays and nothing is guessed.
- **USB / Wi-Fi / Watch reads require the device to trust this Mac** — the first USB connection needs "Trust" on the iPhone; the Watch is read through its paired iPhone, so it cannot refresh while that iPhone is away from both USB and Wi-Fi.
- **libimobiledevice is an optional bundled component** — about 12 MB, LGPL-2.1-or-later. Without it, only the USB / Wi-Fi / Watch path is unavailable; everything else keeps working.
- **The Keychron K3 Max only reports battery over BLE** — its 2.4 GHz receiver confirms the link, but the stock firmware has no battery report.
- **Low-battery notifications depend on the refresh interval and a running app** — BatteryHarbor stops monitoring after you quit; 2.4 GHz alerts can lag by one automatic refresh cycle, and Notification or Focus settings can suppress them.
- **Disconnect Bluetooth before testing 2.4 GHz** — while the same device keeps a Bluetooth link, the vendor channel often answers with error frames only.

## Development

```sh
swift test
```

The default suite needs no peripherals and no permissions. HID replay tests run the real engine against a simulated receiver and clock, covering recognition, queries and snapshots without touching the host's devices. Integration tests that change system power sources are skipped by default; see [CONTRIBUTING](CONTRIBUTING.md#开发环境) for how to run them.

macOS CI runs the same steps on three runners — `macos-26` (arm64, primary), `macos-15` (oldest hosted system, which also covers the material-fallback snapshots) and `macos-26-intel` (x86_64) — plus two static gates: the architecture slices must match, and the macOS 26 symbols must still be **weakly linked** (a hard link crashes on older systems at launch).

Two offscreen diagnostics are worth running after theme or UI changes:

```sh
APP=build.noindex/BatteryHarbor.app/Contents/MacOS/BatteryHarbor
"$APP" --contrast-audit          # four themes × light/dark × 4.5:1 and 7:1, non-zero exit on failure
"$APP" --snapshot-demo out.png --scene first-use --theme lagoon
```

```text
Package.swift                     SwiftPM manifest (macOS 14+, Swift 6)
Sources/BatteryHarborCore/        no UI, testable on its own: engine, protocols, HID, DDC, displays, Bluetooth, preferences, policy
Sources/BatteryHarbor/            process shell and SwiftUI: menu bar, main window, panel, themes, snapshot tools
tests/BatteryHarborTests/         default tests and opt-in host integration tests
Assets/                           app icon, menu bar icon, device glyphs
Sources/BatteryHarbor/Resources/  built-in wallpapers (SwiftPM resource, copied into Contents/Resources when packaging)
Devices/                          device table: one record = one match rule
scripts/                          device table generation and checks, compatibility-doc check, release candidate
docs/                             compatibility, protocol reference, device table design, brand, screenshots
```

Conventions: Core contains no UI, and protocols and policy must be testable without hardware. Every device reply must be validated for length, ID, sequence / checksum and value range. Every DDC write must be read back. No network requests, telemetry, accounts or background services.

Screenshots are rendered offscreen by the app from `DemoData.swift`; re-run them with `--snapshot-demo` / `--snapshot-panel-demo`.

## Contributing

What is most needed is not code but **hardware data** — a device nobody has tested is a useful report.

| I want to | Start here | What it takes |
| --- | --- | --- |
| Report whether my device reads | [Hardware report](https://github.com/caigg188/batteryharbor/issues/new?template=device-test.yml) | Model, macOS version, one symptom; about 10 minutes |
| Report a bug | [Bug report](https://github.com/caigg188/batteryharbor/issues/new?template=bug_report.yml) | Version, steps, permission state |
| Get a model recognised | [CONTRIBUTING.md](CONTRIBUTING.md#补兼容协议) | On an existing protocol, usually 4–8 lines |
| Change code or docs | [CONTRIBUTING.md](CONTRIBUTING.md) | `swift test` passing |

Results land in [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md), and CI checks that document against the device table — "verified in the table, missing from the docs" fails the build. Negative results are collected too: they save the next person the experiment.

The contribution guide and the issue templates are written in Chinese; English reports are welcome and will be answered in English.

By participating you agree to the [Code of Conduct](CODE_OF_CONDUCT.md).

## Credits

- <a href="https://linux.do/"><img src="./docs/assets/linux-do.svg" width="16" alt="linux.do"></a> [linux.do](https://linux.do/)
- [rivalcfg](https://github.com/flozz/rivalcfg)
- [sanshoku](https://github.com/ushineko/sanshoku)
- [2.4G-battery-viewer](https://github.com/yszyszysz233/2.4G-battery-viewer)
- [deviceBridge](https://github.com/zjyg1993/deviceBridge)

## License

[MIT](./LICENSE)

---

<p align="center"><sub>Every battery, one harbor.</sub></p>

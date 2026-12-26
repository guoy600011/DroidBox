# DroidBox — Apple Silicon 原生免费安卓虚拟机

专为 **macOS（Apple Silicon ARM64，macOS 14+）** 打造的**完全免费、无广告、无订阅、开源可控**的原生安卓虚拟机桌面应用（Swift / SwiftUI 原生开发）。

---

## 核心特性

1. **最新系统 + 国内免梯直连部署**
   - 默认支持最新官方稳定版 **Android 17 (API 37.2) 纯净无谷歌 AOSP（arm64-v8a）**，并可在 Android 16 / 15 / 14 与 GMS / Play Store 镜像间自由切换。
   - **免装 Android Studio / Homebrew / sudo**：应用内一键通过清华 TUNA 与腾讯云 Android SDK 镜像直连下载便携版 Temurin JDK 21、命令行工具、ADB、HVF + Metal 硬件加速虚拟化引擎与系统镜像（所有运行时数据隔离存放在 `~/Library/Application Support/DroidBox/`）。
   - **开机国内本地化优化**：自动配置简体中文（`zh-CN`）、北京时间（`Asia/Shanghai`）、阿里云 NTP 与国内联网检测地址（`connect.rom.miui.com/generate_204`），消除国内网络 Wi-Fi 感叹号。
   - 支持挂载第三方开源 `system.img` / GSI 系统镜像。

2. **严格真机手机身份 & 硬件级模拟**
   - 默认标准旗舰手机规格（**1080×2400 @ 440 DPI，sw393dp** 或 **720×1600 @ 320 DPI，sw360dp**），严格低于 Android 600dp 平板判定阈值，告别“平板误判”。
   - 完整启用 GSM 蜂窝基带、国内虚拟 SIM 卡运营商（支持中国联通 / 移动 / 电信 / 广电 / T-Mobile）、陀螺仪/加速度传感器、自然非满电电量，以及**纯硬件无 `mock` 标记 GPS**（支持中文地址自动解析 + 中国大陆 GCJ-02 → WGS-84 纠偏）。
   - 内置「一键验证真机手机身份」检测与横竖屏手机切换。

3. **多开分身 + 隐私沙箱 + 后台常驻**
   - 一键秒级克隆多开分身（自动分配独立端口互不冲突）、多开窗口一键平铺。
   - **隐私沙箱启动（阅后即焚）**：基于纯净基线快照启动，关闭后自动销毁一切写入痕迹，支持一键断网离线隔离、随机化 Android ID、原生 `appops` 隐私权限防火墙。
   - **后台驻留**：点击主控制台红叉仅隐藏控制台窗口，虚拟机在后台持续运行；通过 Dock 图标或右上角菜单栏 DroidBox 状态图标随时呼出，按 `Cmd+Q` 退出时会二次确认并安全落盘关机。

4. **内置应用搜装、定制桌面与本地 HTTPS 流量诊断**
   - **免梯应用搜索安装**：实时搜索国内主流应用（拦截捆绑包，仅解析纯净本体直链）与 F-Droid 开源应用（清华源加速），一键静默安装；支持拖拽本地 APK 安装与文件互传。
   - **本地可视化 HTTPS 抓包诊断**：纯本地运行的零依赖 TLS 诊断代理（首次开启时在本地现场独立生成根 CA 证书，支持免重启挂载与强证书绑定 SSL Pinning 自动透传防断网，停止自动还原手机网络）。
   - **配套开源安卓组件**：内置零广告轻量无抽屉桌面 **DroidHome**（源码见 `DroidHome/`）与边缘拉伸消除模块 **DroidBounce**（源码见 `DroidBounce/`）。

5. **低延迟手游键鼠映射**
   - 直连虚拟机控制台 TCP 端口发送原生 Linux MT-B 多指触控协议，支持 **WASD 8 方向平滑走位 + 多技能并发 + 连点器**，内置原生透明悬浮摆键层。

6. **本地 AI Agent 双模操控接口（默认关闭 · 强 Token 鉴权）**
   - 专为 AI 助手（Muse、OpenClaw、MCP、自定义自动化脚本）打造：左侧「AI 操控接口」页可一键开关服务，默认仅绑定 `127.0.0.1` 并自动生成 64 位随机 Bearer Token（支持可选局域网绑定、实时审计日志与一键复制接入文档）。
   - **双模协同**：主控走原生 `uiautomator` 控件结构树（`GET /v1/ui-tree`，附带每个按钮中心坐标，后台操作不抢鼠标），复杂页面无缝切高清视觉截图（`GET /v1/screenshot`，支持 PNG/JPEG/Base64 压缩且免 macOS 录屏权限）；内置 3.2KB 纯反射 `clip_bridge.dex`（源码见 `DroidHome/src/com/droidbox/home/ClipBridge.java`）实现 Android 10–17 原生中文与 Emoji 输入。

7. **自动检查更新 + 可选增强扩展 + 内置问题反馈**
   - **GitHub Releases 自动更新**：启动时静默检测新版本（也支持菜单栏或左下角版本号手动检查），支持 SHA256 完整性校验、运行中虚拟机保护、原子替换与自动重启升级。
   - **可选增强扩展一键安装**（位于「系统镜像中心」）：按需从上游官方 GitHub Releases 实时拉取 **scrcpy**（自动封装为正规签名的 `DroidBoxDisplay.app` / `com.droidbox.display`，消除 macOS 录屏与视觉工具拦截）与 **Magisk**（`topjohnwu/Magisk`，GPLv3，自动修补对应 API 内核 `ramdisk` 并保留原版备份）。
   - **问题反馈与脱敏日志打包**：应用左下角「问题反馈 / 上传日志」（及菜单栏 `帮助 → 问题反馈与上传日志…`）可一键收集环境信息、应用日志、ADB/logcat 与可选截图，**自动脱敏本机用户名与凭据**并生成 `.zip` 诊断包，直达 GitHub Issues 提交。

---

## 安全与隐私说明

- **100% 本地运行，零后台遥测**：DroidBox 不会连接任何作者个人电脑或私有服务器，也不包含任何内置 API Token、云端密钥或预置 CA 私钥。
- **独立本地证书**：使用流量抓包功能时，CA 密钥与证书由你本机 `/usr/bin/openssl` 在 `~/Library/Application Support/DroidBox/certs/` 下现场独立生成，仅用于你本机的本地调试。
- **全部组件开源可审**：仓库内预编译的 `Resources/DroidHome.apk` 与 `Resources/DroidBounce.apk` 均提供完整对应的 Java 源码。

---

## 安装与使用

### 方式一：下载预编译 Release（推荐）

1. 前往 [Releases](https://github.com/guoy600011/DroidBox/releases/latest) 下载最新 `DroidBox-v*-arm64.zip`（如 `DroidBox-v1.4.0-arm64.zip`）。
2. 解压后将 `DroidBox.app` 拖入 `/Applications/`（应用程序）目录。
3. 由于本开源项目采用本地 Ad-Hoc 签名（未购置 Apple Developer 商业公证证书），首次打开前请在终端执行一次以下命令解除 macOS 隔离标记：
   ```zsh
   xattr -dr com.apple.quarantine /Applications/DroidBox.app
   ```
4. 双击打开 `DroidBox`，点击顶部「一键部署」即可自动下载引擎与最新 Android 17 纯净真机镜像。

### 方式二：从源码编译运行

环境要求：Apple Silicon Mac（M1/M2/M3/M4）、macOS 14.0+、已安装 Xcode Command Line Tools（`xcode-select --install`，无需完整 Xcode）。

```zsh
git clone https://github.com/guoy600011/DroidBox.git
cd DroidBox

# 编译并打包原生 macOS 应用包
./scripts/build_app.sh

# 启动应用
open dist/DroidBox.app
```

---

## 可选依赖说明

- **核心虚拟机与镜像下载**：需要 macOS 自带 `/usr/bin/python3`（若全新 Mac 未装 Command Line Tools，首次调用时系统会提示一键安装）。
- **流量诊断与抓包**：依赖本机已安装 `Node.js`（如未安装仅抓包页提示，不影响虚拟机所有其他功能）。
- **无侧栏纯净手机窗口 & Magisk Root（可选扩展）**：在左侧「系统镜像中心」底部提供一键安装按钮，按需从官方 GitHub Releases（`Genymobile/scrcpy` / `topjohnwu/Magisk`）下载到本机数据目录；未安装时默认使用原生模拟器窗口与无 Root 纯净系统，不影响核心功能。

---

## 问题反馈

使用中遇到任何问题，推荐使用以下方式反馈：
1. 在 DroidBox 左下角点击 **「问题反馈 / 上传日志」**，一键生成自动脱敏的 `.zip` 诊断日志包并跳转至本仓库 [Issues](https://github.com/guoy600011/DroidBox/issues) 拖入上传。
2. 或直接在 GitHub [New Issue](https://github.com/guoy600011/DroidBox/issues/new/choose) 提交问题描述。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。

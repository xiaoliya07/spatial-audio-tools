# App 独立运行验证

验证日期：2026-10-14。版本：1.5.5。程序构建对应 Git 提交 `ab1e003`。

验证对象：`build/Spatial Audio Tools.app`。测试设备为 Apple Silicon，macOS 27.0.1。

## 结果

App 及其解码器已打包为可独立运行的应用；运行时不需要 Xcode、源码目录、原 eac3decode 应用、Homebrew、外部 FFmpeg 或外部 .NET。

- 检查了包内 126 个 Mach-O 文件，没有指向系统目录之外的绝对动态库依赖。
- 包内符号链接没有跳出 App；主程序仅链接 macOS 系统库。
- 将完整 App 复制到项目目录之外、包含中文和空格的临时目录，用 LaunchServices 启动并确认对应副本进程持续运行。
- 四个引擎在该副本中完成真实解码。解码进程禁止网络访问，以及读取原项目、原 eac3decode 目录、Tool-main、Homebrew 和 `/usr/local`；运行环境移除了外部动态库、GStreamer 和 .NET 配置。
- 输入是 EASY.m4a 的独立短片段；复制输入时没有转码。各输出均为 48 kHz、3.04 秒，能够被包内 FFmpeg 完整读取并计算音频电平。

| 引擎 | 输出 |
| --- | --- |
| Dolby Reference Player | 12 声道，32 位整数 PCM |
| Cavern | 12 声道，24 位整数 PCM |
| OpenJOC | 21 轨 ADM BWF，24 位整数 PCM |
| 公开规范 Dolby 实验实现（SpecJOC） | 16 轨 ADM BWF，24 位整数 PCM；使用应用兼容模式 |

此次独立运行验证生成的记录包括 `build/MaterialPreview/standalone-audit.json`、`standalone-runtime-results.json` 和 `standalone-*.log`。

## 运行条件与验证范围

- 主程序是 **arm64**，当前包面向 Apple Silicon Mac，不是 Intel 通用版。
- Dolby Reference Player 内核、GStreamer 和包装程序是 **x86_64**；在 Apple Silicon 上使用此引擎需要 **Rosetta 2**。测试在安装 Rosetta 2 的 Apple Silicon Mac 上通过。Cavern、OpenJOC 和 SpecJOC 是原生 arm64。
- Info.plist 声明最低 macOS 14.0；本次实测系统为 27.0.1，没有在 macOS 14 或另一台电脑上实测。
- 当前构建不是 Developer ID 签名、公证后的发布包。运行验证时 Gatekeeper 处于禁用状态，因此本次启动成功不能证明另一台启用 Gatekeeper 的 Mac 会直接允许首次打开。
- 上述验证覆盖独立启动、资源依赖和代表性解码，不代替所有音频文件、系统版本及全部 UI 功能的完整兼容性验证。

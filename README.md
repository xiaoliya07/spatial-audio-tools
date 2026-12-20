# Spatial Audio Tools — eac3decode Xcode 移植

此工程移植自 `/Users/lichongxuan/Desktop/eac3decode`，使用原项目的 SwiftUI 页面、ConversionModel、PlaybackModel 和真实引擎。上一版简化实现已移除。原 Desktop 工程未改动。

## 目录与验证入口

- `Spatial Audio Tools/` 由 Xcode 自动同步。移动 Swift 文件时，同步检查 `script/` 中独立编译的测试源文件列表。
- `EngineSources/` 保存引擎源码和补丁，`EngineRuntime/` 保存随应用分发的依赖，运行 `python3 script/verify_runtime.py` 校验。
- `Tests/` 保存测试和样本，`script/` 保存执行入口。无需音频样本即可运行 `./script/playback_slider_values_test.sh`。
- `build/` 包含本地应用、可选的 SpecAC4 后端和测试输出。清理前逐项核对备份和测试数据。需要重建 SpecAC4 时先运行 `bash EngineSources/Sources/SpecAC4/build_backend.sh`，再构建应用。

## 构建与运行

打开 `Spatial Audio Tools.xcodeproj`，选择 `Spatial Audio Tools` → My Mac → Run，或：

```sh
./script/build_and_run.sh --build  # 仅构建并同步应用
./script/build_and_run.sh
./script/build_and_run.sh --verify
./script/smoke_test.sh "/path/to/Atmos.m4a"
./script/playlist_test.sh
./script/adm_monitor_test.sh
python3 script/verify_runtime.py
```

要求 Apple Silicon Mac、macOS 14+、Xcode。Dolby helper 和 DRPCore 使用原项目的 x86_64 内核，需要 Rosetta 2；CavernRenderer 和 OpenJOC 为 arm64。普通 Xcode 构建不需要 .NET SDK 或另行下载引擎。脚本会将最新构建同步到项目的 `build/Spatial Audio Tools.app` 并从这里启动；Xcode 中间产物仍保存在 `/tmp/SpatialAudioTools-build/Build/Products/`。

在「Dolby Atmos 解码」的「ADM BWF 重构引擎」菜单中，依次提供 Cavern、OpenJOC、杜比JOC、杜比JOC兼容模式、MacindecodeAC4、杜比A-JOC。杜比A-JOC 在同页打开 Dolby AC-4 设置，可从处理队列或播放列表选择 AC-4 文件，查看横向呈现关系，并导出 PCM 或 ADM BWF。

## 移植范围

- 播放 Atmos、渲染 Atmos、重构 ADM、渲染 ADM，保留原处理逻辑。
- 普通音频使用源声道播放：立体声对应 L／R，多声道按文件头布局与解码顺序映射，不扩充声道；未标记布局时显示声道编号。支持电平、M/S、空间视图及真实进程日志。测试：`./script/channel_audio_playback_test.sh`，可传入一个 Atmos 文件同时验证对象格式识别。
- 播放列表采用原生右侧 inspector，可展开、收起和调整宽度；支持点击添加或拖入文件/文件夹，显示嵌入的标题、歌手、封面和时长，右侧删除按钮仅移除队列条目。
- 点击播放条封面进入全窗口播放：左侧大封面与播放控制，右侧同步歌词或播放列表，背景从当前封面提取配色。可切换空间视图，按 Esc 或收起按钮返回原页面；共用歌曲、进度和音量。
- 侧栏底部的“主题色”按钮提供跟随系统及 8 种预设颜色，选择自动保存，统一应用到侧栏图标、页面控件、播放栏和展开的监视器。
- Dolby Reference Player、Cavernize、OpenJOC，保留原引擎限制和选项。
- 原扬声器布局，包括 5.1、7.1.4、9.1.6 和 OpenJOC 22.2。
- 流式多声道 PCM 解码、真实输入声道电平、M/S 控制、系统设备立体声折叠监听。
- 解码页的 3D 对象监视器支持 Cavern／OpenJOC，解析重构 ADM 元数据与真实对象 PCM。默认音频输出跟随扬声器布局；电平表 M/S 操作自动切到扬声器布局；对象列表 M/S 操作自动切回 ADM BWF。扬声器布局设备输出补偿 10 dB，音量范围为 0–200%，吸附到 0%、100%、200%。播放与暂停期间可以直接更换扬声器布局，保留歌曲和播放位置。监视器与音频使用同一个消费采样计数，同步暂停、缓冲和定位。对象列表包含实时 XY 平面投影；“显示 object 编号”默认关闭，开启后编号始终保持在球的屏幕上方。布局说明页保留固定扬声器球。
- 音轨检查、JOC 文件筛选、批处理、取消、重试、日志、覆盖确认。
- Dolby Atmos 解码页采用左右两列设置，统一选择多声道 WAV/CAF、指定声道单独 WAV 和 ADM BWF，可组合导出；扬声器渲染与 ADM 重构分别选择引擎。保留输出校验、覆盖确认与失败／取消清理。

OpenJOC 默认优先准备前 15 秒；跳转到尚未解码的位置或切回 OpenJOC 时，优先段覆盖当前播放位置，再与完整解码合并。播放栏在进度条上悬停时显示对应位置的时间，移动鼠标不会触发音频跳转。

3D 对象监视器新增 `Dolby` 选项，使用 `EngineSources/Sources/SpecJOC` 的独立 Swift E-AC-3/JOC/OAMD → ADM BWF 实现，不调用其他 ADM 引擎。它依据公开规范编写，属于实验实现，并非杜比官方 SDK 或认证解码器。默认严格检查；EASY 文件需明确开启旁边的“兼容模式”，仅允许缺失 `codecdatae` 的特定差异。先提供前 15 秒的真实 ADM 与对象 PCM，随后合并整曲，保留对象电平、LFE、M/S 和同一消费采样时钟。扬声器 PCM 渲染引擎仍单独选择。Xcode 构建时自动从 Swift 源码编译并打包此引擎。独立链路验证使用 `script/spec_joc_test.sh`、`script/spec_monitor_test.sh` 和 `script/spec_playback_test.sh`；支持范围与限制见 `EngineSources/Sources/SpecJOC/README.md`。

`Spatial Audio Tools/` 保存 Swift 应用源码。`EngineRuntime/` 保存完整引擎及动态库、许可证、图标，已纳入 Git。Xcode 的 Stage Audio Engines 阶段通过 `script/stage_runtime.sh` 将它们复制到原模型使用的 bundle 资源位置；关键运行资源缺失会直接导致构建失败。`EngineRuntime.sha256.json` 可用于核对运行资源是否完整。

`EngineSources/` 保存原 CavernRenderer、Dolby helper、Cavern 源码及 OpenJOC 补丁说明。`script/rebuild_engines.sh` 可使用 .NET NativeAOT SDK 重建 CavernRenderer 和 clang 重建 helper，结果放在 `build/engines/`，不自动覆盖已验证运行资源。OpenJOC 和 Dolby 专有核心沿用原项目分发版本及其许可证。

对象可视化的 Cavern 接口每约 0.25 秒提交 ADM XML 与对象 PCM。OpenJOC 的 `--monitor-stream` 输出同一严格 ADM 导出计划对应的对象 PCM；应用优先处理前 15 秒，完整元数据分析在后台继续，交接时跳过已提交样本。只有相同位置的扬声器 PCM、ADM 元数据和对象 PCM 全部就绪，才启动设备播放。未支持的 ADM 绑定明确报错，不生成模拟对象。

对象球和列表采用一致的 15 色彩虹配色，球半径为前一版的 95%。列表包含真实对象电平与 M/S 控件。电平表更新不再触发整个分栏窗口重建，峰值批量发布；场景刷新最高 60 Hz，折叠或切到其他页面时停掉对象帧刷新并保留原生场景。视角切换、折叠和控件反馈使用短动画，遵循系统减少动态效果设置。可执行 `script/monitor_lifecycle_test.sh` 验证折叠和页面隐藏不会重建场景。

Xcode 适配包含显式 Combine 导入、应用入口命名、资源打包及与原项目一致的 Swift 6 / macOS 14 编译设置。播放列表按用户要求使用原生侧栏和异步元数据缓存；清空/移除会使未完成读取失效，删除当前曲目时保留暂停状态。Swift 6 的音频回调改为在 nonisolated 工厂中创建，避免 Core Audio 线程触发 MainActor 断言。应用图标由 Resources/eac3decoder.icon 经 Xcode 原生编译，启动时显式加载编译后的 icns 作为 Dock 兼容图标，避免通用图标缓存。应用沿用原项目的非沙盒进程模型，以访问用户文件和启动嵌入的解码引擎。

## ADM 优化

“其他 → ADM 优化”集成桌面 obj解 项目的 ADM 整理与对象分离工作流，支持导入、对象复核、试听、母版对照及 ADM BWF 导出。分析器与 Python 环境随应用打包，默认工作文件夹为“文稿/ADM 优化”。集成与运行环境说明见 [ADM 优化](EngineSources/Sources/ADMOptimizer/README.md)。

导入列表支持多选和拖放，可逐项继续或准备全部。E-AC-3 JOC 使用 Dolby JOC 兼容模式、AC-4 A-JOC L3/L4 使用 Dolby A-JOC 先解码为 ADM；ADM BWF 直接进入处理。列表显示识别、解码进度和失败原因，支持取消与重试，动画遵循系统减少动态效果。整理按 ADM 插值区分运动与静止：运动段音频留在原轨，变动载体中真正停稳的片段仍可归组，并保留原来的时间与轨迹自动化。

## Audio Vivid

已接入参考 `nilaoda/av3a_decoder` 流程的原生 AVS3 解码，支持本地 AV3A／TS／MP4／M4A 播放、无对象声道布局及下混、电平与 M/S，以及多声道／单声道 WAV 导出。支持 48 kHz 声道编码和床层＋对象／纯对象编码；含对象文件保留原始声床和独立对象声道，不通过应用自定义声像器分配到扬声器，总解码通道上限为 16。纯声道输入按实际声道筛选布局，不补静音声道。HOA 仍不支持。来源、输出精度及验证方法见 [Audio Vivid 集成说明](docs/AUDIO-VIVID-INTEGRATION.md)。

## 验证与回滚

实际验证记录见 `docs/VERIFICATION.md`。OpenJOC 的 strict ADM 策略和原版本支持范围保持不变；对于未通过动态对象绑定验证的输入，原模型会拒绝导出并保留明确错误，不伪造 ADM。

移植分支：`codex/port-eac3decode`。移植完成的回滚点为 `codex-eac3decode-port-20261010`；此前的工程与简化版分别保留为 `codex-ui-baseline-20261009`、`codex-ui-built-20261009`。安全查看任一版本：

```sh
git worktree add /tmp/SpatialAudioTools-port codex-eac3decode-port-20261010
```

移植版本的源码、运行资源与构建脚本均由 Git 管理，回滚无需依赖 Desktop 工程。

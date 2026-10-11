# Spatial Audio Tools — eac3decode Xcode 移植

此工程移植自 `/Users/lichongxuan/Desktop/eac3decode`，使用原项目的 SwiftUI 页面、ConversionModel、PlaybackModel 和真实引擎。上一版简化实现已移除。原 Desktop 工程未改动。

## 构建与运行

打开 `Spatial Audio Tools.xcodeproj`，选择 `Spatial Audio Tools` → My Mac → Run，或：

```sh
./script/build_and_run.sh
./script/build_and_run.sh --verify
./script/smoke_test.sh "/path/to/Atmos.m4a"
./script/playlist_test.sh
./script/adm_monitor_test.sh
python3 script/verify_runtime.py
```

要求 Apple Silicon Mac、macOS 14+、Xcode。Dolby helper 和 DRPCore 使用原项目的 x86_64 内核，需要 Rosetta 2；CavernRenderer 和 OpenJOC 为 arm64。普通 Xcode 构建不需要 .NET SDK 或另行下载引擎。构建产物位于 `/tmp/SpatialAudioTools-build/Build/Products/Debug/Spatial Audio Tools.app`。

## 移植范围

- 播放 Atmos、渲染 Atmos、重构 ADM、渲染 ADM，保留原处理逻辑。
- 播放列表采用原生右侧 inspector，可展开、收起和调整宽度；支持点击添加或拖入文件/文件夹，显示嵌入的标题、歌手、封面和时长，右侧删除按钮仅移除队列条目。
- Dolby Reference Player、Cavernize、OpenJOC，保留原引擎限制和选项。
- 原扬声器布局，包括 5.1、7.1.4、9.1.6 和 OpenJOC 22.2。
- 流式多声道 PCM 解码、真实输入声道电平、M/S 控制、系统设备立体声折叠监听。
- 解码页的 3D 对象监视器支持 Cavern／OpenJOC，仅解析重构的 ADM 对象元数据，不输出声音。声音和电平继续来自 PCM，监视器使用实际消费的 PCM 采样计数同步暂停、缓冲和定位。布局说明页保留固定扬声器球。
- 音轨检查、JOC 文件筛选、批处理、取消、重试、日志、覆盖确认。
- 多声道 WAV/CAF、单声道拆分、ADM BWF 与原输出验证机制。

`Spatial Audio Tools/` 保存 Swift 应用源码。`EngineRuntime/` 保存完整引擎及动态库、许可证、图标，已纳入 Git。Xcode 的 Stage Audio Engines 阶段通过 `script/stage_runtime.sh` 将它们复制到原模型使用的 bundle 资源位置；关键运行资源缺失会直接导致构建失败。`EngineRuntime.sha256.json` 可用于核对运行资源是否完整。

`EngineSources/` 保存原 CavernRenderer、Dolby helper、Cavern 源码及 OpenJOC 补丁说明。`script/rebuild_engines.sh` 可使用 .NET NativeAOT SDK 重建 CavernRenderer 和 clang 重建 helper，结果放在 `build/engines/`，不自动覆盖已验证运行资源。OpenJOC 和 Dolby 专有核心沿用原项目分发版本及其许可证。

对象可视化的 Cavern 接口每约 0.25 秒提交一段 ADM XML；Swift 在后台解析，并根据 PCM 采样位置查找对象坐标。OpenJOC 的 `--metadata-only` 使用同一 ADM 导出计划和严格对象绑定校验，在元数据扫描完成后发布 XML；准备期间 PCM 继续播放。遇到不支持的对象数据会显示提示，不用模拟轨迹替代。当前与下一首各保留一个元数据会话，清空队列和退出应用会终止后台进程。对象 UI 使用独立观察状态，60 Hz 位置更新不会让整个播放列表和电平表重复重建。

Xcode 适配包含显式 Combine 导入、应用入口命名、资源打包及与原项目一致的 Swift 6 / macOS 14 编译设置。播放列表按用户要求使用原生侧栏和异步元数据缓存；清空/移除会使未完成读取失效，删除当前曲目时保留暂停状态。Swift 6 的音频回调改为在 nonisolated 工厂中创建，避免 Core Audio 线程触发 MainActor 断言。应用图标由 Resources/eac3decoder.icon 经 Xcode 原生编译，启动时显式加载编译后的 icns 作为 Dock 兼容图标，避免通用图标缓存。应用沿用原项目的非沙盒进程模型，以访问用户文件和启动嵌入的解码引擎。

## 验证与回滚

实际验证记录见 `docs/VERIFICATION.md`。OpenJOC 的 strict ADM 策略和原版本支持范围保持不变；对于未通过动态对象绑定验证的输入，原模型会拒绝导出并保留明确错误，不伪造 ADM。

移植分支：`codex/port-eac3decode`。移植完成的回滚点为 `codex-eac3decode-port-20261010`；此前的工程与简化版分别保留为 `codex-ui-baseline-20261009`、`codex-ui-built-20261009`。安全查看任一版本：

```sh
git worktree add /tmp/SpatialAudioTools-port codex-eac3decode-port-20261010
```

移植版本的源码、运行资源与构建脚本均由 Git 管理，回滚无需依赖 Desktop 工程。

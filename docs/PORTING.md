# eac3decode 移植来源与适配

来源：`/Users/lichongxuan/Desktop/eac3decode`，Git HEAD `0396f175828bd5fe7d344f8b105f454dc07a5f46`，采用移植时该目录实际文件内容（包含本地工作区状态）。运行资源来自 `dist/E-AC-3 JOC Decoder 1.4.0.app/Contents/Resources`。

## 保留的原实现

- ConversionModel.swift、OutputLog.swift：完整复制。
- ContentView.swift、PlaybackView.swift：完整复制，补上 Xcode 所需的显式 Combine 导入。
- PlaybackModel.swift：保留真实 PCM、有限缓冲队列、AVAudioEngine、信号电平、静音/独奏和传输逻辑，补上 Combine 导入。音频节点的 render block 改为在 nonisolated 工厂中创建，修复 Swift 6 的运行时隔离断言。
- App 入口：保留原 StateObject、environmentObject、窗口配置及最后窗口关闭即退出，改为当前 Xcode target 的类型名。
- 引擎资源及许可证：保持原包内路径和文件内容，SHA-256 清单位于项目根目录。
- CavernRenderer、DolbyHelper 与 Vendor/Cavern：复制源码和项目文件，不复制 bin/obj/.git。CavernRenderer.csproj 固定为原打包脚本使用的 NativeAOT 设置，避免将 AOT 参数全局传给 netstandard 依赖。
- OpenJOC：保存原版本运行二进制、许可证、补丁与说明；当前原工程没有完整 OpenJOC 构建源，因此不声称能从本地完整重建它。

## Xcode 设置

最低 macOS 14、Swift 6，与原 Package.swift 一致。不使用模板的全局 MainActor 默认隔离；模型已有显式 MainActor。App Sandbox 关闭，与原 shell 打包应用的文件/进程访问方式一致。原工程的嵌入 helper、GStreamer、ffmpeg 和 OpenJOC 路径在应用中保持一致。构建时不访问 Desktop 工程。

上一版 AudioWorkspaceModel / AudioEngineService 和模拟工作区视图已经删除，其 Git 回滚点仍保留。

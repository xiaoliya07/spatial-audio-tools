# 移植验证 — 2026-10-10

## 构建和资源

- Xcode Debug（Swift 6 / macOS 14 / arm64）：构建通过，应用启动与进程检查通过。
- Xcode Release：构建通过。
- Xcode 正常 Apple Development 签名 Debug 构建：通过；`codesign --verify --deep --strict` 通过。
- 应用资源中完整包含 `eac3dec_helper`、`DRPCore`、`CavernRenderer/CavernRenderer`、`OpenJOC/openjoc`、ffmpeg/ffprobe、动态库、原图标及许可证。
- 173 个运行资源文件的 SHA-256 与移植时的固定清单一致。
- 当前目录的 Cavern NativeAOT 与 Dolby helper 源码重建通过；两个重建产物均实际输出 48 kHz、12 声道、12.064 秒的 7.1.4 WAV。重建结果保存在 build/engines，不替换固定运行资源。
- 原生界面检查：四个原功能页、Dolby Reference Player、原多声道电平与 M/S 控件可见。布局菜单包含原 2.0 至 9.1.6 全部选项，包括名称为 `5.1` 的条目及 `7.1.4`。

## 实际模型集成测试

`script/smoke_test.sh` 编译和执行应用使用的 ConversionModel、PlaybackModel、OutputLog，使用 Xcode 构建包内的引擎资源，不使用替代模型或模拟处理。

测试源：用户本地 `02. EASY.m4a`，ffprobe 确认为 E-AC-3 / Dolby Digital Plus + Dolby Atmos / 48 kHz / 6 个编码声道 / 164.580563 秒。模型集成测试用原音轨直接截取前约 12 秒（流复制，保留 JOC，不转成普通 PCM），含中文与空格的测试路径用于检查路径处理。

通过项：

- JOC 筛选、重复输入过滤、音轨信息与输出位置设置。
- Dolby Reference Player、Cavernize、OpenJOC：实际 7.1.4 渲染。每个结果验证 12 声道、48 kHz、完整时长、有限且非静音的 PCM。
- 每个引擎的 12 个单声道 WAV：存在、1 声道、48 kHz、完整时长。
- 已有输出触发覆盖确认，未经确认不改变目标文件。
- OpenJOC 9.1.6 CAF：16 声道、48 kHz、完整时长与非静音 PCM。
- Cavernize ADM BWF、OpenJOC strict ADM BWF：原模型验证成功；额外读取 PCM，验证完整时长、非静音、AXML、CHNA 与 audioBlockFormat。OpenJOC 由原模型调用 validate-adm 校验后才提交最终文件。
- Dolby / Cavernize：实际多声道 PCM 驱动 AVAudioEngine，输入电平随真实音频出现；暂停、暂停时跳转、恢复、停止通过。测试音量设为 0，避免播放测试产生声音。
- 已完成队列清理、输入状态重置通过。

实际测试发现并修复 Swift 6 的 Core Audio render block 主线程隔离崩溃。修复后两个真实播放引擎均完成上述测试。

## 完整歌曲 Dolby 回归

原项目 `verify-dolby-stream.py` 对完整 164.580563 秒文件运行三次，采用 7.1.4 流式解码。第一轮前 10 秒按播放速率读取，并暂停读取 2 秒以验证管道背压。

三次结果全部相同：

- PCM：164.608 秒，与容器标注相差约 0.027 秒，在 0.25 秒容差内。
- 48 kHz、12 声道、379,256,832 字节。
- SHA-256：`3b7203bea3fdac6b90f828a9c23cfd49dd62c0bfe6670637d19a9401bd4723d9`。
- 进程退出码全部为 0。

原始简要结果保存在 `docs/verification-results.txt`。生成的 PCM/ADM 样本位于 `/tmp/SpatialAudioOriginalSmoke.87H8E0/outputs`（临时验证目录，系统清理后可重跑脚本）。

## 验证范围

验证覆盖上述真实 Atmos 样本及所列布局/流程；未声称完成所有源文件、所有声道布局或音质参考一致性验证。原 OpenJOC strict ADM 的已验证动态对象绑定范围和拒绝未支持配置的行为保持不变。当前 Dolby 内核仍需 Rosetta 2。

## 播放列表修正验证

- Debug / Release 构建通过。右侧原生 inspector 已运行，拥有独立展开/收起按钮和可调整宽度的系统分隔栏。
- 原生 UI 读取到 EASY、LE SSERAFIM、2:44 与嵌入封面，以及每行的队列移除按钮；不再显示文件名作为曲目标题。
- `script/playlist_test.sh` 验证真实嵌入标题、歌手、专辑、封面、时长，重复 URL 去重、缓存元数据后的真实播放、移除当前项保留暂停状态、源文件保留、清空期间的异步导入不复活队列、读取期间移除不回填缓存。
- 导入元数据并发最多 4 个，结果缓存用于列表、标题和时长，界面刷新不重复读取文件。
- 图标启动钩子显式设置编译后的 eac3decoder.icns；文件图像确认是蓝紫色 Dolby 图形。Dock 的截图读取工具超时，因此不声称已通过 Dock 截图验证。

## Apple Music 风格播放栏与电平表

- Debug / Release 构建通过；`script/build_and_run.sh --verify` 启动与进程检查通过。
- 独立 `PlaybackTransportView` 使用真实解码模型，提供上一首、播放/暂停、下一首、右侧列表开关和音量面板。进度拖动结束才提交定位，悬停显示已播放与剩余时间。
- 音量默认 100%，范围 0–400%，直接更新 PCM 增益；支持恢复 100%。现有峰值限幅保持不变。边界处理回归覆盖 0、100、400%、越界和非有限值，真实播放确认 0% 输出为静音。
- `script/playlist_test.sh` 通过：前后曲目切换保持暂停状态，停止状态切换不自动播放，播放超过 3 秒时上一首回到当前曲目起点，队列边界不循环。元数据、移除保留源文件、异步清空等既有测试继续通过。
- 电平表统一从 220 增加到 340 点，刻度、色段和峰值标记同步调整。去导出、清除过载、清除峰值位于滚动区域外、表格上方；布局问号提供悬停提示与解释面板。
- 仅更换四个主内容标题，左侧导航文字与原声道选项保持原样。
- 原生界面截图确认真实 Lovesick Girls (Live) 播放、曲目元数据、9.1.6 电平、新播放栏和右侧播放列表。音量按钮可访问值为 100%；原生 UI 自动操作因检测到用户界面变化中止，因此未通过自动点击验证音量弹出面板。

## 紧凑全局播放栏

- 电平柱高度改为 200 点，外框上下内边距改为 20 点；水平滚动区域内的整张电平表居中，较窄窗口仍可滚动查看全部声道。
- 播放栏提升到四个功能页共用的中间栏底部，宽度为可用空间的 70%；按钮、封面和文字改为紧凑尺寸。播放列表默认展开，切换功能页不再关闭列表，工具栏和底部开关在所有页面均可用。
- 运行中再次捕获到 AppKit 约束循环，证明此前 GeometryReader 修复不充分。增加 SplitColumnHost，关闭 NSHostingView 的内容尺寸约束回传，由分栏控制实际尺寸。SwiftUI 保持所有播放、列表和页面状态的所有权。
- 最新 Debug / Release 构建和启动检查通过；原生截图确认电平表水平居中、留白和紧凑播放栏。最终进程启动后的日志未发现原先 300 次布局迭代或未捕获异常。

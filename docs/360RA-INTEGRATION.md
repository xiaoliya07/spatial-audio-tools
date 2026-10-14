# 360RA 解码集成

本功能移植自用户提供的 `/Users/lichongxuan/Desktop/360RAauto`，保留其真实解码和导出功能，没有调用原项目的 App。SwiftUI 页面与任务模型分别位于 `RADecodeView.swift`、`RADecoderModel.swift`。

## 功能

- 多文件、文件夹递归导入和拖放，按内容识别 MPEG-H，保持独立解码队列。
- 全部 CICP 1–7、9–20 扬声器布局，默认 CICP 13（22.2，24 声道）。
- 24-bit PCM 多声道 WAV、单声道拆分，可同时导出，复用同一次解码。
- 源文件旁保存或自定义文件夹；已有输出另存编号，不覆盖。
- 1–4 个并行任务，默认 2 个；封面、真实帧进度、取消、失败重试、清除已完成。
- 已处理文件记录、跳过说明及清除记录后重新处理。

## 内置引擎

`EngineSources/Vendor/libmpegh` 从原项目导入，保留它的 CMake、MP4 parser 和 testbench 进度修改。上游基线提交为 `f7ff0ac78d4d83f0b853bf2dff2ef075c92724f8`。`script/build_mpegh.sh` 编译 Release/LC_LEVEL_4 解码器，Xcode 的 `stage_runtime.sh` 将其与 LICENSE、LICENSE2、README 打包到 `Contents/Resources/MPEGH`。

输入 → `ia_mpeghd_testbench -pcmsz:24 -cicp:<布局>` → 临时 PCM WAV → 内置 `OpenJOC/ffmpeg` 整理/拆分 → 输出。识别 MP4 使用内置 `ffprobe`；MHAS 检查 `C0 01 A5` 同步包。不依赖原目录、原 App 或 Homebrew 的运行时程序。源码构建需要 CMake；已构建 App 不需要。

与原程序相比，修复了 MHAS 首字节判断、macOS 无法识别 MPEG-H MP4 音轨、部分 CICP 描述/分轨标签错误和“清除已完成”误删失败任务的问题。解码器配置校验的最大编号判断由 `< 20` 修正为 `<= 20`，同时拒绝负数及未定义编号 8，避免 CICP 20 静默退回源布局及 16-bit。导出前额外校验实际 PCM 声道数与位深。CICP 集合及实际解码目标不变。未知总帧数的 MHAS 显示已解码帧数，不伪造百分比。

CICP 13 保留原项目的用户声道顺序，映射为 `[6,7,2,3,4,5,0,1,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23]`；其他布局保持解码器原生顺序。

多声道 WAV 使用未指定扬声器 mask 的通道排列，避免按通道数误标为普通 7.1 等布局；WAV 的 comment 元数据明确记录 CICP 编号及逐通道名字。拆分 WAV 的文件名也记录声道编号和名字。没有自行上混或添加虚构声道。

## 1.6.1 播放器与全窗口监视器

新增独立的 360RA 播放器入口，播放列表和底部播放条支持识别 E-AC-3 JOC、ADM BWF、MPEG-H 3D。360RA 解码任务队列保持独立。

杜比播放器和 360RA 播放器使用独立电平表模块：杜比布局为 2.0–9.1.6（直接播放 ADM 时仍匹配其声床），360RA 默认 CICP 13、24 声道。布局选择与折叠状态分别保存；电平、峰值、过载和 M/S 状态只显示在输入格式匹配的模块，另一模块保持无信号。调整杜比布局或 PCM 引擎不会重启 MPEG-H 播放。

播放使用内置 libmpegh 流式解码：先发送两个 little-endian Int32（采样率、声道数），随后发送交错 Float32 PCM。前段 PCM 准备好即可播放，后续持续解码，复用实际采样时钟、暂停、跳转、切换 CICP 和自动下一首。流式路径与导出保持同一 CICP 13 路由；日志全部使用 stderr，避免污染音频流。

360RA 的 3D 页面显示所选 CICP 的真实输出扬声器位置和 PCM 电平。目前内置库没有提供对象位置轨迹接口，因此这里显示的是扬声器监视器。

点击播放条封面或监视器展开按钮，隐藏左右侧栏，让监视器占用当前应用窗口的内容区域，并保留底部播放条；窗口尺寸不变。退出按钮或 Esc 恢复两侧栏，不进入 macOS 系统全屏。

`./script/mpegh_playback_test.sh` 对照上游 PCM 样本，验证流式前段就绪、实际 Core Audio 时钟、电平、暂停、跳转、CICP 切换及自动下一首。

## 验证

`./script/mpegh_integration_test.sh` 使用上游 sine MP4/MHAS 样本实际运行内置引擎，检查导入、去重、取消、并行命名、24-bit PCM、分轨逐样本一致性、上游 PCM 参考、22.2 路由及全部 CICP 目标。测试在临时目录运行，结束自动清理，不生成 EASY 测试副本。

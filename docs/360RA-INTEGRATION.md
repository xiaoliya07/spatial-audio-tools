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

## 验证

`./script/mpegh_integration_test.sh` 使用上游 sine MP4/MHAS 样本实际运行内置引擎，检查导入、去重、取消、并行命名、24-bit PCM、分轨逐样本一致性、上游 PCM 参考、22.2 路由及全部 CICP 目标。测试在临时目录运行，结束自动清理，不生成 EASY 测试副本。

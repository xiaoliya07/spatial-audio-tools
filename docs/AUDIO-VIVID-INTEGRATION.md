# Audio Vivid 扬声器解码

参考流程：[nilaoda/av3a_decoder](https://github.com/nilaoda/av3a_decoder)
固定参考版本：`aaf2108a5b4e73fe95687ae88687e554dff829c7`。
原生源代码及版本见 `EngineSources/Vendor/avs3audio/UPSTREAM.md`。

## 播放与导出

- AV3A 裸流（`.av3a`、`.avs3a`）以及 MPEG-TS、M2TS、204 字节 TS 音轨按内容识别；导入播放列表后使用独立 AVS3 解码进程，不调用 Atmos 引擎。
- `AudioVivid/vivid` 将每帧解码为交错 PCM，再按所选扬声器顺序映射。播放器使用现有的有界预解码、PCM 缓存和音频采样时钟，支持暂停、跳转、更换布局、自动下一首及各声道 M/S。设备监听沿用播放器的立体声折叠输出。
- 3D 空间视图显示输出扬声器位置与对应 PCM 电平；该链路不生成 ADM 对象。
- Audio Vivid 解码页可选择多声道 WAV、带声道位置名称的单声道 WAV，或两者同时输出；两种输出共享同一次解码。WAV 使用 32-bit float，保留声道映射的相加结果；参考解码核心输出精度为 16-bit，float 不代表恢复了额外源精度。
- 解码页和 Audio Vivid 播放页显示实际进程输出日志，包括原生解码器读取的源配置、采样率、声道顺序、目标声道、逐帧进度与完成计数。导出日志还转发 FFmpeg 输出、实际退出码和已校验的结果路径；取消及错误单独记录，不将 stderr 一律当作失败。支持等级筛选、复制、清空与自动滚动；日志上限约 240,000 字符，独立于电平状态并合并刷新。播放日志在解码过程中持续显示，不等待完整歌曲结束。
- 输出以显式声道顺序标注，采用未指定的 WAVE speaker mask，避免把 5.1.4 等高度布局误标为普通 7.1。已有文件使用递增文件名避让；失败和取消会清理当前任务的中间／未完成文件。
- Xcode 的 `stage_runtime.sh` 自动执行 `build_vivid.sh`，打包原生助手和来源说明。运行时无需 Python、Android 模拟器、外置模型或外部解码器。

## 支持范围

支持 48 kHz 的 mono、stereo、4.0、5.1、7.1、5.1.2、5.1.4、7.1.2、7.1.4 **声道编码输入**，包括 MAIN / LC 模型标记。已用真实参考编码器生成的 MAIN 5.1.4 样本验证。其他组合仍需更多实际节目样本验证。

同名源扬声器直接保留；下混时将缺少的扬声器合并到可用方向，单声道及立体声可折叠输出。源 LFE 只直接保留到目标 LFE（立体声折叠除外）。播放前读取首帧配置，只提供音源已有扬声器组成的布局及单声道下混；导出队列仅提供各文件共同可用的布局。原生助手也拒绝包含源中不存在的扬声器的目标布局，不再补静音声道。

5.1.4 输入最高可选择 5.1.4；7.1.4 仅适用于实际包含对应声道的输入，仍待真实节目样本验证。9.1 系列及 7.1.6 等布局已从 Audio Vivid 选项中移除。5.1.2／7.1.2 使用 AVS3 源定义的前方高度声道 Ltf／Rtf。这里的下混属于应用声道映射，不是官方 Audio Vivid 对象空间渲染器。

对象／声床混合编码、HOA 编码、其他采样率、10.2／22.2 输入，以及流中更换声道配置目前会明确拒绝。原生助手逐帧检查 sync、配置、长度和 CRC，TS 检查包连续性。TS 选择第一个包含 AVS3 sync 的 PES 音轨；不支持跨 TS 包分片的 PES 头。候选格式检测在 TS 文件前 1 MiB 内寻找音频 sync。

多声道临时 WAV 小于 4 GiB 时使用 RIFF，达到 4 GiB 时自动使用 RF64；预留的 JUNK 块转换为 ds64，PCM 数据位置不变。长度、数据字节数和采样帧数使用 64 位记录，无需拆分输入。FFmpeg 整理后的多声道和单声道文件各自自动选择 RIFF／RF64；扩展名保持 `.wav`。输出日志记录中间文件实际使用的容器、总字节数、PCM 字节数及采样帧数。

## 验证

先执行 `./script/build_and_run.sh --build`，然后：

```sh
python3 script/audio_vivid_native_test.py
python3 script/audio_vivid_rf64_test.py
./script/audio_vivid_integration_test.sh
./script/mpegh_playback_test.sh
./script/mpegh_integration_test.sh
```

大文件完整导出回归（约需 13 GiB 临时空间，结束自动清理）：

```sh
VIVID_TEST_LARGE_FILES=1 ./script/audio_vivid_integration_test.sh
```

RF64 边界测试使用稀疏文件，直接调用生产 WAV 头写入代码，验证 4 GiB 前后、ds64 的 64 位长度及超过 32 位的采样帧数，并通过 Core Audio 读取首尾标记。大文件集成测试则实际重复解码参考编码样本，生成 4,296,867,840 字节的十声道 PCM，导出 RF64 多声道和十个单声道 WAV；以有界内存比对完整文件的各声道采样，并检查 4 GiB 附近和末尾跳转、完整帧数及临时文件清理。

原生测试使用 `Tests/Fixtures/AudioVivid/speakers.av3a` 的独立频率标识，验证源声道顺序、PCM stream/WAV 一致性、下混、首帧检查、补静音布局拒绝、TS 系列提取、CRC／截断／对象编码拒绝。集成测试通过实际 Swift 模型检查播放列表、元数据、暂停、跳转、更换布局、M/S、按源配置筛选布局、导出前拒绝不可用布局、多声道／单声道采样一致性、并行同名输出、取消和失败清理。播放测试音量为零，不向用户设备播放测试音。

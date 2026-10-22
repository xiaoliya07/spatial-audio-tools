# 独立 Dolby 解码器回归检查（2026-10-20）

本次针对 Cruel Summer 的 trim 位顺序错误，扩大检查边界、状态继承和真实曲目范围。
使用 ETSI TS 103 420 V1.2.1 的字段语义与已有独立 DSP 参考；没有引入 Cavern／OpenJOC 实现或放宽解析限制。

## 修复

- `BitReader` 先检查起始位置，再计算剩余位数，避免 `Int.min` 等异常参数在错误处理前发生整数溢出。
- ISO BMFF 统一切片 Data 的下标起点；非法字偏移返回有界错误位置，表项步长必须为正，避免异常路径溢出或除零。
- OAMD 有界变长整数验证参数与移位范围；保留最后一组 continuation bit 的原有规范行为。
- JOC 插值和对象 PCM 解码改为成功后提交状态。插值中途失败、后段 QMF 输入异常等情况不会推进序列或改变滤波历史。
- JOC PCM 校验声道标签／数据数量、重复标签及元数据更新数量，避免绑定不一致时数组越界。

## 已执行验证

| 范围 | 结果与边界 |
| --- | --- |
| 位读取 | 8 字节非对称数据的所有起点、0～32 位合法宽度、全部可用字节长度，与逐位参考比较；含非零 startIndex 的 Data 切片和极端整数 |
| OAMD 字段 | 全部 32 种 trim presence、64 种 basic/render 非对称组合，精确真实 trim、状态复用、严格导出限制 |
| 异常输入 | 4,000 组固定种子输入覆盖 E-AC-3／EMDF／JOC／OAMD／BMFF；有效合成 E-AC-3 帧逐位翻转并重算 CRC，确认拒绝后可解码原帧 |
| 状态回滚 | 两点插值非法窗口后重试；末声道后段 NaN 导致 QMF 失败后重试，输出及 flush 与未经历错误的参考状态一致 |
| 曲库广度 | 1,650 个候选文件，排除动画封面视频；1,601 首 E-AC-3 的完整容器／帧索引、前 32 帧共 51,232 帧 CRC／PCM 语法／EMDF／JOC 系数及插值／OAMD 状态通过 |
| PCM 广度 | 上述每首实际合成开头两帧对象 PCM，共 3,202 帧；长度完整、数值有限 |
| 全曲语法／元数据 | 跨专辑选择 20 首，包括 Cruel Summer、EASY、LOVE DIVE、I AM 日文版；共 119,772 帧逐帧检查通过，每首开头两帧同时合成 PCM |
| 完整播放 | Cruel Summer 5,592 帧，15 对象加 LFE，共 8,589,312 采样帧；独立测试包无 CavernRenderer／OpenJOC 解码器，实际 Core Audio、兼容重试、暂停及 10／90／170 秒跳转通过；完整重建耗时 19.43 秒 |
| 跳转 DSP | 关闭随机抖动后独立 E-AC-3／JOC 与 Reference Player 扬声器 PCM 的顺序／跳转最大采样差均为 0；常规抖动开启时对象残差约 −53.75／−47.31／−47.47 dB，位置一致、LFE 保留 |
| 构建 | Release 构建、应用打包与启动成功；`git diff --check` 通过 |

将 JOC 文件临时换回修复前版本后，同一回滚测试在重试正常帧时复现
`JOC sequence discontinuity`；当前版本通过。对照在临时目录完成，没有覆盖工作区文件。

曲库其余 49 个候选文件没有发现 Dolby 解析错误：42 个 `mha1`、6 个 `mhm1`（MPEG-H）、1 个 AAC。
其中一个 `mhm1` 使用 fragmented ISO BMFF，独立 Dolby 容器解析明确拒绝。另 48 个未找到唯一 E-AC-3 轨道。
格式分类使用 ffprobe 读取头信息，没有使用其输出替代独立解码结果。

## 复现入口

```sh
./script/spec_joc_test.sh
./script/spec_decoder_corpus_audit.sh '<音乐目录>' /tmp/spatial-decoder-corpus-audit.json
# 第三个参数为逐文件帧数上限；0 表示全曲。每首开头两帧实际合成 PCM。
./script/spec_decoder_corpus_audit.sh '<抽样目录>' /tmp/spatial-decoder-full-audit.json 0
./script/spec_custom_trim_playback_test.sh
./script/spec_seek_dsp_test.sh '<Cruel Summer 文件>'
SPATIAL_BUILD_DIR=/tmp/SpatialAudioTools-listening-build ./script/build_and_run.sh --verify
```

本机详细输出位于 `/tmp/spatial-decoder-{corpus,full}-audit.json`、
`/tmp/spatial-decoder-boundary-final.log`、`/tmp/spatial-decoder-playback-regression.log`、
`/tmp/spatial-decoder-seek-regression.log` 和 `/tmp/spatial-decoder-release-build.log`。

## 尚未覆盖

曲库大范围检查只覆盖前 32 帧，20 首全曲检查以语法／CRC／元数据／插值为主，不能表述为 1,601 首全曲 PCM 或听感验证。
完整应用播放与对象重建回归仍以 Cruel Summer 为主；未取得官方一致性测试向量。
现有不支持的 AHT、增强耦合、SPX、瞬态处理、依赖子流及七输入 JOC 等仍明确拒绝。
监听保留自定义 trim／warp 信息但不应用扬声器布局修剪，严格 ADM 导出仍拒绝无法等价转换的元数据。

# SpecAC4

独立的 AC‑4 解码 CLI，读取 AC‑4 裸流或 MP4 中的 AC‑4 音轨，可输出 Float32 PCM WAV 或带 ADM 的 24 位 WAV。工程参考 MacinDecodeAC4 的分层思路，实际码流解码由独立构建的 ICLForge 进程完成。逐帧诊断和部分合成原语使用 Python 3.10+ 标准库。

## 构建和使用

在本目录执行。解码后端需要 Git、CMake 3.28+、C++23 编译器和 Boost。验证环境为 macOS 26 和 Boost 1.89。脚本为后端设置 macOS 26 的最低部署目标。可用 BOOST_ROOT 指定 Boost 安装目录。首次构建需要网络获取源码和依赖。

~~~sh
./build_backend.sh
python3 specac4.py presentations 'input.ac4'
python3 specac4.py decode 'input.ac4' 'presentation-0.wav' --presentation 0
python3 specac4.py decode 'input.ac4' 'presentation-1.adm.wav' --presentation 1 --format adm
python3 specac4.py decode 'object-audio.mp4' 'object-audio.adm.wav' --format adm --adm-headroom-db 1
python3 specac4.py decode 'object-audio.mp4' 'core.adm.wav' --format adm --layer core --adm-headroom-db 1
python3 specac4.py decode-all 'input.ac4' 'presentations-out' --adm-headroom-db 1
python3 -m unittest -v
~~~

presentations 输出呈现索引、语言、可选状态和子流组。decode 每次导出一条呈现，默认使用后端报告的索引，可用 --presentation INDEX 改选。--layout 用于 PCM，A‑JOC 的默认扬声器输出是 7.1.4。ADM 导出将前六轨作为一个 DirectSpeakers 声床，顺序为 L、R、C、LFE、Ls、Rs。源呈现缺少的声床轨用静音补齐，额外的扬声器轨保留在同一个声床内。IMS 预虚拟化立体声写入声床的 L/R。A‑JOC 的 ADM 保留解码恢复的对象轨和 OAMD 时间信息，对象跟在声床之后，从 Object 1 起连续编号。

后端固定在 [ICLForge 源码版本 63eec33](https://github.com/iainchesworthlabs/iclforge/tree/63eec33fa2a919fd59cef8120423201ff2ebf4ca)，许可证为 GPL‑3.0。构建脚本把源码和程序放在工作区的 build/specac4/，并应用对象 ADM 的轨道写入与峰值检查补丁。可用 SPECAC4_BUILD_DIR 改用其他构建目录，或用 SPECAC4_FORGE 指向已经构建的程序。

先构建后端，再从工作区运行 script/build_and_run.sh。App 会打包已构建的后端，在「解码 → Dolby Atmos 解码 → ADM BWF 重构引擎」选择「杜比A-JOC」，进入同页的 Dolby AC-4 设置。可从处理队列或播放列表选取 AC-4 文件，也可直接打开文件，然后选呈现、导出 PCM 或 ADM，并把结果加入播放列表。「MacindecodeAC4」保留原解码路径。此解码器使用 App 随附的 Python 运行时。

「导出全部呈现」逐个导出可解码的呈现，分别保存 PCM 和 ADM，并对含 A‑JOC 的呈现额外保存基础层。基础层解码使用 A‑JOC 上混前的码流信号。默认 PCM 扬声器渲染布局为 7.1.4（12 声道）。PCM 保存扬声器渲染，ADM 保存解码后的独立对象及其位置。每份 ADM 保留该呈现使用的对象，包括与其他呈现共用的对象。呈现关系图以横向卡片显示子流组及跨呈现引用，导出目录中的 Presentations.json 按编码子流和信号序号记录共同对象及其在各 ADM 内的名称，也列出具体失败的呈现、层和格式。

## 解码与响度

解码器先解析同步帧、TOC 和 presentation，依照所选呈现的子流还原频谱并合成 PCM。A‑JOC 路径根据 QMF 子带的上混参数恢复对象音频，再由 OAMD 提供对象的位置与时间变化。PCM 输出可将对象渲染到扬声器布局，ADM 输出将对象轨与对应元数据一起写入文件。参考规范为 [ETSI TS 103 190‑1 V1.4.1](https://www.etsi.org/deliver/etsi_ts/103100_103199/10319001/01.04.01_60/ts_10319001v010401p.pdf) 和 [ETSI TS 103 190‑2 V1.3.1](https://www.etsi.org/deliver/etsi_ts/103100_103199/10319002/01.03.01_60/ts_10319002v010301p.pdf)。

默认关闭 DRC 并保留编码电平。--output-level=-31 启用元数据驱动的响度修正。Float32 PCM 保留超过满刻度的样本。24 位 ADM 默认按原电平写入，遇到超范围样本会报错。--adm-headroom-db 给所有轨施加用户明确指定的固定衰减。输出路径已有文件时会拒绝发布。

同一份 IMS 2ch 样本在默认设置下的峰值为 −5.77 dBFS、RMS 为 −26.05 dBFS。设 --output-level=-31 后，峰值与 RMS 都降低 8.03 dB。Dolby Reference Player 3.1.0.6409 在关闭 AC‑4 DRC、DAP、AC‑4 limiter 和 OAR limiter 后，对同一份样本将参考电平从 0 调为 −31 时测得 8.0 dB 的电平差。L4 样本的 7.1.4 Float32 PCM 峰值为 +0.60 dBFS。L4 ADM 使用 1 dB 固定衰减后，重新读取音轨测得峰值变化为 −1.00 dB。

## 样本验证与范围

| 输入 | PCM | ADM |
| --- | --- | --- |
| IMS 2ch 裸流 | 2 声道 | 5.1 声床，L/R 有信号 |
| AC‑4 V2 5.1.4 裸流 | 10 声道 | 5.1.4 声床 |
| AC‑4 L3 裸流 | 12 声道 | 5.1 声床及 Object 1 至 Object 15 |
| AC‑4 L4 MP4 | 12 声道 | 5.1 声床及 Object 1 至 Object 20 |
| ICLForge 17 呈现样本 | 索引 0 英语与索引 1 德语均输出 6 声道，音频内容不同 | 两条呈现均导出 6 条 DirectSpeakers 轨，音频内容不同 |

MP4 输出沿用编码时间轴。检测到 edit list 时会提示。L4 样本解码为 5,220,352 个样本，容器呈现为 5,216,000 个样本。混合呈现路径仍待真实混合素材验证。ADM 对象导出包含常用 OAMD 位置、增益和插值等信息，源流中的耳机渲染模式及头部跟踪标志未映射到 ADM。本项目未经过 Dolby 一致性认证。

## 逐阶段验证

inspect 检查 Annex G 的 AC40/AC41 帧长度、CRC 和 TOC 公共前缀。synthesize-asf 用已解析的 ASF 量化谱线与标度因子验证反量化、IMDCT、KBD 窗和重叠相加。ajoc.py 用于验证 A‑JOC 矩阵系数反量化和单个复数 QMF 子带的 dry/wet 矩阵计算。这些 Python 原语是独立验证入口，实际码流重建走 C++ 后端。

~~~sh
python3 specac4.py inspect input.ac4
python3 -c 'import json; print(json.dumps(dict(sample_rate=48000, full_length=1536, blocks=[[dict(indices=[1024]+[0]*1535, scale_factor=140)]])))' > checkpoint.json
python3 specac4.py synthesize-asf checkpoint.json output.wav
~~~

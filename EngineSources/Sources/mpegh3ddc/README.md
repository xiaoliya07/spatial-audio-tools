# mpegh3ddc

独立命令行原型。Python 3.10+，渲染与分轨需要 NumPy。以下命令在仓库根目录运行。

```sh
bash script/build_mpegh.sh
tool=EngineSources/Sources/mpegh3ddc
input=EngineSources/Vendor/libmpegh/smoke_test_suite/inp/sine_1khz_cicp6.mhas
"$tool/mpegh3ddc" "$input"
"$tool/mpegh3ddc" "$input" --native --cicp 19 -o build/native-render
"$tool/mpegh3ddc" "$input" --cicp 19 --speakers "$tool/speakers.json" -o build/my-render
python3 -m unittest discover -s "$tool"
```

不指定 -o 仅检查封装。指定输出时父目录须存在，目标目录须为新路径。指定 -o 默认自主解码，混音文件为 core-mix.wav。旧脚本需要 mix.wav 时请加 --reference。--backend、--render-core、--synthesize 和 --dequantize 仍选择外部参考流程。参考流程优先查找 .build/libmpegh 中的 ia_mpeghd_testbench，然后查找本项目 build 下的应用资源。--backend 可指定带本项目对象回调的兼容程序。第三方组件见 EngineSources/Vendor/libmpegh 下的 LICENSE、LICENSE2 和 README.md。

## 自主频域解码

--native 使用 Python 和 NumPy 直接从压缩帧生成声床、对象分轨和 core-mix.wav，不执行第三方解码程序，不生成后端参考 mix.wav，也不会在失败时退回后端。输出保留核心采样时间轴。report.json 中 backend 为 mpegh3ddc。

- arithmetic.py 维护半开整数区间，按窗更新频谱对的上下文，处理逃逸、低位补充、结束标记和符号位。native.py 按声道保存算术上下文、窗型与重叠缓冲。配置中的多个连续 SCE 分别解码。
- 构建时 model_data.c 从仓库现有静态库导出 USAC 概率常量到 .build/libmpegh/usac-models.bin。运行时读取该数据文件，未调用库的解码函数。概率数据及下述 IGF 概率表、LTPF、FDP 和 MDST 系数沿用 EngineSources/Vendor/libmpegh 的授权及署名要求，参见 LICENSE 和 LICENSE2。此路径仍有第三方数据依赖。
- 当前支持单配置 MHAS 及可自主解封装的 MP4，44.1 或 48 kHz，1024 采样点频域 SCE、LFE 和 CPE，声床在前、离散对象在后，或尾随单层环境 HOA。支持四种混叠对称性变换核，LFE 限普通余弦核。支持立体声复数预测、TNS、LTPF、长窗频域 FDP、普通及立体声噪声填充和独立及联合分块 IGF。暂不支持 FAC、LPD 或其他未实现的扩展。自定义 --speakers 或内置布局决定输出声道顺序。默认不应用编辑列表、节目响度或尾部延迟裁剪。
- test_native.py 逐整数对照真实 5.1 对象样本，逐采样对照仓库八个单传输信号文件。双对象测试用实际单声道压缩元素重组，改变第二路全局增益和位置，检查分轨振幅与左右路由。它不能代替多对象真实节目验证。

### 连续播放与多对象核验

- stereo.py 支持共用窗与独立窗、按窗组和频带选择 M/S、全频 M/S。test_stereo.py 将单声道压缩元素重组为双声道，对照后端渲染前 PCM。共享 TNS 的组合仍需真实码流验证。
- 完整连续解码时校验 AudioPreRoll 的嵌入配置和访问单元长度，保持已建立的历史状态，不重复输出预滚音频。拒绝从带预滚的首帧直接起播或切换配置。仅记录交叉淡化标记，未实现随机访问和切换淡化。扩展 192 识别 SONL 前缀并统计字节数，不应用私有处理。
- 对同一文件分别生成原生与后端输出，再逐路比较渲染前浮点 PCM、时间轴和分轨 WAV 头。全静音或误差为零时 snr_db 记为 null，可结合 reference_peak 与 max_error 区分。不同渲染器的混音不参与该比较。

```sh
"$tool/mpegh3ddc" "$input" --native --cicp 19 -o build/objects-native
"$tool/mpegh3ddc" "$input" --reference --cicp 19 -o build/objects-reference
python3 "$tool/verify_objects.py" build/objects-native build/objects-reference
```

CICP 19 输出依次为左右前方、中央、LFE、左右后方、左右侧方、左右前上方、左右后上方。CICP 13 支持 22.2，保留两路独立 LFE。纯对象渲染不合成低频效果声道。对象编号代表码流中的信号顺序，不包含演唱者或乐器分类。

### TNS 和普通噪声填充

--native 在反量化后按窗组填充零系数，每个声道独立维护随机状态，全零频带使用额外的比例因子偏移。TNS 随后按各窗的滤波区间、阶数和方向进行频谱滤波。滤波器状态不跨窗口或频带区间。report.json 的 tns_channel_frames 和 noise_channel_frames 统计携带对应语法的声道帧数，包含零阶或零强度情况。

test_tns.py 和 test_noise.py 在仓库单声道样本的压缩帧中插入测试字段，使用同一输入对照 libmpegh 的渲染前浮点 PCM。组合测试刻意保留超满幅信号，同时核对 WAV 削波计数。该验证尚未覆盖由独立编码器生成的实际 TNS 和噪声填充节目。--dequantize 是另一条对照路径，仍只验证未启用这些工具的频谱。

## 输出与实现边界

- transport.py 独立解析 MHAS 变长包头、配置、帧计数和场景包。CICP 布局、显式音箱索引列表和灵活角度布局支持读取声道、对象、SAOC、HOA 传输信号组。遇到无法解析的布局时不推断对象数。MP4 按盒子边界读取 stsd、mha1/2、mhm1/2 与 mhaC。对于单音轨、单描述、未分片的 mha1/mhm1，按 stsz、stsc、stco/co64 提取 access unit，并独立组装 MHAS。其他 MP4 保留给后端尝试。默认模式下，核心解压、OAM 解码与完整扬声器混音由现有 libmpegh 后端完成。识别描述不保证后端能播放该文件。
- mix.wav 是后端原生顺序的 24 位整段混音。可选 CICP 1–7、9–20，默认 6。report.json 单独列出混音和对象的采样数。无对象回调时 objects 为 0，不从混音猜测分轨。
- objects.f32 是渲染前按采样交错的小端浮点 PCM。timeline.csv 前两行记录声床数、版本、采样率和对象数，其后每行依次为采样位置、从 1 起的对象序号、方位角、仰角、半径、线性增益。object-NNN.wav 是独立 24 位单声道，不烘焙轨迹增益。超满幅样本在 WAV 导出时限幅，原始浮点数据保留。对象使用回调时间轴，未与混音自动对齐。
- objects.py 为 --speakers 独立生成 objects-rendered.wav，只包含对象。JSON 数组顺序即输出顺序，每项为角度制 [方位角,仰角]，正前为零，左为正，null 静音留给 LFE。使用非负双扬声器或三扬声器基、单位能量归一化和相邻关键帧增益插值。覆盖范围外回退至最近音箱。半径和径向扩散深度仅记录，不模拟距离衰减。示例为 12 声道。
- 仅支持部分 USAC 频域语法，未独立实现 SAOC 和 MPEG-D DRC，未解析完整 MAE 交互语义，未接入应用。工程测试不代表 ISO 一致性认证。HOA 原生路径支持 0 至 6 阶完整环境球谐系数及 CICP/自定义扬声器重渲染。支持固定通道类型的方向信号，参数化向量和 NFC 仍拒绝。仅支持普通 RIFF WAV，长文件需考虑 4 GiB 限制。


## 场景检查

MHAS 报告中的 mae 数组按包顺序列出场景。before_frame 表示已读音频帧包数，多标签流中按全流计数。scene.py 解析主流的组、开关组、预设条件，以及辅助流 ID 偏移。数据集 0、1、5 给出多语言名称，2 给出内容类别和语言。其他数据集保留类型和长度。交互范围和预设偏移保留量化码值，不能直接作为 dB 或角度使用。element_ids 是元数据元素编号，不能直接当作导出的对象轨道编号。尚未应用预设扩展或处理 MP4 的场景专用盒。场景测试采用合成包，仓库中的八个样本用于核对配置和实际分轨。

MP4 自主解封装路径会在输出目录保留 stream.mhas。它按解码顺序保留全部访问单元，未应用 elst 编辑列表或时间戳间隙。报告的 native_demux 表示该文件可走自主解封装路径。

## 自主渲染声床和离散对象

先运行仓库的 bash script/build_mpegh.sh 重建带 -bed-pcm 回调的后端。解码命令加 --render-core 后，core-mix.wav 使用解压后、DRC 前的声床和对象生成，mix.wav 仍是后端完整混音，二者不会相加。可同时传入 --speakers 覆盖自主渲染的目标坐标，默认目标支持 CICP 1–7、9–20。自定义坐标也会用于 objects-rendered.wav。bed.pcm 首行为 BED1,采样率,声道数 和换行，其后为交错的 float32 小端 PCM，无声床时为空文件。

render.py 使用声床方向和目标坐标计算静态增益矩阵，与动态对象增益并行计算，在浮点域合并后量化到 24 位。LFE 仅路由至目标低音通道，目标无低音通道时丢弃 LFE。core_clipped_values 记录越过满幅的声道采样值数。该路径使用原始核心时钟，默认不做延迟裁剪、响度补偿或编辑列表处理。当前限单配置、可识别声床布局和离散对象，不能代替标准格式转换器。不同采样率、不同长度及缺失的已声明信号会导致该次输出失败。真实样本分别验证声床和对象，混合场景使用合成数据验证。

## 对象扩散度和离线增益

重新运行 bash script/build_mpegh.sh 后，mpegh3ddc 通过 -oam-spread 请求版本 2 的 timeline.csv。版本 2 在六列后追加均匀扩散标志、水平角宽、垂直角宽和深度。均匀模式将同一角宽用于两个方向，深度填 0。未请求此选项的应用仍得到版本 1。旧后端缺少扩散数据时报告中 spread_events 为 null，版本 2 则统计任一扩散分量非零的对象事件数。

自主渲染器对每个关键帧在局部切平面构造椭圆，投射到单位球面后混合中心及八个方向的扬声器功率，再归一化。零扩散沿用点声源路径。该算法是近似渲染，尚未验证标准一致性。

在 -o 和 --render-core 或 --speakers 下可追加 --object-trim 1 -6 调低第一个对象 6 dB。可重复指定不同对象，范围为 -120 至 +24 dB。序号对应回调分轨，调整发生在信号叠加前，仅影响 core-mix.wav 和 objects-rendered.wav。它是离线编辑参数，未映射到 MAE 组权限或节目预设。原始对象、时间轴和后端 mix.wav 保持原样。

## 直接读取压缩帧和对象轨迹

从仓库根目录执行以下命令。只导出元数据时使用 Python 标准库，无需 NumPy 或音频解码后端。

```sh
python3 -S EngineSources/Sources/mpegh3ddc/mpegh3ddc \
  EngineSources/Vendor/libmpegh/smoke_test_suite/inp/sine_1khz_cicp6.mp4 \
  --metadata-only -o build/mpegh3ddc-metadata
```

core.py 读取元素类型、噪声填充和 IGF 配置、扩展元素长度及低延迟 OAM 配置。MHAS 报告中的 core 对首个单声道元素统计独立帧、频域帧和 LPD 帧，并列出第一帧的可读字段。频域帧解析至窗序列、窗型、最高比例因子频带和短窗分组。--native 自行解码支持的压缩频谱，--synthesize 从后端频谱自行合成 PCM。超出该解析范围时请检查 core.limit 或配置中的 element_limit。

direct-oam.csv 直接从帧内或预测编码的对象数据生成，包含表头。sample 按每帧 1024 个核心采样点计数，不包含播放器延迟或编辑列表补偿。支持单配置码流中位于首个音频元素之前的一个低延迟 OAM 扩展，可包含多个对象，更新间隔为 256、512 或 1024 个采样点。子帧仅在元数据存在时输出。输出对象序号从 1 开始。普通音频解码也保留此文件与后端回调的 timeline.csv 供交叉检查。渲染前逐行比对两份轨迹的采样位置和对象序号。完全匹配时采用直接解析的空间参数，否则保留后端轨迹。报告的 render_metadata 标明实际来源。分片扩展暂不支持直接解析。多对象、稀疏子帧和固定参数由合成数据测试，真实样本覆盖单对象与 24 个离散对象。

## 频域 PCM 合成

在仓库根目录重新构建带频谱回调的后端，然后指定 --synthesize。此选项自动启用 --render-core。

```sh
bash script/build_mpegh.sh
EngineSources/Sources/mpegh3ddc/mpegh3ddc \
  EngineSources/Vendor/libmpegh/smoke_test_suite/inp/sine_1khz_cicp6.mp4 \
  --synthesize --cicp 19 -o build/my-synthesis
```

synthesis.py 从后端逆变换之前的浮点频谱合成核心 PCM。利用整频格或半频格调制和逆 FFT 实现余弦及正弦逆变换，按通道维护重叠区。支持 1024 点长块、8 个 128 点短块、过渡窗、正弦窗和 KBD 窗。沿用后端频谱的缩放约定，每个逆变换使用 1/N 的归一化。频谱记录临时占用约每通道每帧 4128 字节，成功后移除。

合成结果与后端渲染前 PCM 逐采样核对，report.json 的 synthesis 记录峰值误差、均方根误差与信噪比。峰值误差大于 0.0001、频谱记录不全、通道顺序不符、存在 FAC 或无效的变换核标志时停止输出。该阈值是工程检查，未经过 ISO 一致性认证。通过检查后，bed.pcm、objects.f32、对象分轨和 core-mix.wav 使用自主合成结果，mix.wav 仍为后端参考混音。仅使用 --synthesize 时，压缩频谱熵解码、反量化、频域工具及验证用参考 PCM 仍依赖修改过的 libmpegh。仓库八个测试文件均为单传输信号，不能据此确认多通道频谱合成的兼容性。

## 量化频谱重建

使用 bash script/build_mpegh.sh 重新构建后端后，可以把上例的 --synthesize 换成 --dequantize，输出目录改为另一个新路径。此选项同时启用本地 IMDCT 和声床、对象渲染。

quantization.py 从有符号整数重建频谱幅度，按 4/3 次幂还原系数并应用四分之一倍频程比例因子。短窗组共享首窗的频带增益，未启用的频带补零。量化整数仍由 libmpegh 提供。单传输信号、44.1 或 48 kHz、普通 SCE 频域帧可从码流直接读取比例因子、短窗分组并生成频带边界。其他模式仍依赖后端提供相应数据。每个声道每帧增加 4648 字节的临时记录，成功后删除。

report.json 中 synthesis.spectral_values 为逐点核对的频谱值总数，spectral_peak_relative_error 为最大相对误差。重建频谱通过核对后送入自主合成器，后端浮点频谱仅用于对照。存在噪声填充时直接拒绝此模式，若 TNS、预测或其他频域处理造成任一频谱值的相对误差超过 0.000001，也会中止并报告帧号与声道号。此限制用于避免误将不完整频谱送入合成器。当前真实样本验证范围为单信号、48 kHz、每帧 1024 采样点。

## 比例因子解码

--dequantize 在支持的模式下使用 scalefactors.py 解析长时后置滤波器、频域预测及混叠对称标志，再以全局增益为起点解码比例因子差分。差分表采用 ISO/IEC 14496-3 的比例因子字母表，按前缀长度和字典序排列。比例因子在同一帧内跨短窗组累积。各组首窗的有效频带逐项与后端记录核对，任何不一致都会终止本次输出。通过后，新构造的反量化输入仅从后端复制量化整数。

report.json 的 synthesis.scale_source 为 bitstream 时，scale_values 表示从压缩帧读取的比例因子总数，含各帧的初始增益。backend 表示使用后端提供的比例因子。实测文件为 48 kHz，44.1 kHz 共享频带划分，尚缺该采样率的真实测试文件。此路径未独立解码频谱整数或实现预测滤波。

## 已解码对象重新渲染

保留原生输出目录中的 report.json、浮点文件和轨迹，即可重新选择布局与总增益。重新渲染从原始 PCM 开始，不继承第一次渲染的对象增益调整。输出应为新文件。检查返回的 core_clipped_values 是否为零。

```sh
python3 "$tool/rerender.py" build/objects-native --cicp 19 --gain-db -6 -o build/mix-714.wav
python3 "$tool/rerender.py" build/objects-native --cicp 13 --gain-db -6 -o build/mix-222.wav
```

一份 48 kHz、7,888 帧的 mha1 实测文件含 24 个 SCE 和 24 个离散对象。逐路比较共 193,855,488 个浮点值，最大绝对误差约 8.35e-7，22 路非静音对象信噪比均超过 122 dB，两路全静音。该结果只衡量渲染前信号，不代表格式转换、响度处理或混音与参考后端等效。

## 低频效果声道

LFE 元素隐含频域模式，不读取普通 SCE 的核心模式和 TNS 存在位。每路使用独立的频谱历史和合成缓冲。原生报告 lfe_frames 按元素累计帧数。test_lfe.py 构造 5.1 声床，在第 4 路编码一个低频频谱系数，逐样本比对参考后端，再验证立体声、7.1.4 和 22.2 的路由。测试覆盖长窗与算术上下文重置，尚未用独立编码的真实 LFE 节目验证。

## 耳机输出

原生解码或已有原生分轨重渲染时，在浮点域将虚拟扬声器信号分别与左右耳响应卷积，逐耳求和，再应用总增益，最后量化为 24 位双声道。保留卷积尾音。--native 的耳机输出为 core-mix.wav，objects-rendered.wav 保留对象的虚拟扬声器预览。--gain-db 仅改变最终混音，不写入独立分轨。

```sh
python3 -m venv build/ears-env
build/ears-env/bin/python -m pip install numpy scipy h5py
build/ears-env/bin/python "$tool/mpegh3ddc" "$input" --native --cicp 19 \
  --sofa build/kemar.sofa --gain-db -9 -o build/headphone-decode
build/ears-env/bin/python "$tool/rerender.py" build/objects-native --cicp 19 \
  --sofa build/kemar.sofa --gain-db -9 -o build/headphones.wav
python3 "$tool/rerender.py" build/objects-native --cicp 6 \
  --brir build/room --gain-db -6 -o build/room.wav
```

- --sofa 读取外部 SimpleFreeFieldHRIR 文件。要求球坐标角度制、单一测量半径、正前为 +X、上方为 +Z、接收器依次为左耳和右耳。按球面最近方向选取测量，LFE 使用正前方响应。支持非负整数采样延迟，异采样率时使用多相重采样并修正滤波器增益。报告列出实际测量角度与零起始索引。未实现头部跟踪、方向插值或个性化校正。
- --brir 只需 NumPy。目录内按虚拟扬声器顺序放置 speaker-001.wav 等文件，包括 LFE。每个文件为同采样率、最长两秒、左右耳顺序的 16/24/32 位有符号整数 PCM 立体声 WAV。不同长度用零补齐，长响应的内存和运算开销较高。
- 两种模式互斥。core_samples 是原始样本数，output_samples 包含 filter_samples 减一的尾音。检查 core_clipped_values 并按需调整总增益。示例增益不保证适合其他录音或响应。
- 本地实测使用 MIT KEMAR normal pinna，来源 https://sofacoustics.org/data/sofatoolbox_test/MIT_KEMAR_normal_pinna.sofa 。响应文件未随源码分发。测量数据的许可和署名应单独核实。当前实现为虚拟扬声器双耳渲染，未通过 MPEG-H 双耳一致性认证。

## 输入声床布局

节目参考布局和单个声道信号组都可使用布局编号、逐声道扬声器索引或灵活坐标。组内声明优先。geometry.py 展开 1° 或 5° 角度、索引和左右对称配对。报告中的 flexible_speakers 按信号顺序记录方位角、仰角及低频标记。未知方向或声道数不匹配时拒绝渲染。屏幕相对位置使用标称角度，尚未按实际屏幕宽度重新计算。多个低频声道按出现顺序匹配。test_layout.py 使用合成配置、压缩帧和逐声道脉冲核对解析边界与声道顺序。

## 实际扬声器位置和到达时间补偿

原生解码和 rerender.py 均支持 --speakers 指定实测方向。水平阵列将有高度的声源投影到水平面再进行 VBAP，正上方或正下方的信号按等功率分配到非 LFE 声道。可选 --calibration 读取与目标声道顺序完全一致的测量数组，包含 LFE。也可以直接配合 --cicp 使用。

```sh
python3 "$tool/rerender.py" build/objects-native --speakers "$tool/speakers.json" \
  --calibration "$tool/calibration-example.json" --gain-db -6 -o build/room-example.wav
```

示例数值仅用于测试。distance_m 为各音箱至听音位的距离，范围 0.01 至 100 米。可选 latency_ms 为设备额外延迟，范围 0 至 500 毫秒。可选 trim_db 为距离补偿之外的声道增益，范围 -120 至 24 dB。两个可选数组默认全零。若设备已经校准，请避免重复校正。

按声速 343 m/s 估计传播时间并叠加设备延迟，将各路对齐到最晚到达的一路。按自由场声压随距离衰减的模型，将各路幅度乘以自身距离与最大距离的比值，再应用 trim_db。非整数延迟使用 33 点 Kaiser 窗 sinc 滤波，所有声道共同增加 16 个采样点延迟。报告 calibration 给出每声道延迟、共同延迟和线性增益。output_samples 包括滤波尾音。补偿仅作用于声床和对象合成的最终扬声器输出，不改动原始分轨和预览，与耳机模式互斥。该模型不校正房间反射、分频器或扬声器自身频响。

## 应用 MAE 场景

在 --native 或 rerender.py 命令中加入 `--scene settings.json`。省略该选项时保持原始混音。文件写入 `{}` 可显式选择节目默认开关状态。示例中的数字须替换为报告 mae 数组实际给出的 ID。

```json
{
  "preset": 2,
  "groups": {"3": {"gain_db": 1}, "6": {"on": false}},
  "switches": {"1": 7}
}
```

先应用预设，再按开关组 ID 选择唯一成员组。允许关闭的开关组可用 null 关闭。普通组可按节目权限开关。gain_db 是叠加于预设之上的 dB 偏移，合计增益必须在组允许的范围内。禁止同时使用离线 --object-trim。报告 interaction 列出解析后的组状态和按传输信号排列的线性增益。状态作用于声床和对象混音，原始 PCM、分轨 WAV 和 OAM 不变。重新渲染时需再次指定场景设置。

支持单配置，首帧前需要一个主场景，来源为 MHAS 类型 3 包或配置扩展 3。后续主场景包在下一音频帧起点生效。仅适用于零起始元数据元素直接对应传输信号的声床和离散对象。不支持非中性距离因子、扩展预设、响度补偿数据集、重叠成员和辅助流场景。测试使用真实单信号压缩音频和合成场景，互斥组逻辑单独测试。没有场景的文件仍可通过 --object-trim 离线调节。


在 groups 中设置 `{"3":{"azimuth":-30,"elevation":12}}` 可调整第 3 组离散对象的方向。方位角以 1.5° 为步长，左正右负。仰角以 3° 为步长，上正下负。各轴数值是相对原始 OAM 位置的偏移，分别替换预设中对应轴的偏移。未指定的轴沿用预设。超出组权限、预设锁定、非量化值或尝试移动声床时会拒绝输出。方向变换在扩散和扬声器增益计算前执行，原始轨迹保持不变。

同一设置文件逐场景校验。interaction.object_offsets 按对象顺序列出偏移，interaction.updates 记录发生变化的场景及其采样位置。更新时保留前一段的对象增益插值，切换点直接采用新状态，不做交叉淡化。要求更新严格按时间排列，每个变化点均有对应的对象元数据事件。场景时间以 1024 采样点核心帧为单位。测试覆盖声床与对象中途静音、左右位置覆盖及边界检查，未使用独立编码器生成的动态 MAE 节目。

## 最终输出的节目响度归一化

原生解码和重新渲染都可指定 --target-lufs，需在运行环境安装 SciPy。与 --gain-db 互斥。示例中的 -23 是可选目标。

```sh
build/ears-env/bin/python "$tool/rerender.py" build/objects-native --cicp 6 \
  --target-lufs -23 -o build/programme-51.wav
build/ears-env/bin/python -m unittest discover -s "$tool" -q
```

loudness.py 使用 ITU-R BS.1770-5 附件 1、附件 3 的 K 加权、400 ms 窗和 100 ms 步长，按方位和高度加权，排除独立 LFE。测量对象为扬声器校准或耳机卷积后的最终浮点输出。以 -70 LUFS 和相对 -10 LU 两次门控求积分响度，统一调整所有输出声道。临时文件每采样点每声道占 8 字节，处理结束自动关闭清理。分轨和对象预览保持原电平。

loudness.input_lufs、output_lufs 分别表示调节前及按实际增益重新计算门控后的量化前响度。低于绝对门限或不足 400 ms 时返回 null，并且不提升增益。为避免削波，所有声道的采样峰值上限设为 -1 dBFS，可能使结果低于目标。sample_peak_limited 表示峰值约束限制了目标增益。该上限不保证重建真峰值。整段统一增益不会解码 MPEG-D DRC 动态增益序列，也不替代 MAE 响度补偿。

## 长时后置滤波

重新运行 `bash script/build_mpegh.sh` 后，构建适配器会另行导出 libmpegh ROM 中的 44 个滤波常量到 .build/libmpegh/ltpf.bin。仅在使用 LTPF 时读取。原生滤波器 ltpf.py 在 IMDCT 重叠合成后处理每路 PCM。共享音高的双声道仍保留各自的历史。滤波器按反馈延迟分块运算，参数变化时通过自相关方程求解 24 阶预测器并衰减切换残差。ltpf_channel_frames 统计显式启用的声道帧，不包含关闭时的延续段。

test_ltpf.py 使用单声道压缩帧构造开启、关闭、连续变调及不同强度的测试，并分别写入 48 kHz 和 44.1 kHz 配置。test_stereo.py 验证双声道共享音高。测试与后端对照渲染前波形，使用合成参数，不能代表独立编码器生成的真实 LTPF 节目或特定配置文件的一致性。

## 长窗频域预测

运行 `bash script/build_mpegh.sh` 生成 .build/libmpegh/fdp.bin。文件保存 libmpegh ROM 中两组各 129 项的预测系数。fdp.py 自行计算谐波位置、尺度表和量化幅度表。只在需要预测时加载系数。原生模式对每路维护两帧整数历史，在噪声填充后、立体声处理与 TNS 前恢复预测频谱。44.1 和 48 kHz 的 1024 点长窗按 132 条谱线维护状态。短窗、无编码频带及独立帧会清除历史，独立帧自身的编码值仍供后续使用。fdp_channel_frames 统计包含间距字段的声道帧。

test_fdp.py 用合成预测参数修改实际压缩帧，比对独立参考后端的渲染前 PCM，同时检查关闭预测时的基线、全部 256 个间距的谐波范围、整数饱和和状态重置。尚未覆盖真实 FDP 编码节目或时域编码中的 TCX 预测。

## 双声道复数预测

重新运行 `bash script/build_mpegh.sh` 生成 .build/libmpegh/mdst.bin，包含现有 libmpegh ROM 中的 20 组七抽头滤波系数，遵循该库授权要求。只在复系数模式下加载。stereo_prediction.py 以两条比例因子频带为预测单元，解析窗组掩码、方向、频率或时间差分。实系数模式直接重建残差，复系数模式对下混频谱做对称延拓和卷积，计算正交分量。每个双声道元素独立保存历史，短窗逐窗更新。报告 predicted_pairs 按启用预测的双声道元素帧计数。

test_prediction.py 用单声道压缩数据重组双声道帧，覆盖不同预测方向、实系数及复系数、前帧引用、部分频带、长短窗、M/S 与独立窗交替。每个声道对照后端渲染前 PCM。尚未用独立编码器生成的真实复数预测节目验证。

## 立体声噪声填充

在开启噪声填充的共窗双声道元素中，右路参数为 1 至 31 时进入立体声填充。原生解码器根据预测方向取得上一帧的和或差频谱，独立帧使用零历史。只对达到填充起点且整窗组量化为零的频带引入历史信号。在缩放前按窗组计算缺失能量并限制增益，部分缺失频带只填充零值。与复系数预测同时启用时拒绝解码。报告中的 stereo_fill_frames 按启用该工具的双声道元素帧计数。

test_stereo_fill.py 在重新封装的实际压缩帧中设置填充参数，覆盖无 M/S、分频带 M/S、全频 M/S 和实系数预测。逐声道对照后端渲染前 PCM，同时对比关闭填充的输出。未覆盖真实独立编码器的立体声填充节目、IGF 联合处理或连续多帧短窗。

## 智能间隙填充（IGF）

运行 `bash script/build_mpegh.sh` 生成 .build/libmpegh/igf.bin。构建时从既有 libmpegh ROM 导出 65 张累积概率表和上下文偏移，共 3636 字节。原生路径使用 igf.py 自行计算长短窗频带、预测包络、解码残差、映射分块、白化并按窗组补足频带能量。保留已有的非零频谱系数。report.json 中 igf_channel_frames 统计激活非零包络的声道帧。

支持 SCE 和独立分块或联合分块 CPE，包括 M/S、复数预测和共享 TNS。独立帧和窗型变化重置包络预测，全零标志还重置分块及白化历史。启用独立噪声增强时，普通噪声填充为各分块生成单独的随机序列，长窗 FDP 预测区与主频谱同步。TNF 在候选频谱上估计滤波系数，仅写回原来的零值位置。tnf_channel_frames 统计码流开启 TNF 的声道帧，含因能量不足而旁路的帧。联合分块支持无掩码、逐带或全带 M/S 及实系数预测。联合 TNF 在左右声道还原后滤波，耦合频带中任一侧已有编码值时保护两侧。尚不支持独立分块噪声与立体声填充同时使用。

test_igf.py 使用已有单声道压缩帧，另写包络和分块数据，逐采样比较渲染前的参考 PCM。26 组组合覆盖全零、单频带、连续多频带、三种白化模式、独立双声道、低分辨率、短窗、TNS 两种顺序、共享 TNS、M/S、复数预测、FDP、独立噪声与 TNF。联合分块用例覆盖单侧空包络、短窗、三种白化模式、不同掩码、跨帧预测和 TNF。另固定白化和包络比较 TNF 开关效果。尚未用独立编码器生成的真实 IGF 音乐节目验证。

## 混叠对称性与逆变换核

每路独立维护前一块的对称性。独立帧从码流读取初始状态。按前、当前两位依次选择半频格余弦（00）、从 1 起算的整频格正弦（01）、从 0 起算的整频格余弦（10）、半频格正弦（11）。一组短窗的首块使用帧边界状态，其余七块使用当前对称性。重叠缓冲保留前一帧已经加窗的后半段。

test_alias.py 用直接三角级数核验 128 和 1024 点变换，并重写单声道测试流的对称性和全局增益。长窗切换和固定对称性短窗与 libmpegh 对照。短窗切换及部分停止窗的 libmpegh 输出存在差异，原生路径按 Fraunhofer 播放结果验证。这些组合未通过 ISO 一致性认证，--synthesize 在参考 PCM 偏差过大时仍会中止。

可选的第二套比对仅在测试时加载外部共享库。在本目录运行以下命令，将环境变量指向本地构建的 Fraunhofer mpeghdec 动态库。比较五组各 20 帧的流式输出，每组核对前 19 帧，最后一帧留在播放缓冲区。未指定动态库时跳过该项。

```sh
MPEGH_TEST_LIBRARY="$PWD/../../../build/alias-ref/lib/libmpeghdec.dylib" ../../../build/ears-env/bin/python -m unittest test_alias -v
```

## MP4 播放时间轴

```sh
./mpegh3ddc input.m4a --native --apply-edits --cicp 19 -o edited
python3 rerender.py edited --cicp 6 -o edited-5.1.wav
```

默认保留核心采样时钟。指定 --apply-edits 后，根据所选 MPEG-H 轨道的 edts/elst、mdhd、stts 和电影 mvhd 计算 WAV 的播放时间。支持版本 0 和 1、正常播放速率、空编辑（静音）、跳剪、重复片段及重新排序。无编辑列表时保留完整音频，不推测编码延迟。按累计播放时长舍入至最近采样点，避免逐段舍入产生漂移。

原始 OAM 事件和 MAE 更新先在核心时钟上驱动渲染，随后按编辑列表截取混音、对象预览和每路对象 WAV。校准、耳机卷积及响度测量在编辑之后进行，卷积尾音可使最终混音长于分轨。单段连续音频直接截取，多段编辑使用临时浮点文件。rerender.py 自动沿用报告中的编辑方案。

report.json 的 track_timing 保留轨道时基和原始编辑记录。edit_spans 中 output 和 source 分别为播放和核心时钟的起始采样点，length 是采样点数，source 为空表示静音。presentation_samples 是后处理之前的播放长度，core_samples 和 object_samples 保留解码长度。bed.pcm、objects.f32、direct-oam.csv 与 timeline.csv 均按原始核心时钟保存，以便重新渲染。播放采样点 p 在所属段内对应 source + p − output。

当前限制为单轨可解封装 MP4、每访问单元一帧、每帧 1024 点，允许末帧标记为较短时长。不处理 ctts、非正常速率、零长度编辑或超出解码范围的媒体请求。随项目提供的四个正弦 MP4 使用零速率编辑，默认解码不受影响，显式应用时报告错误。test_edits.py 在临时副本上测试正常速率，并以合成对象测试静音、重复和逆序片段。

## HOA 环境声

当配置包含一个尾随 HOA 信号组，且扩展元素为单层环境 HOA 或环境声与方向信号组合 时，--native 会解析 HOA 配置和每帧增益修正，输出 hoa.f32。系数按 ACN/N3D 顺序保存，从零阶到配置阶数逐项排列。当前支持 0 至 6 阶、1024 点帧、普通增益修正和跨帧独立状态。

render.py 根据真实球谐函数建立目标扬声器的正则化最小二乘解码矩阵。床声道、Object 和 HOA 在同一核心采样时钟上相加。rerender.py 可从已保存的 hoa.f32 重新选择扬声器布局、SOFA 或 BRIR 处理。

方向通道类型切换、空间预测、参数化向量信号、NFC、屏幕相对 HOA、相位移位去相关、子带预测和辅助 HOA 层暂不接受。当前验证使用自主构造的一至六阶压缩码流，一至三阶与 Ittiam libmpegh 后端的渲染前 HOA 系数逐采样比对，信噪比超过 121 dB。该测试不代表 ISO 一致性认证。

hoa.f32 使用小端交错 float32，每个采样时刻有 (order+1)² 个系数。构建脚本从 libmpegh ROM 导出方向、倾角余弦和增益窗到 hoa.bin（5208 字节），沿用该库的数据许可。原生路径自行计算球谐函数和解码矩阵。当前输出矩阵采用整体能量归一化，跳过 LFE，尚未验证与标准扬声器渲染器的等价性。

在 macOS arm64 上先从项目根目录运行 bash script/build_mpegh.sh，再在本目录运行 bash build_hoa_probe.sh 和 python3 -m unittest test_hoa -v。可选探针只用于对照测试，未构建时跳过系数对比。四至六阶仅验证尺寸和数值，混合声床、对象与声场使用合成脉冲验证。未验证真实 HOA 节目、域切换的时延补偿或 MAE 与 HOA 联动。

### HOA 方向信号

用 bash script/build_mpegh.sh 更新数据文件。hoa-directions.bin 保存从 libmpegh ROM 导出的 900 个方位角与对应倾角余弦（7200 字节，沿用该库许可）。原生路径计算各方向的实球谐基，使用正弦平方窗在相邻方向间逐采样插值。方向通道与固定环境声通道共用增益恢复，按实际传输通道数解码，按目标阶数展开。方向信号属于 HOA 声场，不计入独立 Object 数量。

test_hoa.py 使用二阶测试流对照静止、移动、双方向以及方向编号为零的情况。每组 12 帧，逐采样对照参考渲染前的九路系数。类型 3 的非活动通道与方向编号 0 语义不同，当前拒绝前者。尚未验证真实移动声源节目。

### HOA 附加环境系数

支持类型 2 通道。独立帧指定初始分配，后续帧按各传输通道的状态保持、释放或重新分配系数。索引范围由最低环境阶数和可传输最高阶数决定。对直接传输的系数先恢复动态增益，再写入相应的 ACN 位置。释放帧仍保留原系数，下一帧可切换到新系数或方向信号。没有分配历史、保留状态、重复或越界编号会中止解析。

test_hoa.py 使用二阶重组码流核对单系数、双系数、方向与环境并存、跨帧重分配以及环境释放后转为方向信号。当前仍不支持方向直接切换为环境系数、非活动通道和空间预测。

## 从自主解码结果单独试听对象

在仓库根目录执行，输入目录需要保留 report.json、timeline.csv、bed.pcm、objects.f32 和相关元数据。输出路径须为新文件。

```sh
python3 EngineSources/Sources/mpegh3ddc/rerender.py build/native-render --cicp 2 --solo-object 1 -o build/solo-1.wav
python3 EngineSources/Sources/mpegh3ddc/rerender.py build/native-render --cicp 6 --object-trim 1 -3 -o build/adjusted.wav
```

编号从 1 开始，与 object-001.wav 等分轨对应。--solo-object 仅保留指定对象及其空间运动，排除声床和其他信号。--mute-object 静音指定对象，保留其余混音。两种选项互斥，各自可重复指定多个编号。--object-trim 接受 -120 至 +24 dB，仅可用于保留的对象。上述离线编辑与 --scene 互斥。重渲染从原始浮点信号重新计算，不继承上次的混音增益和对象调整。

### 双扬声器后方定位

当水平布局只有两只非低频扬声器且两者不相对时，以两只扬声器方向的角平分线为前方，将后半球方向按左右位置镜像到前半球，再求等功率 VBAP 增益。正后方在左右等量输出。此规则作用于声床与对象，适用于整体旋转的立体声布局。它无法在双扬声器上区分前后镜像位置，耳机空间试听建议采用多声道虚拟布局并加载 SOFA 或 BRIR。

## macOS App 集成

运行 `bash script/build_and_run.sh --build`。首次构建会在 build/mh-app-env 创建独立 Python 环境并安装 NumPy 和 PyInstaller。本机使用 Python 3.13。部署时 Python、NumPy、独立 C 算术解码加速库及模型表随 MPEGH3DDC 目录打包。libmpegh 位于另一个 MPEGH 目录。两者各自解码、渲染和产生对象数据，失败时不切换引擎。构建仍使用 libmpegh 导出的只读模型数据。两个引擎共享 App 的文件导出、音频输出和监视器界面。

- 在 360RA 解码页的解码引擎中选择 mpegh3ddc，并勾选音频对象。Object_NN.wav 为单声道浮点 PCM，Object_Trajectories.csv 首行为 MPEGH-OAM、版本 2、采样率、对象数。后续字段依次为起始采样点、对象编号（从 1 起）、方位角（正左）、仰角（正上）、半径、线性增益、均匀扩散标记、扩散宽度、高度、深度。角度单位为度。
- 播放 MPEG-H 文件后，在输出设置选择 mpegh3ddc 和 CICP 布局。音频对象页 M 为静音，S 为独奏。选择多个 S 时只保留所选对象，声床不参与独奏。控制不会改写源文件或导出的分轨。切换引擎清除对象选择，播放器转到解码页时传递当前引擎和布局。
- 播放器使用私有版本 3 时间线，末列为当前帧对象峰值乘以增益。对象坐标按 X 向右、Y 向前、Z 向上换算。球形和房间视图对半径超过 1 的点按比例投影到单位球，CSV 保留原始半径。房间视图以一半高度为水平面。
- App 原生路径支持单配置、声床在前和离散对象在后的频域流。保留核心采样时钟。多声道 WAV 输出 24 位，超满幅值会削波并写入日志，独立对象保留浮点精度。
- `bash script/native_mpegh_test.sh` 验证解码导出、播放、监视器坐标、对象控制和双引擎切换。可追加本地 JENNIE 测试文件路径，额外核验前两秒的 24 对象分离和 22.2 路由。

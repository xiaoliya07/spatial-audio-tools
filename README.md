# Spatial Audio Tools

Spatial Audio Tools 的核心功能是在 macOS 上将消费端 Dolby 音频解码为最高 9.1.6（16 声道）的多声道 PCM，并将支持的对象音频重构为 ADM BWF。应用内也可浏览 Apple Music 曲库和管理下载。

## 主要功能

### Dolby 音频解码

| Dolby 格式 | 扬声器 PCM 输出 | ADM BWF 重构 |
| --- | --- | --- |
| AC-3（Dolby Digital） | 2.0、3.1、5.1 | — |
| E-AC-3（Dolby Digital Plus） | 2.0、3.1、5.1。Blu-ray Profile（8 声道）另支持 7.1 | — |
| E-AC-3 JOC（Dolby Digital Plus with Dolby Atmos） | 2.0 ～ 9.1.6 | 最多 15.1 元素，保留支持的对象轨迹 |
| TrueHD（声道型） | 2.0、5.1、7.1 | — |
| Dolby TrueHD with Dolby Atmos（对象型） | 2.0 ～ 9.1.6 | 11.1、13.1 或 15.1 元素，取决于源文件 |
| Dolby TrueHD with Dolby Atmos（声道型沉浸音频，CBI） | 2.0、3.1、5.1、7.1、7.1.4 | — |
| AC-4 IMS | 2.0 沉浸式立体声 | — |
| AC-4 声道型 | 随源呈现，例如 5.1、5.1.4 或 7.1.4 | — |
| AC-4 A-JOC（L3/L4） | 2.0 ～ 9.1.6 | 15.1 或 20.1 元素，取决于源文件 |
| AC-4 PBDE（多呈现） | 随所选呈现布局 | 支持可重构的呈现 |

扬声器布局表示 PCM 输出的声道配置。ADM BWF 保存音频元素及其元数据，元素数量由源音轨决定。

可以检查音轨和 AC-4 呈现，批量导出多声道 WAV／CAF 或独立声道 WAV，也可将支持的对象音频重构为 ADM BWF。Dolby Reference Player 与 TrueHD 解码需要 Rosetta 2。

播放器支持本地播放列表、同步歌词、扬声器和耳机双耳监听。可在播放时查看声道电平和 3D 对象位置。双耳设置可调整 SOFA／HRTF 耳机响应、头部追踪和虚拟房间。

JOC 的 ADM 重构范围见 [SpecJOC 文档](EngineSources/Sources/SpecJOC/README.md)。

### Apple Music

在专用页面搜索 Apple Music 曲库、浏览专辑与曲目、查看可用音质并管理下载任务。下载和音源获取由独立的 `amdl` 后端负责。构建时可从本机的 amdl 工程打包该后端。后端项目见 [itouakirai/apple-music-downloader](https://github.com/itouakirai/apple-music-downloader)。

### 附加功能

- 播放和解码 MPEG-H 3D Audio 与 Audio Vivid。[MPEG-H 3D Audio](docs/360RA-INTEGRATION.md) · [Audio Vivid](docs/AUDIO-VIVID-INTEGRATION.md)
- 整理 ADM 对象、试听并导出 ADM BWF。[ADM 优化](EngineSources/Sources/ADMOptimizer/README.md)

## 构建与运行

需要 Apple Silicon Mac、macOS 14 或更新版本、Xcode，以及本机安装的 FFmpeg（含 `ffmpeg` 和 `ffprobe`）。默认从 `/opt/homebrew/bin` 查找 FFmpeg，也可以设置 `FFMPEG_BIN_DIR`。

```sh
./script/build_and_run.sh
```

构建脚本会生成并打开 `build/Spatial Audio Tools.app`。启用 AC-4 解码前，先运行 `bash EngineSources/Sources/SpecAC4/build_backend.sh`，再构建应用。

ADM 优化所需的 Numba 运行库可通过 `script/prepare_adm_optimizer_runtime.py` 从本机 Python 环境补齐。

构建与解码验证记录见 [验证文档](docs/VERIFICATION.md)。

GitHub Releases 提供 macOS 应用和完整构建源码。

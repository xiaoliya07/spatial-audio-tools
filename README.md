# Spatial Audio Tools

在 macOS 上解码和播放 Dolby 音频，批量导出 PCM，或将支持的对象音频重构为 ADM BWF。应用内也可浏览 Apple Music 曲库和管理下载。

## 主要功能

### Dolby 音频解码

| 格式 | 支持的音频或呈现 |
| --- | --- |
| Dolby Digital | AC-3 |
| Dolby Digital Plus | E-AC-3、Dolby Atmos（JOC） |
| Dolby TrueHD | TrueHD、TrueHD Atmos |
| Dolby AC-4 | IMS、声道型呈现、A-JOC |

可以检查音轨和 AC-4 呈现，批量导出多声道 WAV／CAF 或独立声道 WAV，也可将支持的对象音频重构为 ADM BWF。部分格式需要下方所列运行库。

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

GitHub 版省略「Dolby Atmos 渲染器」模块，即将 ADM BWF 编码为 E-AC-3 JOC 的功能。

Dolby 音频解码与 ADM BWF 重构仍是项目功能。构建脚本在本机提供 `EngineRuntime/DRPCore` 时会构建 Dolby Reference Player 和 TrueHD 解码工具。GitHub 源码归档未附带这套原厂解码运行库。

ADM 优化所需的 Numba 运行库可通过 `script/prepare_adm_optimizer_runtime.py` 从本机 Python 环境补齐。

构建与解码验证记录见 [验证文档](docs/VERIFICATION.md)。

GitHub Releases 提供带版本号的源码归档。macOS 应用可按上述步骤在本机构建。

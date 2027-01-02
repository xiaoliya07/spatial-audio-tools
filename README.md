# Spatial Audio Tools

Spatial Audio Tools 是 macOS 上的 Dolby Atmos 音频解码与播放工具。核心功能是将 Dolby Atmos 音频解码为最高 9.1.6（16 声道）的多声道 PCM，或将支持的对象音频重构为 ADM BWF。应用也提供独立的 Apple Music 页面。

## 主要功能

### 空间音频播放器

- **本地播放与实时空间视图**。打开支持的空间音频文件，边听边在 3D 对象监视器里查看音频对象的位置变化和声道电平。可以按扬声器布局输出多声道音频，也可以切换到耳机双耳监听。
- **逐句与逐字歌词**。读取本地文件内嵌或同目录的歌词，随播放进度滚动。带逐字时间轴的歌词会跟随演唱逐字高亮，有翻译时可切换显示。
- **为本地歌曲匹配 Apple Music 歌词**。可依据歌曲标签联网匹配，获取曲库提供的逐字歌词和翻译。遇到多个版本时，可从同步菜单中选定对应专辑。
- **全窗口播放与动态封面**。可在完整封面和歌词视图之间切换，iPhone 窄屏比例使用紧凑布局。曲库提供动态封面时，可通过同步按钮获取并在播放页展示。

### Dolby Atmos 音频解码

| Dolby 格式 | 扬声器 PCM 输出 | ADM BWF 重构 |
| --- | --- | --- |
| AC-3（Dolby Digital） | 2.0、3.1、5.1 | — |
| E-AC-3（Dolby Digital Plus） | 2.0、3.1、5.1。<br>Blu-ray Profile 支持 7.1 | — |
| E-AC-3 JOC（Dolby Digital Plus with Dolby Atmos） | 2.0～9.1.6 | 15.1 元素 |
| Dolby TrueHD | 2.0、5.1、7.1 | — |
| Dolby TrueHD with Dolby Atmos（MLP FBA 16ch） | 2.0～9.1.6 | 11.1、13.1 或 15.1 元素，取决于源文件 |
| AC-4 IMS | 2.0 沉浸式立体声 | — |
| AC-4 声道型 | 随源呈现，例如 5.1、5.1.4 或 7.1.4 | — |
| AC-4 L3／L4 (A-JOC) | 2.0～9.1.6 | 15.1 或 20.1 元素，取决于源文件 |
| AC-4 PBDE（多呈现） | 随所选呈现布局 | 支持可重构的呈现 |

扬声器布局表示 PCM 输出的声道配置。ADM BWF 保存音频元素及其元数据，元素数量由源音轨决定。TrueHD 的 CBI 呈现在应用中支持最高 7.1.4 PCM 输出。

#### App 输出

- **杜比全景声**。将支持的对象音轨重构为 ADM BWF，保留音频元素和支持的空间元数据。
- **多声道 PCM**。按所选扬声器布局导出多声道 WAV／CAF 或独立声道 WAV，支持的格式最高可输出 9.1.6（16 声道）。
- **双耳渲染**。将空间音频渲染为耳机用的两声道输出，支持实时监听，并可将支持的音源导出为双耳 WAV。

JOC 的 ADM 重构范围见 [SpecJOC 文档](EngineSources/Sources/SpecJOC/README.md)。

### Apple Music

在专用页面搜索 Apple Music 曲库，浏览歌曲、专辑、艺人、播放列表和音乐视频，查看可用音质并管理下载任务。

| 内容 | 支持的类型 |
| --- | --- |
| 音频 | AAC 高品质、ALAC 无损、杜比全景声。支持单曲下载，以及按专辑、播放列表或艺人批量加入队列。 |
| 歌词 | LRC 歌词、TTML 逐句歌词、TTML 逐字歌词。 |
| 音乐视频 | 支持单个音乐视频和艺人页的音乐视频批量下载。 |
| 动态插图 | 支持曲库提供的 1:1 方形和 3:4 竖版动态封面。 |
| 艺人素材 | 支持保存艺人标志（PNG）、背景图片（JPEG）和动态背景（MP4）。 |

可选音质、歌词格式和素材取决于曲库条目提供的资源。

下载和音源获取由独立的 `amdl` 后端负责。若要随应用打包该后端，请先构建 amdl，再将环境变量 `AMDL_SOURCE_ROOT` 设为 amdl 仓库根目录。后端项目见 [itouakirai/apple-music-downloader](https://github.com/itouakirai/apple-music-downloader)。

### 附加功能

- 播放和解码 MPEG-H 3D Audio 与 Audio Vivid。[MPEG-H 3D Audio](docs/360RA-INTEGRATION.md) · [Audio Vivid](docs/AUDIO-VIVID-INTEGRATION.md)
- 整理 ADM 对象、试听并导出 ADM BWF。[ADM 优化](EngineSources/Sources/ADMOptimizer/README.md)

## 构建与运行

需要 Apple Silicon Mac、macOS 14 或更新版本、Xcode，以及 FFmpeg（含 `ffmpeg` 和 `ffprobe`）。默认从 `/opt/homebrew/bin` 查找 FFmpeg，也可以设置 `FFMPEG_BIN_DIR`。

```sh
./script/build_and_run.sh
```

构建脚本会生成并打开 `build/Spatial Audio Tools.app`。启用 AC-4 解码前，先运行 `bash EngineSources/Sources/SpecAC4/build_backend.sh`，再构建应用。

Dolby Reference Player 和 TrueHD 使用的 x86_64 运行库需要 Rosetta 2。

构建与解码验证记录见 [验证文档](docs/VERIFICATION.md)。

## 贡献者

- [IamYei](https://github.com/IamYei)
- [ChouChiu](https://github.com/ChouChiu)
- Codex
- DeepSeek

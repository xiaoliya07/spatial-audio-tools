# 开发进度（2026-10-18）

本次保存包含当前工作区的 Audio Vivid 集成、日志、主页导航、歌词渲染及界面修改。

## 已完成

- 原生 AVS3 声道解码已接入播放和导出，支持 AV3A／TS；按源扬声器筛选布局，不补静音声道。真实样本完整验证到 5.1.4；对象／HOA 尚不支持。
- 播放与解码页显示真实进程日志，包含配置、进度、退出码、错误和输出路径。
- 超过 4 GiB 的中间 WAV 自动使用 RF64；真实导出 4,296,867,840 字节的十声道 PCM，并核对十个单声道文件的全部采样一致。
- 主页、查看空间视图、导入导航及歌词动画相关工作已保存。Dolby Atmos 页面标题统一为「Dolby Atmos 解码」。
- 标题栏保留原生间距，侧栏折叠按钮隐藏；透明布局项关闭系统共享背景，顶部竖线已移除。

## 验证与继续开发

最新 Release 已通过 `./script/build_and_run.sh --verify` 并启动。Audio Vivid 原生、RF64 边界、普通集成及真实大文件集成测试通过；其他既有验证与适用限制见 [验证记录](VERIFICATION.md) 和 [Audio Vivid 集成说明](AUDIO-VIVID-INTEGRATION.md)。最后的标题栏和标题调整已通过构建及原生界面检查。

最新可运行应用位于 `build/Spatial Audio Tools.app`。构建缓存可重新生成；继续开发使用 `./script/build_and_run.sh --verify`。大文件回归约需 13 GiB 临时空间，运行方式为 `VIVID_TEST_LARGE_FILES=1 ./script/audio_vivid_integration_test.sh`。

## 缓存清理范围

清理项目的 `.build`、专用 Xcode 构建缓存、已结束测试的临时目录及未被进程占用的 PCM／ADM 监视器缓存。音源链接只删除缓存目录内的链接本身；源文件、正式导出、当前应用、版本记录和用户偏好均保留。

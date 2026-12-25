# Object 插值与 Dolby ADM 导出

2026-10-14，版本保持 1.5.5。

监视器在相邻坐标更新之间用 50 毫秒的线性过渡生成显示帧；中途出现新目标时从当前显示位置继续移动。显示时钟保持单调，避免 SwiftUI 更新与 display link 的时间差造成倒退。暂停会定位到实际元数据坐标，拖动进度沿用原来的 300 毫秒跳转动画。开启系统“减少动态效果”时直接显示坐标。

插值仅影响 SceneKit 显示，不修改音频采样、ADM 数据、静音/独奏判定或导出文件；运动呈现有最多约 50 毫秒的过渡时间。沿用既有的线框避让、人头遮挡、球体尺寸、着色和渐隐行为。

监视器选项新增“Object 流畅化”开关，默认开启并保存选择。关闭后立即结束进行中的坐标过渡，播放与跳转直接显示元数据位置；重新开启后从当前位置继续插值。此开关不影响视角切换动画。

在“渲染 Dolby Atmos → 重构 ADM → ADM BWF 引擎”中新增 **Dolby**，调用包内 `SpecJOC/specjoc reconstruct`。兼容模式默认开启，允许现有明确支持的 codecdatae 差异。无法转换的 trim、保留编码等仍明确报错，不回退到 Cavern/OpenJOC。

该引擎是已有的独立公开规范实验实现，非杜比官方 SDK 或认证实现。写出 PCM、动态 ADM XML 及 CHNA，未伪造 Dolby DBMD 认证元数据，不能声明恢复原始母版或完全符合 Dolby ADM Profile。导出前验证 ADM/PCM 结构、轨道数量与时长；通过后以事务方式保存 `_Dolby_ADM.wav`，删除内部报告及临时文件。

验证：

- `script/monitor_lifecycle_test.sh`：中间帧、终点、连续改换目标、时钟不倒退、暂停、seek、现有视图复用/着色测试通过。
- `script/dolby_adm_export_test.sh <JOC input>`：应用 ConversionModel 完整导出测试通过，15 个对象加 LFE，非静音 PCM、时间线和声道绑定可回读，进度更新正常，输出命名及临时报告清理正确。测试使用短片段并在退出时自动删除测试文件。
- Release 构建及启动验证通过。记录位于 `build/ObjectInterpolation/`。

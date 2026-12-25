# ADM 优化

从本机项目 `/Users/lichongxuan/Desktop/obj解` 导入的 JOTR 分析器与测试。主应用在“其他 → ADM 优化”提供原 SwiftUI 工作流：导入、整理 ADM、分离对象、试听复核、母版对照和 ADM BWF 导出。原项目的实验分析窗口未加入主导航。

SwiftUI 集成位于 `Spatial Audio Tools/ADMOptimization/`，模型由主窗口持有，切页不会丢失进度；离开页面会停止对象试听，关闭窗口时取消处理。

Xcode 的 Stage Audio Engines 阶段从本目录复制 `jotr/` 到应用包 `Resources/ADMOptimizer/`。Python 3.13、NumPy、SciPy、SoundFile、librosa 及其依赖保存在 `EngineRuntime/ADMOptimizer/`，使用相对路径启动，无需桌面项目或系统 Python。第三方包的许可证保留在各自 dist-info 中，Python 许可证在运行环境根目录。

更新依赖时，显式运行（正常构建不会联网或重新安装）：

```sh
python3 script/prepare_adm_optimizer_runtime.py /path/to/JOTR/.venv/bin/python
```

该脚本读取现有虚拟环境的已安装依赖，将 Mach-O 依赖改为相对路径，保留 arm64 并重新临时签名。Numba 缓存在临时目录，应用资源目录保持只读。

原算法的输入限制保留：整理需要嵌入 ADM；分离需要 1–15 路整数 PCM Elements 和坐标。推断出的对象身份与轨迹仍须复核，结果页保留原项目的校验与限制信息。

导入支持多文件列表与拖放、准备全部、选择后继续、移除及取消重试。E-AC-3 JOC 固定使用 Dolby JOC 兼容模式（保留 OAMD 控制旁车）；AC-4 A-JOC L3/L4 使用 Dolby A-JOC。每个文件使用独立解码事务，允许列表混合上述格式。AC-4 IMS 和普通 PCM WAV 会显示输入不支持的原因。ADM BWF 直接检查元数据，不经过 Dolby 解码。解码缓存与源文件隔离，移除或清空列表会清理对应缓存。

整理按时间段识别静止：读取相邻坐标与 jumpPosition/interpolationLength，运动插值区间的 PCM 留在原轨，变动载体中真正停稳的片段仍参与整理。静止判定比较实际坐标，不使用 0.04 的归组容差；后者仅合并已确认静止的位置。每次插值更新后短促的尾部，须有后续同坐标更新或达到长停留门槛才可参与抽取，避免连续运动被识别为重复静态事件。明确瞬时跳转的短固定片段保留重复归组能力。

抽取边界向内对齐采样点，原 audioChannelFormat 自动化保留；Dolby JOC 写出的 interpolationLength=250 样本在输出中换算为秒。报告的 source_intervals 按原轨道记录抽取区间，可复核每条 PCM 的去向。

验证：`tests/test_adm_organize.py` 和 `tests/test_object_recovery.py` 共 66 项通过，覆盖循环运动、极慢漂移、运动中的长停留、短固定事件、部分插值、JOC 样本时长及采样边界。`script/adm_optimization_input_test.sh` 接收 ADM、JOC、AC-4 L3、L4、IMS 五个真实样本路径，验证混合列表、解码路由、ADM 直接输入、四类已准备输入的完整整理导出、取消重试及缓存清理。实曲验证见 `docs/ADM_OPTIMIZATION_VERIFICATION.md`。

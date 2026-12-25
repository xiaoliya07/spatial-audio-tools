# ADM 整理验证 · 2026-12-08

修复范围：以 ADM 相邻坐标和插值时长区分运动与静止，恢复从变动载体提取真正静止片段的能力。运动区间保留在原 PCM 轨道；连续插值更新后短促的尾部不作为重复静态事件。位置归组容差不参与运动判定。

`tests/test_adm_organize.py` 与 `tests/test_object_recovery.py`：66 项通过。覆盖循环运动、极慢漂移、长停留、短固定事件重复、部分插值、固定位置附近的运动、JOC 样本时长、缺省 duration、Object 起始偏移、元数据间隙及采样边界。

`script/adm_optimization_input_test.sh`：通过。使用真实 Dolby JOC 兼容模式、AC-4 A-JOC L3/L4 和直接 ADM 输入，四类输入均完成整理导出并通过 ADM 校验；混合队列、IMS/普通 PCM 拒绝、取消重试与缓存清理通过。

实曲为 `BABYMONSTER - BATTER UP (RemixBonus Track).ac4`，由应用所用的 MacinDecodeAC4 解码器以 `export-full-adm-bwf --presentation 0 --compatibility logic` 重新解码，未使用前次错误整理结果作为输入。

- 输入：48 kHz、24 bit、10,900,480 帧，20 个 Object 与 10 路 bed。
- 输出：28 组固定位置，保留 20 条原 Object，共 48 个 Object、58 路 PCM。
- 19 个坐标变动对象的 6,406,118 个运动样本逐样本一致。
- 原始 20 个 audioChannelFormat 自动化 XML 与输入一致。
- 逐轨检查所有报告的 source_intervals，均不与运动插值区间重叠。
- 所有输出 PCM 与报告声明的来源、抽取区间一致；未抽取部分与原始 PCM 一致。此次所有输出增益均为 1。
- 容器、PCM、CHNA、ADM 引用与时间检查通过。未执行 Dolby 专有 profile 认证或外部渲染器认证。

结果保存于 `Documents/ADM 优化/BABYMONSTER - BATTER UP (RemixBonus Track) · 静止片段修正版.adm.wav`。Release 构建成功，应用中的引擎与工作区源码一致。

# 歌词动画：Apple Music 参考与项目实现

调研日期：2026-10-21。Apple 没有在下列公开文档中给出歌词动画的内部曲线、长音阈值或逐帧算法。本项目参考公开交互说明与社区实现，不声称复刻 Apple 私有实现。

## 公开资料能确认什么

| 主题 | 资料与结论 | 本项目采用的处理 |
| --- | --- | --- |
| 同步歌词 | [Apple 支持：查看歌词](https://support.apple.com/en-us/105076)说明可用时自动展示时间同步歌词，无同步数据时显示完整歌词。未规定预滚动时长。 | 滚动与逐词填充使用播放时间；保留点击跳转、手动浏览和自动恢复跟随。 |
| 伴唱排版 | [Apple Music Style Guide — Lyrics Guidelines](https://help.apple.com/itc/musicstyleguide/en.lproj/static.html)要求背景人声放在主唱之后的独立行，并要求歌词与实际音频一致。该规则不能推导出所有括号都是伴唱。 | TTML `ttm:role="x-bg"` 明确表示伴唱；无角色标记的成对半角/全角括号兼容现有项目约定。 |
| TTML 伴唱数据 | [AMLL 的 TTML 文档](https://github.com/Steve-xmh/applemusic-like-lyrics/blob/main/packages/docs/src/content/docs/en/guides/lyric/ttml.md)及 [Apple Music 形态的测试样本](https://github.com/Steve-xmh/applemusic-like-lyrics/blob/main/packages/ttml/tests/fixtures/apple-music-duet.ttml)展示了 `x-bg` 嵌套逐词时间，以及伴唱与下一句重叠的情况。属于社区资料。 | 用栈继承角色和时间；伴唱不依赖显示括号，按自己的结束时间回收。 |
| 滚动与浏览 | [AMLL 滚动实现](https://github.com/Steve-xmh/applemusic-like-lyrics/blob/main/packages/core/src/lyric-player/base/scroll.ts)与 [时间线实现](https://github.com/Steve-xmh/applemusic-like-lyrics/blob/main/packages/core/src/lyric-player/base/timeline.ts)提供自动跟随、手动浏览及重叠演唱的参考。 | 保留本项目错峰滚动；暂停与播放统一计算目标行，提前发布的 scroll cue 只作提示。 |
| 长音 | [AMLL 长音实现](https://github.com/Steve-xmh/applemusic-like-lyrics/blob/main/packages/core/src/lyric-player/dom/animation/emphasize/index.ts)采用逐字符错峰强调和渐入渐出的效果。这是社区算法，不是 Apple 官方阈值。 | 保留逐字符抬升、连续填充和整词光晕；结束时释放透视缩放，避免永久放大。 |
| 减少动态效果 | [Apple HIG — Motion](https://developer.apple.com/design/human-interface-guidelines/motion)强调适应辅助功能设置。 | 减少动态效果时取消逐字位移、缩放、滚动位移动画及上下文模糊，保留歌词同步反馈。 |

## 当前行为

### 滚动

- 默认行移动耗时 550 ms；后续行延迟 `max(0, 45 × 序号 − 10) ms`，使用无过冲的减速曲线。
- 普通换行提前约 535 ms 发起；首句约 500 ms。项目另有 100 ms 显示时间补偿和 50 ms 到达余量。以上都是本项目调参，不是 Apple 官方参数。
- 暂停也按同一换行窗口计算位置，不再直接采用提前 1.4 s 发布的 scroll cue。暂停状态下同一句内的跳转也刷新显示。
- 手动浏览保留 4 s 无输入后恢复跟随。正在演唱的重叠行、鼠标悬停行保持清晰，沉浸模式亦如此。

### 长音

- 连续填充按真实字体宽度和每个音节时间计算。英文相邻音节可共用一个词的填充范围。
- 词内各音节累计演唱时长达到 2 s 时启用长音效果；音节之间的空白时间不计入。该阈值为项目选择。
- 按 Unicode 字素错峰运动，组合音标不会与字母分离。保留现有等间隔字符运动、1.3 pt 最终基线抬升和整词共同呼吸的光晕。
- 透视缩放在音符及该字符抬升结束后，以 280 ms 平滑归一；最终基线仍保持抬升，不让唱完的文字突然下落。

### 括号与伴唱

- `x-bg` 可有或没有括号，内部逐词 span、无时间样式 span、`begin/end` 和 `begin/dur` 均可解析；无独立时间的伴唱可继承所在段落的时间。
- 嵌套 `x-translation` / `x-roman` 整个子树不混入主唱/伴唱文字；当前播放器仍不单独展示这些轨道。
- 成对 `()` / `（）` 可跨 span，单个 span 中混合主唱与伴唱也会分离；不成对的字面括号保留。
- 伴唱沿用小字号次级行，进入耗时 340 ms；退出开始取「下一句换行开始」与「伴唱结束」两者较晚者。最后一句保留。
- 重叠伴唱唱完之前保留布局空间、清晰度和逐词刷新。退场后独立伴唱行不留空白槽；倒退跳转恢复显示。
- 无障碍朗读包含伴唱文字，避免仅有伴唱的行被读成间奏。

## 验证

- `./script/playback_visual_test.sh`：嵌套 TTML、未带括号的伴唱、忽略角色子树、词内括号、时间排序、暂停提前滚动、重叠伴唱、倒退恢复、字素动画、长音缩放释放、减少动态效果，以及既有布局/背景回归。
- `./script/playback_lyrics_performance_test.sh`：真实 CoreText 绘制、伴唱退场连续性、错峰滚动、屏幕外绘制延迟、异步栅格化、30/600 行性能及原生窗口显示回调。
- `./script/build_and_run.sh --build`：完整 Release 应用构建。
- 导出并检查了英文、组合音标与中文长音的栅格帧。截图检查范围是歌词图层，未作 Apple Music 录屏的逐帧对比。

TTML 解析针对当前歌词数据使用的绝对秒数/时分秒格式；不宣称支持完整 TTML 布局、帧率/tick 时间、相对容器时间或多说话人对唱排版。LRC 没有逐词结束时间时保留按行效果，不推测长音。

### 长间奏

有后续人声、且明确停唱至少 5 秒时，使用与前奏相同的三点动画和独立占位行。TTML 按所有已开始人声（含重叠伴唱）的最晚结束时间判断；普通 LRC 需要显式空行时间戳，不从两个起点的距离猜测长音结束。5 秒是本项目参数，不是 Apple 公开规格。动画读取播放时钟，暂停冻结、前后 seek 重算，并在下一句预滚动时收起。

# 全窗口封面取色与背景动画

本地封面使用独立取色和原生 Core Animation 色场，参考用户提供的 Apple Music 截图，未使用 Apple Music 私有接口。

## 查阅的公开资料（2026-10-20）

- [Apple MusicKit Artwork.backgroundColor](https://developer.apple.com/documentation/musickit/artwork/backgroundcolor)：官方公开的是封面的平均背景色，没有描述 Music 应用完整的取色和流动算法；本地音频封面也没有 MusicKit 服务端提供的该元数据。
- [How does Apple Music create their background gradient?](https://stackoverflow.com/questions/71257653/swiftui-how-does-apple-music-create-their-background-gradient)：社区讨论代表色与渐变／材质的组合，不应据此断言 Apple 内部就是该实现。
- [How to emulate the live lyrics animated gradient in SwiftUI?](https://stackoverflow.com/questions/60442567/how-to-emulate-the-live-lyrics-animated-gradient-in-swiftui) 及链接的 [Priva28 示例](https://gist.github.com/Priva28/22fbae9dbe04a08fadf748793dd23d00)：社区近似方案用多层图像、慢速位移／旋转与模糊融合。借鉴其缓慢叠加运动思路，本项目使用无需逐帧模糊位图的原生渐变色场。

## 本地实现

- 封面变更时缩采样到 48×48 sRGB，按色相统计占比，以面积为主、轻度考虑饱和度；浅色区不再因为饱和度低而输给少量鲜艳蓝色。选取最多三个有区别的色簇，避免粉色和黄色先平均成灰紫色，也避免少量白色文字主导取色。灰阶封面保留灰阶，透明／缺失封面使用中性回退。
- 主色铺底，辅色在大范围径向渐变中融合；黄色压暗时向琥珀色调整，避免橄榄色偏。限制色场亮度以保留白色歌词的对比，不再把所有封面固定压成深色。
- 四层色场在 24–37 秒的独立闭合路径上缓慢移动，边缘辅色向画面内部流动；以 19–29 秒周期独立拉伸、压缩和旋转，并以 17–31 秒周期移动径向渐变中心。色块边界持续变形、融合，避免只有巨大色块在画外移动而看起来静止。所有运动由 Core Animation 合成，不使用逐帧 SwiftUI 更新或大图模糊。
- 播放时流动，暂停时冻结当前合成时间，恢复后续接；关闭全窗口、移除视图时停止。减少动态效果使用静态色场；减少透明度只保留实底渐变；增强对比度增加遮光。切歌或封面到达时立即更新颜色，暂停状态也不等待被冻结的动画时钟；仅色场运动遵循播放/暂停。
- 不修改布局、歌词字体或音频解码；背景视图不接收鼠标点击。

## 本次截图对比（2026-10-20）

图 1（Apple Music）以灰粉／灰紫为大面积底色，蓝灰与暖灰分布更有层次；图 2 的蓝青色偏强，其他区域接近同一种灰色。
对截图无文字区域采样，顶部中央约从图 1 的 RGB 103／106／115 变为图 2 的 86／115／138；左下约从 147／103／126 变为 120／113／121。
这些值只描述提供的两个时刻，不能由静态截图推断完整动画轨迹或 Apple 私有实现。

检查发现原有饱和度平方权重偏向局部蓝色，并把浅粉归入中性桶；两处重复的高不透明度辅色进一步放大蓝色。
现在降低中性桶阈值，改用面积主导取色、柔和饱和度，主色承担底色，蓝灰／暖灰各占一个局部色场。
径向融合范围加宽、辅色透明度降低；保留原有持续位移、形变、播放／暂停和辅助功能适配。
Lover 实际封面原生截图已检查；没有针对某张专辑硬编码粉色。

播放列表及 Dolby／360RA／Audio Vivid 处理队列统一排除 `square_animated_artwork.mp4` 和 `tall_animated_artwork.mp4`，
直接拖入及递归目录导入都生效；方形视频仍可作为全窗口动态封面。

## 验证

`script/playback_visual_test.sh` 使用原生窗口检查取色、实际 presentation layer 的位移／形变／渐变中心流动，确认暂停时三者同时冻结，以及恢复、辅助功能降级、尺寸覆盖和退出清理，并覆盖独立括号歌词隐藏后占空行的问题。

可用 `ARTWORK_SAMPLE_PATH` 指定本地封面，用 `ARTWORK_SNAPSHOT_PATH` 保存原生取景截图。

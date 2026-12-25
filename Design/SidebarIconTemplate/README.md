# 左侧栏图标模板

将 `icon-template.svg` 拖入 Figma、Illustrator 或 Inkscape。复制一份，在 Artwork 图层绘制；导出前删除 Guides 图层。`icon-export-example.svg` 是去掉辅助线、透明背景的成品示例。

这些尺寸是为当前应用选择的制作规格，并非 Apple 规定的通用尺寸。当前侧栏使用 20 pt 宽的图标占位、16 pt Regular SF Symbols 和 14 pt 标题。

| 项目 | 规格 |
| --- | --- |
| 画布 | 20 × 20，导入时保持这个尺寸 |
| 推荐绘制区域 | x、y 均为 2–18，包含描边外缘 |
| 线宽 | 1.4，整套保持一致，可按实际视觉效果微调 |
| 端点与转角 | Round / 圆头、圆角 |
| 颜色 | 单色黑色制作，接入时按模板图像着色 |
| 背景 | 透明，不加底板、阴影、渐变或文字 |
| 检查 | 在 20 pt 和 16 pt、浅色与深色背景下检查辨识度 |
| 输出 | 保持画布尺寸的 SVG；也可输出矢量 PDF |

保留路径，不要把黑色图案和白色底板合并。SVG 的黑色只是制作颜色；应用可用 `renderingMode(.template)` 和语义颜色统一着色。选中背景由侧栏行绘制，无须放进图标文件。

## 六个入口的设计方向

| 文件名建议 | 入口 | 建议形状 |
| --- | --- | --- |
| SidebarHome | 主页 | 简洁房屋轮廓 |
| SidebarPlayback | 空间音频播放器 | 播放三角与圆环 |
| SidebarAtmos | Dolby Atmos 解码 | 成对扬声器 |
| Sidebar360RA | 360RA 解码 | 环绕轨道与声源点 |
| SidebarAudioVivid | Audio Vivid 解码 | 简洁波形 |
| SidebarADM | ADM BWF 渲染 | 音轨线条与输出箭头 |

形状应能在小尺寸下区分；不要将品牌名称缩成图标内的小字。这里给的是通用功能图形方向，没有复刻品牌商标。

## AI 绘图提示词模板

```text
为 macOS 应用 Spatial Audio Tools 设计一枚左侧栏图标。

入口名称：【填写，例如 Audio Vivid 解码】
核心图形：【填写，例如 5 根高低不同的竖向波形线】

制作规格：20×20 的 SVG 画布，图形及描边外缘位于中间 16×16 区域，
四周至少留白 2。使用统一 1.4 的单色描边、圆形端点和圆角连接。
整体与 SF Symbols Regular 的轻重协调，适合搭配 14 pt 的侧栏文字。
形状简洁、视觉居中，在 16–20 pt 大小时仍易于辨认。
透明背景，不添加文字、字母、品牌商标、渐变、阴影、立体效果或外部底板。

只输出可编辑的 SVG 路径源码，不包含图片、字体、脚本或外部资源。
```

AI 输出后仍须检查尺寸、线宽和路径。生成位图的工具可用于探索造型，最终交付应整理为矢量。

## SwiftUI 接入参考

将干净的 SVG 或矢量 PDF 放入 Assets.xcassets 的 Image Set，按实际资产格式开启矢量保留。资源名例如 SidebarAudioVivid。

```swift
Image("SidebarAudioVivid")
    .renderingMode(.template)
    .resizable()
    .scaledToFit()
    .frame(width: 20, height: 20)
    .foregroundStyle(.tint)
    .accessibilityHidden(true) // 同一 Label 的文字已提供名称。
```

已将 `dolby.svg`、`360ra.svg`、`audio vivid.svg` 接入对应的解码入口。三个 SVG 使用 `currentColor`，内联到网页时继承父元素的 CSS `color`；背景保持透明，Audio Vivid 保留各面的透明度。

应用的矢量模板资源位于 `Spatial Audio Tools/Assets.xcassets/Sidebar*.imageset`，使用模板渲染和 `Color.accentColor`，自动跟随系统强调色及浅色／深色外观。模板资源中的黑色仅用于提供形状与透明度；实际显示颜色由 SwiftUI 决定。更新设计稿后需同步对应资源。

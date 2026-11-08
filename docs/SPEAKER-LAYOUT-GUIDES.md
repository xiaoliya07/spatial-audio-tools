# 扬声器布局指南对照表

核对日期：2026-10-28。来源：[Dolby Speaker Setup Guides](https://www.dolby.com/about/support/guide/speaker-setup-guides/)。

主页面的配置卡片由 `contentrecommendationsapi/deliveryResults` 动态加载，静态 HTML 中只存在卡片容器。核对所有配置卡片并去重，再加上页面独立列出的 11.1.8，共 36 个官方摆放方案。

应用另保留 1.0、2.0 与 11.1 三项补充配置，共 39 项。11.1 是 11.1.8 的地面层补充配置，当前 Dolby 目录没有为其单列安装图。

Room 使用连续墙面的参考透视房间场景，并随系统切换浅色与深色外观。它不是按米制尺寸标定的施工模型，具体安装角度、扬声器高度、反射式模块的天花板要求应以各方案 PDF 和现场声学校准为准。

反射式方案将高度单元放到对应地面扬声器上方；混合式分别保留吸顶与反射单元；六高度壁挂方案使用前高度、顶中、后高度三对单元；入墙方案使用入墙地面扬声器与向上发声单元。Renderer 按声道配置合并安装变体，菜单和标题仅显示如 5.1.4 的配置名称，高度单元统一显示为标准高度声道。与 9.1.6 Object 声床同名的声道使用相同边界坐标，附加声道保留参考位置，不显示 LFE。默认使用 Dolby Atmos Renderer，也可通过监视器右上角缩放按钮旁的菜单切换为 Logic Pro；视角按钮位于左侧。

| 配置 | 摆放方法 | 官方指南 |
| --- | --- | --- |
| 2.1 | 虚拟环绕 / 标准地面 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/2.1-virtual-speakers-setup-guide) |
| 2.1.2 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/2.1.2-overhead-speakers-setup-guide) |
| 3.1 | 虚拟环绕 / 标准地面 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/3.1-virtual-speakers-setup-guide) |
| 3.1.2 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/3.1.2-overhead-speakers-setup-guide) |
| 4.1 | 虚拟环绕 / 标准地面 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/4.1-virtual-speakers-setup-guide) |
| 4.1.2 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/4.1.2-dolby-atmos-enabled-speakers-setup-guide) |
| 4.1.2 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/4.1.2-overhead-speakers-setup-guide) |
| 4.1.4 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/4.1.4-overhead-speakers-setup-guide) |
| 5.1 | 虚拟环绕 / 标准地面 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1-virtual-speakers-setup-guide) |
| 5.1.2 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1.2-dolby-atmos-enabled-speaker-setup-guide) |
| 5.1.2 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1.2-overhead-speaker-setup-guide) |
| 5.1.4 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1.4-dolby-atmos-enabled-speaker-setup-guide) |
| 5.1.4 | 混合式：前反射 / 后吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1.4-hybrid-atmos-overhead-speaker-setup-guide) |
| 5.1.4 | 混合式：前吸顶 / 后反射 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1.4-hybrid-overhead-atmos-speaker-setup-guide) |
| 5.1.4 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/5.1.4-overhead-speaker-setup-guide) |
| 7.1 | 虚拟环绕 / 标准地面 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1-virtual-speakers-setup-guide) |
| 7.1.2 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.2-dolby-atmos-enabled-speaker-setup-guide) |
| 7.1.2 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.2-overhead-speaker-setup-guide) |
| 7.1.4 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.4-dolby-atmos-enabled-speaker-setup-guide) |
| 7.1.4 | 混合式：前反射 / 后吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.4-hybrid-atmos-overhead-speaker-setup-guide) |
| 7.1.4 | 混合式：前吸顶 / 后反射 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.4-hybrid-overhead-atmos-speaker-setup-guide) |
| 7.1.4 | 入墙式 Atmos | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.4-in-wall-speaker-setup-guide) |
| 7.1.4 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.4-overhead-speaker-setup-guide) |
| 7.1.6 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.6-dolby-atmos-enabled-speaker-setup-guide) |
| 7.1.6 | 混合式：前后反射 / 中吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.6-hybrid-dolby-atmos-enabled-speakers-overhead-setup-guide) |
| 7.1.6 | 前后壁挂 / 中吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.6-mounted-overhead-speakers-setup-guide) |
| 7.1.6 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/7.1.6-overhead-speaker-setup-guide) |
| 9.1 | 虚拟环绕 / 标准地面 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1-virtual-speakers-setup-guide) |
| 9.1.2 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.2-dolby-atmos-enabled-speaker-setup-guide) |
| 9.1.2 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.2-overhead-speaker-setup-guide) |
| 9.1.4 | 向上反射式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.4-dolby-atmos-enabled-speaker-setup-guide) |
| 9.1.4 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.4-overhead-speaker-setup-guide) |
| 9.1.6 | 混合式：前后反射 / 中吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.6-hybrid-dolby-atmos-enabled-speakers-overhead-setup-guide) |
| 9.1.6 | 前后壁挂 / 中吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.6-mounted-overhead-speakers-setup-guide) |
| 9.1.6 | 吸顶式 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/9.1.6-overhead-speaker-setup-guide) |
| 11.1.8 | 壁挂高度 / 吸顶 | [指南](https://www.dolby.com/about/support/guide/speaker-setup-guides/11.1.8-mounted-overhead-speakers-setup-guide) |

## 验证

- `script/speaker_room_layout_test.sh`：完整配置与变体数量、来源链接、声道数、名称唯一性、固定相机、画面边界及所有变体切换。
- `SPATIAL_GUIDE_RENDERER_ONLY=1 script/adm_monitor_test.sh`：Renderer 能建立附加声道，11.1.8 不被截断，切换样式保留位置，返回播放器恢复原始坐标。

- `script/speaker_layout_controls_test.sh`：原生按钮尺寸、快速切换和窗口缩放、场景复用、两种监视器样式、相机转场中断与目标选中状态、39 种布局的 Object 坐标和 LFE 隐藏。

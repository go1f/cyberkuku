# CyberKuku V1.8 → V2.0 三版本演进实录与终局架构

> **产品北极星**：一只活在 Mac 里的冷面手绘小灰猫——以手绘漫画星轨与克制冷面幽默，在黑 IDE 与白文档上时刻温柔助记你的「未来 · 当下 · 过去」。
> **状态**：**已完成并发布 V2.0.0（build 69）**。

## 一、三版本实干演进

| 版本 | 核心突破 | 关键产物 |
| --- | --- | --- |
| **V1.8 系列** | 确立最终拍板的 **纯抬头手绘漫画大星轨 HUD**：占满 93% 屏高且紧贴边缘、文字全部抱在圆圈内、最多 3 线并行（未来·当下·过去）、`SmileySans-Oblique` 双轮廓描边字 + `ZCOOLKuaiLe` 粤语冷旁白、小灰猫动态稳坐标题末尾、100% 鼠标穿透（不贪婪拦截点击）+ 移近 `0.06` 退透、情绪渐进展开、收拢归还小灰猫原本漫画对话框（绝不折词）。砍掉猫的插话与快捷键折腾。 | `CyberKukuTheme.swift`、`ComicOrbitArt.swift`、`HandDrawnPlanet.swift`、`HUDView.swift`、`HUDPanels.swift` |
| **V1.9.0** | 装上 **真正聪明的大脑 + 60fps 流畅度调优**：独立后台 `CFRunLoop` 线程 `AXObserver` 事件驱动感知（窗口标题/焦点分区/脱敏文档路径 + 敏感窗口与暂态弹窗过滤）；`ContextEngine` 跨应用归并与并发防线；始终在线 OpenAI 兼容 `SemanticWorker`（Keychain 托管、本机 Magpie 一键预设、三档频率、预览发送 JSON、断网秒退本机规则）；右键与菜单栏一秒纠偏（`刚才判断错了 ▸`）；静动分离 GPU 纹理合批与零缩放飞行。 | `ContextEventSource.swift`、`ContextEngine.swift`、`SemanticWorker.swift`、`DiagnosticSection.swift`、[release-v1.9.0.md](release-v1.9.0.md) |
| **V2.0.0** | **体验大一统收官**：macOS 14+ 原生 `CADisplayLink` 统一动效时钟（`MotionCoordinator`）+ 有机 GPU 星轨滑入/收拢编排；活体呼吸互动小灰猫「伙伴」首页与三张手势速览卡；内置插件 100% 离线直开并恢复专属 SF Symbols；坐姿监测窗主次层级与实时偏离胶囊重构。 | `MotionCoordinator.swift`、`SettingsWindow.swift`、`Extensions.swift`、`MonitorWindowView.swift`、[release-v2.0.0.md](release-v2.0.0.md) |

## 二、核心架构守则（已固化至自动化 Checks）
1. **100% 纯 HUD 零干扰**：`OrbitCanvasController` 永不抢焦点、永不截获点击、移近即退透至 `0.06`；所有动画均尊重系统「减弱动态效果」。
2. **隐私与安全**：API 密钥仅存 macOS 钥匙串；采集入口拦截密码管理器、无痕窗口与密码输入框；模型上下文支持实时 JSON 预览，默认离线零请求。
3. **离线自给**：内置插件（`posture`、`kuku-hud`）无需联网即可随时启用与配置。
4. **渲染性能红线**：静态手绘矢量与描边字必须 GPU 离屏合批，高频动效必须走原生 VSync（`MotionCoordinator`），静息自动降频省电。

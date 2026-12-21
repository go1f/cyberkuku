# CyberKuku V2.0.0

> 从 V1.8 审美破局、V1.9 事件感知与语义大脑，到 V2.0 动效与全产品体验大一统——让 CyberKuku 真正成为一只活在 Mac 里的冷面手绘小灰猫。

## V2.0.0 核心升级

### 1. 原生 `CADisplayLink` 统一动效时钟与有机星轨编排
- **全新 `MotionCoordinator`（[MotionCoordinator.swift](../Sources/CyberKuku/MotionCoordinator.swift)）**：使用 macOS 14+ 原生 `NSView.displayLink(target:selector:)` 驱动小灰猫的星轨飞行、轻跳、贴边收纳与漫画气泡充气，自动匹配屏幕刷新率（60Hz / 120Hz ProMotion 丝滑同步）；离屏/无头环境自动回退零容差 60Hz 时钟，静息呼吸阶段回落至 15Hz 省电模式，隐藏时零空转功耗。
- **有机手绘星轨出场与收拢（[HUDPanels.swift](../Sources/CyberKuku/HUD/HUDPanels.swift)）**：在保持 100% 鼠标穿透、不抢焦点、移近退透至 `0.06` 的前提下，大半径手绘圆弧出场时叠加 GPU CoreAnimation 屏边轻滑与微缩舒展，收拢时轻柔退回屏边交棒给小灰猫原本的手绘漫画对话框；完整尊重系统「减弱动态效果」设置。
- **GPU 渲染管线延续优化**：静态大星轨、漫画双轮廓描边字、手绘星球与朱砂底划全链路 Metal 离屏纹理合批，60fps 轻盈星尘与零窗口缩放像素对齐飞行。

### 2. 有温度的活体小灰猫「伙伴」首页（[SettingsWindow.swift](../Sources/CyberKuku/SettingsWindow.swift)）
- 告别原本空旷的纯文字设置首屏，打造 **活体小灰猫互动舞台**：小灰猫踏着一笔朱砂托线在暖白漫画纸画框内自然呼吸，轻点它会轻跳并轮换 6 句克制冷面的粤语/普通话吐槽；右侧直接展示版本胶囊与已启用插件快捷入口。
- 新增三张极简手势速览卡（拖到屏边 / 右键伙伴 / 双击伙伴），一目了然掌握全部桌面交互。

### 3. 内置插件 100% 离线可用 + 专属图标回归（[Extensions.swift](../Sources/CyberKuku/Extensions.swift)）
- `同学请注意坐姿！` 与 `Kuku-HUD` 标记为内置插件（`builtIn: true`），彻底摆脱对 GitHub 远程插件清单的网络门禁：断网或离线环境下也能在「拓展 → 内置插件（离线可用）」一键启用。
- 修复设置侧边栏与拓展列表硬编码拼图图标的问题，全面恢复各插件专属 SF Symbols（`figure.seated.side`、`sparkles`）。

### 4. 坐姿监测窗口主次层级与实时指标精修（[MonitorWindowView.swift](../Sources/CyberKuku/MonitorWindowView.swift)）
- 取消全员等宽 `120×38` 灰色方块按钮，按「主控操作（开始/暂停、参考与校准）vs 轻工具（画面、画中画、设置）」重新拉开视觉权重，释放更多纵向画面视野给实时摄像头预览。
- 顶部状态条升级为状态色点 + 偏离感知胶囊（头部/肩线偏移超过触发阈值时自动转为朱砂强调色）。

## 全量验证记录
- `PostureCoreChecks`：**111 / 111** 全部通过。
- `CyberKuku` 签名发布包全套核验通过：
  - `codesign --verify --deep --strict`
  - `--update-manifest-check`（Ed25519 签名、归档体积与 SHA-256、证书与 build 69 校验）
  - `--bridge-check`、`--companion-host-check`（含 `MotionCoordinator.check()`、`ContextEventSource.check()`、`ContextEngine.check()`、`SemanticWorker.check()`、离线内置插件启用核验与交互台词核验）
  - `--window-interaction-check`（51 项全部通过）、`--banner-check`、`--settings-check`、`--oral-store-check`
- 全界面（伙伴首页、离线拓展页、Kuku-HUD 设置页、坐姿监测窗、亮/暗底手绘漫画星轨）离屏像素逐张核验通过。

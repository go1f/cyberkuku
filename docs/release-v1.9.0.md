# CyberKuku V1.9.0

> 大半径手绘漫画星轨 HUD × 事件驱动感知 × 在线语义大脑 × 60fps 渲染流畅度深度调优。

## 本版核心目标：给 Kuku-HUD 装上「真正聪明的大脑」

在完整保留 V1.8.5 已拍板的手绘漫画大星轨（93% 屏高紧贴边缘、圆圈内大字、`未来 · 当下 · 过去` 最多 3 线、小灰猫稳坐标题末尾、情绪渐进、0.06 移近退透、收拢归还小灰猫原漫画对话框）的基础上，V1.9.0 将底层从「每秒轮询 + 纯规则猜题」全面升级为「事件驱动感知 × 始终在线可选语义大脑 × 一秒人工纠偏」。

## 关键变更

### 1. 后台独立线程 `AXObserver` 事件驱动感知（`ContextEventSource.swift`）
- 专用低优先级后台线程（`com.kojyufu.cyberkuku.ax-observer`）自持 `CFRunLoop`，统一挂载/卸载前台应用的 `kAXFocusedWindowChanged`、`kAXTitleChanged`、`kAXFocusedUIElementChanged` 监听，并配合 `0.08s` AX 超时与 `150ms` 合并防抖，切标签页、换群聊、换窗口不再靠死板轮询盲等；稳态心跳降至每 3 秒轻核对一次。
- 读取三类轻线索：窗口标题（`windowTitle`）、当前焦点分区/标签/侧栏（`section`）、脱敏文档文件名或 `host/首段干净路径`（`documentHint`）与未保存标记（`isEdited`）。
- 隐私与防误报内建于采集入口：自动跳过密码管理器、无痕/隐私浏览窗口、`AXSecureTextField` 及含密码/验证码字样的内容，忽略导出/打印/保存弹窗（`AXSheet` / `AXDialog`）。

### 2. 跨应用任务归并 + 异步裁决并发防线（`ContextEngine.swift`）
- 每个 `ContextTask` 新增 `shortTitle`（优先显示的模型提炼短标题，如「青屿付款」）、`locations`（跨应用足迹）与 `semanticReason`（可核验依据），新增计算属性 `displayTitle`（星轨标题、小灰猫停靠位置与收拢气泡全链路统一使用）。
- `ContextSnapshot` 引入 `structuralRevision`：纯短标题润色原地静默刷新，不重排任务、不重新触发星轨弹脸；跨应用归并（`sameAsTask`）与旁瞥降权（`temporarySideLook`）严格校验 `baseRevision == structuralRevision`，过期回包自动丢弃。
- **用户裁决永久高于模型**：在右键小灰猫菜单与菜单栏 `Kuku-HUD` 子菜单均新增 `刚才判断错了 ▸`：
  - **和上一件是同一件事**（合并当前与过去主线，并在本会话记住配对）；
  - **刚才那件已经做完了**（移除过去锚点并收起气泡）；
  - **临时看一眼，别算主线**（移出当前窗口、恢复原本主线）。

### 3. 始终在线 OpenAI 兼容语义引擎与 Keychain 托管（`SemanticWorker.swift`）
- 自由配置任意 OpenAI 兼容 `/v1/chat/completions` 接口与模型名称；远端强制 HTTPS，本机回环（`127.0.0.1` / `localhost` / `::1`）允许 HTTP 并显式绕过 macOS 系统代理。
- API 密钥仅存入 macOS 钥匙串（service: `com.kojyufu.cyberkuku.hud-model`），绝不写入 `UserDefaults`、日志文件或诊断导出。
- 提供 **一键「填入本机 Magpie」**（`http://127.0.0.1:3425/v1` + `group/bg-worker`，绝不自动选用人工专用 DeepSeek 通道）。
- 提供 **蜂窝三档 + 关闭** 频率控制：`仅本机规则`（默认，零请求）/ `低流量` / `智能 · 推荐` / `不限量`；单并发槽 + 最新批次合并，断网或超时秒退本机规则并在设置页展示今日调用与 Token 统计。
- 提供 **「测试连接」** 与 **「预览发送内容」** 弹窗（只读等宽展示实时脱敏 JSON，透明可审计）。

### 4. 设置页去工程化收口（`DiagnosticSection.swift`）
- 将开发者「追踪记录 / 导出诊断」整段默认折叠进 `DisclosureGroup("开发者与诊断记录")`，主设置页回归极简清晰的产品视角。

### 5. 渲染与动效流畅度深度调优
- **静动分离 + 60fps 星尘**：将 `ComicOrbitArt` 静态大圆弧与朱砂弧段抽离至 Metal 离屏纹理（`.drawingGroup()`），仅 8 颗四角星 `✦` 以原生 60fps 顺滑滑行，消除原先 24fps 全画布重绘顿挫。
- **GPU 纹理合批**：`MangaOutlinedText`（原 20 层 CoreText 叠字）、`HandDrawnPlanet` 与 `VermilionBrushStroke` 统一做安全边距 Metal 纹理缓存，图层合成开销降低 15 倍以上。
- **零窗口缩放飞行 + 60fps 漫画气泡**：标准屏下小灰猫飞往标题末尾对齐 1.0× 原生像素网格（纯 GPU 窗口平移，杜绝 60Hz WindowServer 缩放重绘）；气泡充气期间自动升频至 60fps（禁用 Timer 聚合抖动），充气完成即回落省电；星轨指针退透检测提频至 30Hz。

## 验证记录
- `swiftc -swift-version 5 -warnings-as-errors` 与 `-swift-version 6 -warnings-as-errors` 零告警通过核心模块。
- `PostureCoreChecks`：**111 / 111** 通过。
- `CyberKuku --companion-host-check`（含 `ContextEventSource.check()`、`ContextEngine.check()`、`SemanticWorker.check()`、用户纠偏、本地回环 Mock OpenAI 服务双请求端到端验证跨应用归并与短标题「青屿付款」）、`--window-interaction-check`、`--banner-check`、`--bridge-check` 全部通过。

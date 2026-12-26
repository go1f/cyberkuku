# Mokuku（墨咕）V2.3.1 发布说明

**版本**：`2.3.1`（Build `73`）  
**核心主题**：根治工作电脑频繁出现的「内存占用高」误报、消除 `AXButton` 噪声、解锁分应用规则自动提炼，并正式上架 Homebrew Tap（`go1f/tap/mokuku`）。

---

## 问题定位与修复

基于 2026-12-25 脱敏体验数据（共 26 条样本，在 `kido` 离线虚拟机内安全解包分析），定位并一次性根治以下 4 个根因：

1. **过滤系统诊断与资源告警窗口**（`ContextEventSource`、`InterruptionAndFeishuAnalyzer`）
   - 将 `活动监视器`、`系统设置`、`控制台`、`磁盘工具`、`强制退出`、`系统信息`、`腾讯柠檬清理`、`CleanMyMac` 等系统诊断/清理工具统一识别为瞬态系统排查窗口，不进入主线栈，也不被错误归并进正在推进的工作任务。
   - 新增中英文系统资源告警词过滤（`内存占用高`、`内存压力`、`CPU 占用过高`、`磁盘空间不足`、`Memory Pressure`、`High Memory Usage` 等），同时不误伤包含「内存」的正常研发标题（如「优化内存分配策略」）。
2. **切断 `AXButton` / `AXMenuItem` 焦点污染 `section`**（`ContextEventSource`）
   - 收紧 `safeSectionRoles` 为结构导航角色（`AXTab` / `AXRadioButton` / `AXRow`），防止界面底部/顶部状态提示按钮（例如 Electron 应用里的资源告警按钮）混入上下文并频繁触发模型调用。
3. **自动净化历史脏记忆 + 零证据防幻觉门禁**（`ThreadMemoryStore`、`SemanticWorker`）
   - 启动加载旧版 `thread-memory.json` 时自动清除包含「内存占用高」/「活动监视器」等系统噪声的历史脏记忆与规则，并阻断二次写入（升级后无需手动删库）。
   - 当窗口标题、分区、文档、网页域名、线索全为空且仅剩应用名壳子时（如空白 `Qoder`、`活动监视器` 窗口），直接拦截不调用大模型，彻底消除无证据下套用旧记忆的幻觉回声。
4. **透传 `raw_title` 解锁 `app_rule` 自动提炼**（`SemanticWorker`、`HUDView`）
   - 在模型上下文 payload 中新增 `raw_title`，让模型能直接看到如 `「<主题> — DeepSeek Harness」` 这样的原始窗口后缀，真正沉淀出可复用的本地省流清洗规则。
   - `HUDLayout.compactTitle` 补充 `DeepSeek Harness`、`Qoder`、`Cursor`、`Antigravity` 到应用壳子过滤列表。

---

## Homebrew 安装与更新

现已上架 `go1f/homebrew-tap`：

```bash
brew tap go1f/tap
# Homebrew 7+ 首次信任第三方 tap：
brew trust go1f/tap

brew install go1f/tap/mokuku
# 或显式指定：
brew install --cask go1f/tap/mokuku
```

首次打开若触发 macOS 提示，可执行一次：`xattr -cr /Applications/Mokuku.app`。后续支持应用内自动更新。

# Mokuku（墨咕）V2.1.0

> 品牌与架构全面焕新：从 `CyberKuku` 正式更名为 **Mokuku（墨咕）**，原 `Kuku-HUD` 正式更名为 **「刚才干嘛来着？」（Thread）**。

## 为什么叫 Mokuku（墨咕）？
- **Mo**：**墨**（手绘蘸水笔炭黑墨线）＋ **默**（冷面、安静、不抢焦点）
- **Moku**：**木**（它屁股底下那把标志性的小木椅）
- **Kuku**：保留最初那只冷面小灰猫的体温与昵称「**墨咕**」

## 本版变更

### 1. 全链路品牌与标识统一迁往 Mokuku（墨咕）
- 应用包名、可执行文件、更新助手与 SwiftPM 目标全部统一为 `Mokuku.app`、`Mokuku`、`MokukuUpdateInstaller`。
- Bundle ID 独立为 `com.kojyufu.mokuku`，应用数据目录独立为 `~/Library/Application Support/Mokuku`，钥匙串服务独立为 `com.kojyufu.mokuku.thread-model`，代码签名约束同步锁定 `com.kojyufu.mokuku`。
- 自动更新清单、插件清单与发行包路径统一迁往 `go1f/mokuku`（`Mokuku-X.Y.Z-macOS-arm64.zip` / `.dmg`）。
- 伙伴首页、菜单栏、窗口标题与软件更新页全面采用 **Mokuku · 墨咕** 叙事。

### 2. 「刚才干嘛来着？」（英文代号 `Thread`）
- 原 `kuku-hud` 扩展正式更名为 **「刚才干嘛来着？」**（内部插件 ID：`thread`，英文代号：`Thread`），与 **「同学请注意坐姿！」** 形成「身体 × 思绪」的默契双生插件。
- 完整保留 93% 屏高紧贴边缘的大半径手绘漫画星轨、未来·当下·过去三线、100% 鼠标穿透、0.06 移近退透、原生 `CADisplayLink` 丝滑编排、事件驱动 `AXObserver` 与可选 OpenAI 兼容模型大脑。

## 从旧版 CyberKuku 迁移说明
- 因本次完成彻底的包名与 Bundle ID 独立（`com.kojyufu.mokuku`），请从本版 Release 手动下载安装 `Mokuku.app`（后续 `2.1.x+` 将继续支持应用内一键自动更新）。
- 首次启动后，按 macOS 提示重新授予摄像头（坐姿）与辅助功能（刚才干嘛来着？）权限，并重新保存坐姿校准即可。

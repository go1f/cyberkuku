# Mokuku（墨咕）更新与发布

## 通过 Homebrew 安装

```bash
brew tap go1f/tap
# Homebrew 7+ 首次信任第三方 tap：
brew trust go1f/tap

brew install go1f/tap/mokuku
# 或显式指定：
brew install --cask go1f/tap/mokuku
```

## 应用内自动更新

从「设置 → 伙伴 → 软件更新」或应用主菜单打开更新窗口。默认每天检查一次。点击「现在更新」后，应用显示字节进度，验证通过即安装并重新启动。

2.1 起，应用正式更名为 **Mokuku（墨咕）**，更新清单统一为 [update.json](https://github.com/go1f/mokuku/releases/latest/download/update.json)。它使用 Ed25519 签名，指向仓库中与版本匹配的 `Mokuku-X.Y.Z-macOS-arm64.zip`。应用校验下载长度、SHA-256、归档结构、应用标识、签名证书和构建号。安装助手在同卷替换应用，失败时回滚。上一版保存在应用同目录的 `.mokuku-update-UUID/previous.app`。

从旧版 `CyberKuku` 迁移至 `Mokuku` 需手动安装一次。`Mokuku` 使用独立标识 `com.kojyufu.mokuku` 与独立应用数据目录（`~/Library/Application Support/Mokuku`），首次使用需重新授予摄像头/辅助功能权限并校准坐姿。

## 发布流程

1. 更新 `App/Info.plist` 的版本与构建号，编写 `docs/release-vX.Y.Z.md`。
2. 运行 `zsh scripts/build_release.sh` 与 `zsh scripts/create_dmg.sh`，生成签名应用、ZIP、DMG 和校验文件。
3. 运行 `python3 scripts/build_update_manifest.py`，生成 `release/update.json`。更新签名私钥保存在登录钥匙串。
4. 用 `release/Mokuku.app/Contents/MacOS/Mokuku --update-manifest-check release/update.json release/Mokuku-X.Y.Z-macOS-arm64.zip` 核验签名与安装包。
5. 提交并推送源码和版本标签。将 ZIP、DMG、两份 SHA-256 文件、`update.json` 和 `extensions/catalog.json`（上传名 `extensions.json`）上传到同一 Release。发布后匿名核验最新更新入口、安装包下载以及 `extensions.json`。
6. 运行 `zsh scripts/update_homebrew_tap.sh` 更新 `go1f/homebrew-tap` 的 `Casks/mokuku.rb`，提交并推送到 tap 仓库，执行 `brew update && brew info --cask go1f/tap/mokuku` 核验。

签名命令使用维护者机器上 `.local/sparkle/bin/sign_update`，该工具来自 [Sparkle 官方发布](https://github.com/sparkle-project/Sparkle/releases)。应用包使用 macOS 原生更新助手。发布密钥通过钥匙串迁移。应用签名证书指纹由 `UpdateInstallation.requirement` 固定。

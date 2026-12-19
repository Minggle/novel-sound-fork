# Fork 维护与上游更新跟进说明

本仓库 (`Minggle/novel-sound-fork`) 基于上游 [`ch6vip/novel-sound`](https://github.com/ch6vip/novel-sound) 维护以下两项个人二开功能，且所有改动均采用**最小侵入原则**（独立目录 + 上游文件内 `// [FORK: cloud-sync]` 极简钩子），确保上游更新时可以低冲突快速同步。

## 二开功能清单
1. **Android TV 极简剧场版**：`lib/tv/`、`lib/services/tv_mode.dart`、`android/app/src/main/res/drawable/tv_banner.xml`
2. **Cloudflare Workers + D1 纯免费全源增量云同步**：
   - 服务端：`cloud_sync_worker/`（部署说明见 `cloud_sync_worker/README.md`）
   - 客户端同步引擎：`lib/services/cloud_sync/`
   - 跨端进度弹窗与设置页：`lib/widgets/cloud_sync/sync_progress_prompt.dart`、`lib/pages/cloud_sync_page.dart`

## 如何快速跟进上游更新

```bash
# 1. 拉取上游最新代码（首次克隆若未配置 upstream，可执行：
#    git remote add upstream https://github.com/ch6vip/novel-sound.git ）
git fetch upstream

# 2. 将上游 master 合并进当前分支
git merge upstream/master

# 3. 如有极少数钩子行冲突，保留 // [FORK: cloud-sync] 标记区块即可
flutter test test/cloud_sync_test.dart test/tv_mode_and_widgets_test.dart

# 4. 推送至个人 Fork，GitHub Actions 将自动编译 Android/TV APK 与 iOS 未签名 IPA
git push origin master
```

## GitHub Actions 编译产物（iPhone / Android / TV）
推送到 `master` 或在 GitHub `Actions` 页手动 `Run workflow` 后：
- **Android 手机 + Android TV**：运行 `Android APK` 工作流，下载 `fqapp-arm64-*`（或 `fqapp-armv7-*`）Artifact；同一 APK 原生支持手机完整版与 Android TV 极简剧场版（自动识别硬件，也可在设置中手动切换）。
- **iPhone (iOS)**：运行 `iOS unsigned IPA` 工作流，下载 `fqapp-ios-unsigned` Artifact，使用个人自签工具（如 AltStore / SideStore / Sideloadly / 巨魔）安装。

## 中文

dsh-Go 自定义构建（Fork 自 ccch1mneyyy/dsh-Go，custom 分支）。

- 上游版本：2.3.3，底层 DSH 0.4.0-rc.1
- arm64 release APK，无配套资源包
- 使用 Fork 所有者自己的密钥签名：首次安装需先卸载官方版（先备份数据）；后续自定义版可覆盖升级并保留数据
- 下载后可用 SHA256SUMS 校验文件完整性

本版说明：
- 回退至图像与视频插件内置版基线，界面与功能保持原样；不需要的功能可在首次安装时选择精简模式（设置里也可改）
- 保留上游引擎重启修复（长任务、安装与后台恢复）
- 检查更新只指向本 Fork 的 Releases，并带加速镜像兜底
- 遥测默认不上报

---

## English

dsh-Go custom build (fork of ccch1mneyyy/dsh-Go, custom branch).

- Upstream version: 2.3.3, DSH engine 0.4.0-rc.1
- arm64 release APK, no companion pack
- Signed with the fork owner's own key: first install requires uninstalling the official build (back up data first); later custom builds upgrade in place and keep data
- Verify the download with SHA256SUMS

About this release:
- Rolled back to the bundled-media baseline; UI and features stay as upstream. Use slim mode at first install (changeable in Settings) to hide what you don't need
- Keeps the upstream engine-restart fix (long tasks, installs, background recovery)
- Update check points only to this fork's Releases, with mirror fallback
- Telemetry off by default

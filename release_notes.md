# Doujin Audio 0.38.0 更新说明

> **升级前必读**　Android 应用 ID 为 `com.doujin.audio`，不能覆盖更名前的 Android 应用，也不会继承其私有数据。当前数据库结构为第 27 版。计划保留回退选项时，请在升级前用旧版导出 `.dabackup`。完整恢复要求同平台、备份格式兼容，且备份数据库版本不得高于应用支持的版本。Windows 与 Android 间可增量合并支持的数据。

本说明涵盖 `v0.37.2` 之后的更新。

## 播放、视频与字幕

- 改进会话详情的加载过程、播放队列布局、曲目切换与播放控制。
- 修正取消播放启动后的会话状态，改进 Android 后台网络受限时的恢复流程，网络恢复后尝试从原进度续播。
- 优化视频显示、字幕与台本相关交互，以及 Windows 悬浮字幕窗口。

## 媒体库、在线作品与下载

- 改进本地作品的列表、网格、文件树和搜索结果布局。快速滚动时可直接使用已生成的缩略图。
- 媒体库保存失败时保留原有目录快照，避免失败的更新替换当前列表。
- 改进远程媒体源、在线作品浏览和下载任务交互。

## 播放历史与界面

- 「我的」播放历史新增时间线，按日期分组并显示播放时间。仍可通过页码跳转，删除记录后可撤销。
- 调整 Windows 标题栏、桌面滚动条及双端菜单交互，优化睡前模式的倒计时更新。
- 设置页在窄窗口或大字号下为下拉选项保留空间，较长的 ASMR.ONE 镜像域名可换行显示。

## 发布资产

```text
DoujinAudio-android-universal-<tag>.apk
DoujinAudio-android-universal-<tag>.apk.sha256
DoujinAudio-android-arm64-<tag>.apk
DoujinAudio-android-arm64-<tag>.apk.sha256
DoujinAudio-android-armv7-<tag>.apk
DoujinAudio-android-armv7-<tag>.apk.sha256
DoujinAudio-android-x64-<tag>.apk
DoujinAudio-android-x64-<tag>.apk.sha256
DoujinAudio-windows-x64-<tag>-setup.exe
DoujinAudio-windows-x64-<tag>-setup.exe.sha256
```

普通 Android 用户可下载 universal APK。现代手机可选择 arm64，旧款 32 位 ARM 设备选择 armv7，x86_64 仅用于对应设备或模拟器。所有 APK 都附带同名 `.sha256`，并由 GitHub Actions 校验正式签名和 ABI 后发布。

手动覆盖更新 Android 时，请下载与已安装包相同的类型。分架构 APK 的版本号带有架构偏移，从分架构 APK 改装 universal 时，即使发布版本更新，系统也可能将其判为降级。

Windows 10/11 x64 用户下载 `setup.exe`，安装包附带同名 `.sha256`，包含运行依赖并按当前用户安装。关闭主窗口后应用留在托盘，使用托盘“退出”结束应用。

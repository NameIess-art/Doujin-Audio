# Doujin Audio 更新说明

> **升级前必读**　Android 应用 ID 为 `com.doujin.audio`，不能覆盖更名前的 Android 版本，也不会继承旧应用的私有数据。当前应用的数据库从第 24 版自动升级到第 25 版。建议在升级前导出 `.dabackup`，留作旧版回退备份。完整恢复要求同平台、备份格式兼容，且备份数据库版本不得高于应用支持的版本。Windows 与 Android 间可增量合并支持的数据。更名前的数据和旧格式备份不自动迁移。

本说明涵盖 `v0.37.0` 之后的更新。

## ASMR.ONE 账号同步与下载

- 为 ASMR.ONE 待同步操作记录账号归属，待同步操作只提交到记录该操作的账号，未登录时的操作和旧版未标记归属的操作保留在本地。
- 改进 ASMR.ONE 认证凭据与令牌管理，优化下载任务持久化、临时文件清理、断点续传与失败重试处理。

## 远程媒体库、文档预览与同步

- 改进局域网媒体服务与 WebDAV 远程库控制、封面加载、搜索及排序体验，优化跨平台同步时的本地曲目索引与标签匹配范围。
- 调整作品文档（TXT / Markdown / PDF）服务命名与加载流程，远程文档预览上限为 32 MiB。

## 播放、定时、字幕与设置

- 改进播放悬浮条路由切换、Windows 播放会话控制、定时调度持久化及闹钟恢复。
- 优化 Android 音效处理与播放恢复、原生字幕与文件缓存操作，以及 Windows 悬浮字幕绘制与字幕菜单交互。
- 改进自定义翻译服务配置与「设置 → 翻译与模型」及网络设置交互。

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

# Doujin Audio 更新说明

> **升级前必读**　Android 应用 ID 为 `com.doujin.audio`，不能覆盖更名前的 Android 版本，也不会继承旧应用的私有数据。当前应用沿用第 25 版数据库结构。建议在升级前导出 `.dabackup`，留作旧版回退备份。完整恢复要求同平台、备份格式兼容，且备份数据库版本不得高于应用支持的版本。Windows 与 Android 间可增量合并支持的数据。更名前的数据和旧格式备份不自动迁移。

本说明涵盖 `v0.37.1` 之后的更新。

## 播放、视频与字幕

- 改进播放列表多选、会话详情布局、曲目切换面板、进度定位门控、队列音频编辑及字幕编辑器体验。
- 优化 Windows 播放桥接、会话控制及悬浮字幕窗口渲染。
- 优化 Android 视频输出注册与延迟释放机制，改善播放服务资源回收稳定性。

## 本地媒体库、远程源与 ASMR

- 改进媒体库排序、文件树展开与返回顶部过渡动画，优化 DLsite 批量元数据匹配流程与结果展示。
- 改进局域网共享与 WebDAV 远程媒体库控制，优化跨平台同步数据读写。
- 改进 ASMR 下载文件选择树、任务持久化与传输执行流程。

## 定时、设置、桌面与文档

- 优化定时设置页面与倒计时交互，改进设置页交互与 Windows 网络代理处理。
- 新增土耳其语项目说明文档（`README.tr.md`）。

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

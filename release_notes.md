# Doujin Audio 更新说明

本次更新涵盖 `v0.38.1` 之后的变更，包括播放控制、作品分组、Android 桌面小组件，以及 Windows 播放和悬浮字幕改进。

## 作品库与在线内容

- 支持将作品加入分组，并在选择分组时直接新建分组。修复关闭嵌套选择器时影响外层窗口的问题。
- 改进作品库封面按需加载、列表滚动和作品详情导航。
- 改进 ASMR 浏览、播放和下载流程。

## 播放、导航与显示

- 调整播放队列编辑入口，可通过选择操作或右键菜单操作队列项目。
- Android 新增桌面播放小组件，改进系统媒体通知、耳机断开处理和视频播放。
- Windows 改进系统媒体控制、悬浮播放器与悬浮字幕窗口。

## 升级前

Android 应用 ID 为 `com.doujin.audio`。本版不能覆盖更名前的 Android 应用，也不会继承其私有数据。本版数据库结构升级至第 30 版。需要保留回退选项时，请先用旧版导出 `.dabackup`。完整恢复要求同平台、备份格式兼容，且备份数据库版本不得高于目标应用支持的版本。

## 下载与校验

Android 通常可选 universal。支持 64 位 ARM 的设备可选 arm64，32 位 ARM 设备可选 armv7，x86_64 设备或模拟器可选 x64。手动覆盖更新时请选与已安装包相同的架构类型。分架构 APK 有独立的版本号偏移，换装 universal 时 Android 可能判定为降级。

Windows 10/11 x64 请下载 `setup.exe`。安装包内置所需运行依赖，按当前用户安装。每个安装包均附同名 `.sha256` 文件。GitHub Actions 在发布前校验 SHA256，Android APK 还会校验正式签名和 ABI。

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

# Doujin Audio 更新说明

本次更新涵盖 `v0.38.0` 之后的应用变更，主要改善作品库滚动和窗口缩放、播放详情返回，以及英文和日文界面的可读性。

## 作品库与作品资料

- 改进瀑布流网格布局。导入作品并插入当前列表时，重新计算受影响的卡片位置。深度滚动后调整窗口宽度时，尽量保持眼前的作品位置。
- 改进封面按需加载。快速滚动结束时，即使封面在最后几像素才进入可见区域，也会继续加载。
- 统一作品卡片和详情中的 RJ 编号样式。编辑作品资料时固定显示 `RJ` 前缀，输入字段只接收数字。编辑其他资料时保留旧版保存的非标准编号。
- 优化快速滚动时的标题栏模糊，降低滚动期间的绘制开销，停下后恢复原效果。

## 播放、导航与显示

- 修复从作品详情首次开启播放后，返回动画无法正确落到迷你播放条的问题。改进 Android 播放详情从横屏返回竖屏时的布局衔接。
- 主导航在界面空闲时提前准备尚未访问的页面，减少首次切换时的布局等待。
- 调整菜单和对话框的半透明背景、阴影与动画合成，减少重复绘制。
- 提升定时倒计时、下载状态与操作按钮、备份设置说明的文字对比度，调整共用按钮的文字与无障碍标签。

## 翻译、文档与验证工具

- 全面修订英语和日语界面文案，统一播放、作品库、下载、字幕、定时与设置等术语，同步调整 Android 系统媒体通知相关文字。
- 更新 Android 与 Windows 的应用截图，并移至 GitHub Wiki。精简四种语言的 README，应用「关于 → Wiki」可直接打开项目 Wiki。
- 扩展 Android 界面性能检查及回归测试，覆盖作品库滚动、网格插入与窗口缩放、封面加载、页面切换、播放详情返回和文字对比度。

## 升级前

Android 应用 ID 为 `com.doujin.audio`。本版不能覆盖更名前的 Android 应用，也不会继承其私有数据。本版继续使用第 27 版数据库结构。需要保留回退选项时，请先用旧版导出 `.dabackup`。完整恢复要求同平台、备份格式兼容，且备份数据库版本不得高于目标应用支持的版本。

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

# Doujin Audio 更新说明

从 `v0.39.0` 升级后，本次更新重点优化了跨端播放、媒体库索引与搜索、统计与历史页面、Windows 桌面体验以及 Android 通知和小组件表现，并修复了多个稳定性与界面布局问题。

## 播放、队列与详情体验

- **队列与播放控制优化**：优化播放队列编辑、拖动排序、循环模式弹窗与声场平衡页在大字号缩放下的布局表现；补充不可用播放会话状态提示与重试反馈。
- **字幕与时间轴**：优化时间轴字幕、悬浮字幕样式与窗口高度适配，改进字幕编辑与定位错误提示，并修复部分字幕菜单交互问题。
- **睡前模式与通知**：完善睡前模式自动触发与按钮状态校验，优化 Android 前台播放通知、桌面播放小组件（主题与交互）及定时闹钟恢复逻辑。

## 媒体库、历史与收藏

- **索引与搜索优化**：优化媒体库索引与检索性能，改进 FTS5 查询与历史记录更新路径。
- **播放历史与统计**：精简季度收听统计，完善「今天 / 昨天 / 近 7 天 / 近 30 天 / 自定义」统计视图；改进播放历史中本地与远端作品的 RJ 号解析与来源匹配。
- **元数据审核与批量处理**：优化 DLsite 元数据审核页底部导航、骨架屏对齐以及批量结果进度展示，增加已填 RJ 号筛选与字段变更对比提示。

## Windows 桌面与系统集成

- **存储空间报告**：Windows 端新增作品所在磁盘的总空间统计与提示。
- **悬浮窗与窗口交互**：优化悬浮播放器曲目数量与时间显示、任务栏缩略图异步 WIC 校验加载、侧边栏折叠与标题栏绘制。
- **右键菜单与滚动**：统一紧凑控件间距、右键菜单缩放及窗口内平滑滚动表现。

## 修复与稳定性

- 修复 Android API 24-28 下的 `enforceNavigationBarContrast` lint 报错（迁移至 `values-v29` 与 `values-night-v29`）。
- 修复声场平衡页大字号溢出、元数据审核骨架屏横向偏移、队列编辑分组胶囊宽度被拉宽等问题。
- 修复多项测试与异步数据库关闭/并发问题，提升整体回归测试与 CI 稳定性。

## 升级前

- **需要保留回退选项时，请先用旧版导出 `.dabackup`。** 本版会将数据库从第 30 版升级至第 31 版。新版导出的完整备份无法在只支持旧数据库结构的应用中整库恢复。
- 完整恢复要求来源与目标平台相同、备份格式兼容，且备份数据库版本不得高于目标应用支持的版本。Android 与 Windows 之间导入备份时只合并可迁移数据，本地目录路径和访问授权需在目标设备上单独设置。
- Android 应用 ID 为 `com.doujin.audio`。本版不能覆盖更名前的 Android 应用，也不会继承其私有数据。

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

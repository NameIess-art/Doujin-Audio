<p align="center">
  <img src="assets/icons/app_mark_light.png" alt="Doujin Audio" width="96">
</p>

<h1 align="center">Doujin Audio</h1>

<p align="center">
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/NameIess-art/Doujin-Audio"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases"><img alt="累计下载量" src="https://img.shields.io/github/downloads/NameIess-art/Doujin-Audio/total"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml"><img alt="构建状态" src="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
</p>

简体中文 | [English](README.en.md) | [日本語](README.ja.md) | [Türkçe](README.tr.md)

为 ASMR 和同人音声设计的 Android 与 Windows 播放器。整理本地收藏，在线播放作品，或让人声和环境音同时播放，分别调节音量。

**[下载最新版](https://github.com/NameIess-art/Doujin-Audio/releases/latest) · [使用指南](https://github.com/NameIess-art/Doujin-Audio/wiki) · [更新记录](release_notes.md) · [提交问题](https://github.com/NameIess-art/Doujin-Audio/issues) · [爱发电](https://ifdian.net/a/nameIess)**

<p align="center">
  <img src="docs/screenshots/android-local-library-grid.png" alt="Android 本地作品库" width="22%">
  <img src="docs/screenshots/windows-my-page.png" alt="Windows「我的」页的随机推荐和收听时长热力图" width="74%">
</p>

[查看全部截图](https://github.com/NameIess-art/Doujin-Audio/wiki/Screenshots)

## 主要功能

- **多会话播放** 为每个会话单独设置播放进度、音量、字幕和音效。
- **作品库** 扫描本地音视频目录，按封面浏览作品，编辑 RJ 编号等资料。
- **收藏夹** 在线和局域网收藏优先使用本地库中 RJ 号唯一匹配的作品。移除本地副本后，收藏会切回原来源。
- **我的** 从随机推荐中直接播放作品，在热力图上查看每天的收听时长。
- **局域网共享** 两端在「设置 → 网络服务」开启共享，在任意一端通过「添加远程媒体源 → 局域网设备」添加对方。双方都关闭访问码保护时自动配对，否则输入对方六位访问码。配对后即可相互浏览和串流播放。断线后可自动重连，地址变化时需要网络允许 UDP 发现。共享与同步默认关闭。Android 另有默认关闭的「允许远程编辑作品信息」开关，开启后 Windows 可补全手机作品资料和封面，无法删除或重命名手机文件。两端都允许同步后，连接时双向合并数据。双方开启同步后，可以在远端详情页或作品菜单中收藏对方的作品。收藏和取消收藏会自动同步，作品所属设备将其显示为本地收藏。没有匹配的本地副本且来源设备离线时，对应收藏置灰并禁用。Windows 可右键远端作品播放、添加至播放列表或选择目录下载到本地。
- **在线收听** 浏览 ASMR.ONE 和 Japanese ASMR，在线播放或下载到本地。
- **字幕与台本** 离线识别语音，或将已有台本与音频对齐。翻译后的字幕可另存为 SRT。
- **桌面播放** 在 Windows 上用快捷键控制播放，最小化到托盘后仍可查看悬浮字幕。

## 下载安装

在 [最新版](https://github.com/NameIess-art/Doujin-Audio/releases/latest) 的 **Assets** 中，按设备选择文件名含以下标识的安装包。

| 设备 | 安装包标识 |
| --- | --- |
| Android，架构不确定 | `universal` |
| Android 64 位 ARM | `arm64` |
| Android 32 位 ARM | `armv7` |
| Android x86_64 设备或模拟器 | `android-x64` |
| Windows 10/11 x64 | `-setup.exe` |

手动更新 Android 时请沿用原 APK 架构，换装 universal 可能被系统判定为降级。每个安装包都有同名的 `.sha256` 校验文件。

<details>
<summary>展开查看安装包与校验文件名</summary>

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

</details>

> **从旧版迁移** 当前 Android 应用 ID 为 `com.doujin.audio`，不能覆盖更名前的版本，也不会继承旧应用的私有数据。请先用旧版导出 `.dabackup`。兼容备份可在同平台完整恢复，跨平台仅增量合并。

## 使用与隐私

首次使用可在本地作品库添加媒体目录，或直接打开在线作品库。

[安装与更新](https://github.com/NameIess-art/Doujin-Audio/wiki/Installation) · [作品库](https://github.com/NameIess-art/Doujin-Audio/wiki/Media-Library) · [播放与字幕](https://github.com/NameIess-art/Doujin-Audio/wiki/Playback-and-Subtitles) · [Windows 快捷键](https://github.com/NameIess-art/Doujin-Audio/wiki/Windows) · [数据与排障](https://github.com/NameIess-art/Doujin-Audio/wiki/Data-and-Troubleshooting)

离线识别和台本对齐需要先下载模型，音频和台本在本机处理。主动翻译时，所选文本会发送到你配置的翻译服务。

## 参与项目

欢迎提交问题、建议功能或改进翻译。报告故障时，请附上应用版本、系统版本和复现步骤。

感谢 Flutter、AndroidX Media3、media_kit 和 libmpv 等开源项目。

[开发与发布](https://github.com/NameIess-art/Doujin-Audio/wiki/Development) · [支持项目](https://ifdian.net/a/nameIess) · [隐私说明](PRIVACY.md) · [安全说明](SECURITY.md) · [GPL-3.0](LICENSE)

<p align="center">
  <img src="assets/icons/app_mark_light.png" alt="Doujin Audio" width="96">
</p>

<h1 align="center">Doujin Audio</h1>

<p align="center">
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/NameIess-art/Doujin-Audio"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases"><img alt="Total downloads" src="https://img.shields.io/github/downloads/NameIess-art/Doujin-Audio/total"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml"><img alt="Build status" src="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
</p>

[简体中文](README.md) | English | [日本語](README.ja.md) | [Türkçe](README.tr.md)

An ASMR and doujin audio player for Android and Windows. Organize your collection, stream online, or mix voices with ambient sounds at separate volumes.

**[Download latest](https://github.com/NameIess-art/Doujin-Audio/releases/latest) · [User guide](https://github.com/NameIess-art/Doujin-Audio/wiki/English) · [Release notes](release_notes.md) · [Report an issue](https://github.com/NameIess-art/Doujin-Audio/issues)**

<p align="center">
  <img src="docs/screenshots/android-local-library-grid.png" alt="Android library" width="22%">
  <img src="docs/screenshots/windows-my-page.png" alt="Random pick and listening time heatmap on the Windows Me page" width="74%">
</p>

[View all screenshots](https://github.com/NameIess-art/Doujin-Audio/wiki/English#screenshots)

## Highlights

- **Multiple sessions** Control playback position, volume, subtitles, and audio effects separately for each session.
- **Local library** Scan audio and video folders, browse cover art, and edit details such as RJ numbers.
- **Favorites** Online and LAN favorites use the local copy when exactly one work matches the RJ number. Removing the copy restores the original source.
- **Me** Play a random pick or check the heatmap to see how long you listened each day.
- **Online catalogs** Browse ASMR.ONE and Japanese ASMR, stream titles, or download them for offline listening.
- **Subtitles and scripts** Transcribe speech offline or align an existing script with the audio. Save translated subtitles as a separate SRT file.
- **Desktop playback** Use Windows keyboard shortcuts and keep floating subtitles visible while the app is in the system tray.

## Installation

Under **Assets** in the [latest release](https://github.com/NameIess-art/Doujin-Audio/releases/latest), look for the following text in the installer filename.

| Device | Look for |
| --- | --- |
| Android, architecture unknown | `universal` |
| Android 64-bit ARM | `arm64` |
| Android 32-bit ARM | `armv7` |
| Android x86_64 device or emulator | `android-x64` |
| Windows 10/11 x64 | `-setup.exe` |

For manual Android updates, keep the same APK architecture. Android may treat a switch to universal as a downgrade. Each installer has a matching `.sha256` file.

<details>
<summary>Show installer and checksum filenames</summary>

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

> **Migrating from an older version** The Android app ID is now `com.doujin.audio`. It cannot replace the pre-rename app or inherit its private data. Export a `.dabackup` from the old app first. Compatible backups support full restores on the same platform and incremental merges across platforms.

## Getting started and privacy

Add a media folder to your local library or open an online catalog.

[English guide](https://github.com/NameIess-art/Doujin-Audio/wiki/English) · [Troubleshooting (Chinese)](https://github.com/NameIess-art/Doujin-Audio/wiki/Data-and-Troubleshooting)

Offline transcription and script alignment require a model download. Audio and scripts are processed on your device. When you request a translation, the selected text goes to your configured translation service.

## Contributing

Bug reports, feature ideas, and translation improvements are welcome. For bugs, include the app version, OS version, and steps to reproduce.

Thanks to Flutter, AndroidX Media3, media_kit, libmpv, and the other open source projects behind Doujin Audio.

[Development and releases](https://github.com/NameIess-art/Doujin-Audio/wiki/Development) · [Support the project](https://ifdian.net/a/nameIess) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [GPL-3.0](LICENSE)

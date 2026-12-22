<p align="center">
  <img src="assets/icons/app_mark_light.png" alt="Doujin Audio" width="96">
</p>

<h1 align="center">Doujin Audio</h1>

<p align="center">
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases/latest"><img alt="最新リリース" src="https://img.shields.io/github/v/release/NameIess-art/Doujin-Audio"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases"><img alt="累計ダウンロード数" src="https://img.shields.io/github/downloads/NameIess-art/Doujin-Audio/total"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml"><img alt="ビルド状況" src="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
</p>

[简体中文](README.md) | [English](README.en.md) | 日本語 | [Türkçe](README.tr.md)

ASMR・同人音声のための Android / Windows プレーヤーです。手持ちの作品を整理したり、オンラインで聴いたり、声と環境音を別々の音量で重ねて再生したりできます。

**[最新版をダウンロード](https://github.com/NameIess-art/Doujin-Audio/releases/latest) · [使い方](https://github.com/NameIess-art/Doujin-Audio/wiki/Japanese) · [更新履歴](release_notes.md) · [問題を報告](https://github.com/NameIess-art/Doujin-Audio/issues)**

<p align="center">
  <img src="docs/screenshots/android-local-library-grid.png" alt="Android の作品ライブラリ" width="22%">
  <img src="docs/screenshots/windows-my-page.png" alt="Windows のマイページにあるランダムおすすめと再生時間のヒートマップ" width="74%">
</p>

[すべてのスクリーンショットを見る](https://github.com/NameIess-art/Doujin-Audio/wiki/Japanese#スクリーンショット)

## 主な機能

- **お気に入り** オンラインや LAN の作品は、RJ 番号が一致するローカル作品が 1 件だけあれば優先します。ローカル作品を削除すると元の参照先に戻ります。
- **複数同時再生** セッションごとに再生位置、音量、字幕、音声効果を調整できます。
- **ローカルライブラリ** 音声・動画フォルダーをスキャンし、ジャケットから作品を探したり、RJ 番号などを編集したりできます。
- **マイページ** おすすめの作品をその場で再生したり、ヒートマップで日ごとの再生時間を確認したりできます。
- **オンライン作品** ASMR.ONE や Japanese ASMR の作品をストリーミング再生、またはダウンロードできます。
- **字幕と台本** オフラインで音声を文字に起こしたり、手持ちの台本を音声に同期させたりできます。翻訳した字幕は別の SRT ファイルに保存できます。
- **デスクトップ再生** Windows ではショートカットキーで再生を操作でき、タスクトレイに格納してもフローティング字幕を表示できます。

## インストール

[最新リリース](https://github.com/NameIess-art/Doujin-Audio/releases/latest) の **Assets** から、端末に応じて以下の文字列を含むファイルを選んでください。

| 端末 | ファイル名の目印 |
| --- | --- |
| Android（種類が不明な場合） | `universal` |
| Android 64 ビット ARM | `arm64` |
| Android 32 ビット ARM | `armv7` |
| Android x86_64 端末・エミュレーター | `android-x64` |
| Windows 10/11 x64 | `-setup.exe` |

Android で手動更新する際は、同じ種類の APK を選んでください。universal に切り替えるとダウングレードと判定される場合があります。各ファイルには検証用の `.sha256` が付属します。

<details>
<summary>インストーラーと検証用ファイルの名前を表示</summary>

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

> **旧版からの移行** 現在の Android アプリ ID は `com.doujin.audio` です。改名前のアプリには上書きできず、アプリ内のデータも引き継がれません。先に旧版で `.dabackup` を書き出してください。互換性のあるバックアップは同じ OS なら完全復元、異なる OS 間では差分の統合のみ可能です。

## 使い方とプライバシー

まずはローカルライブラリにメディアフォルダーを追加するか、オンライン作品一覧を開いてください。

[日本語ガイド](https://github.com/NameIess-art/Doujin-Audio/wiki/Japanese) · [トラブルシューティング（中国語）](https://github.com/NameIess-art/Doujin-Audio/wiki/Data-and-Troubleshooting)

オフライン音声認識と台本の同期にはモデルのダウンロードが必要です。音声と台本は端末内で処理します。翻訳を実行すると、選択したテキストが設定先の翻訳サービスに送信されます。

## プロジェクトへの参加

不具合の報告、機能の提案、翻訳の改善を歓迎します。不具合の報告にはアプリと OS のバージョン、再現手順を添えてください。

Flutter、AndroidX Media3、media_kit、libmpv をはじめとするオープンソースプロジェクトに感謝します。

[開発とリリース](https://github.com/NameIess-art/Doujin-Audio/wiki/Development) · [プロジェクトを支援](https://ifdian.net/a/nameIess) · [プライバシー](PRIVACY.md) · [セキュリティ](SECURITY.md) · [GPL-3.0](LICENSE)

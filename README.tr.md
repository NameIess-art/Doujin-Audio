<p align="center">
  <img src="assets/icons/app_mark_light.png" alt="Doujin Audio" width="96">
</p>

<h1 align="center">Doujin Audio</h1>

<p align="center">
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases/latest"><img alt="Son sürüm" src="https://img.shields.io/github/v/release/NameIess-art/Doujin-Audio"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/releases"><img alt="Toplam indirme" src="https://img.shields.io/github/downloads/NameIess-art/Doujin-Audio/total"></a>
  <a href="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml"><img alt="Derleme durumu" src="https://github.com/NameIess-art/Doujin-Audio/actions/workflows/flutter.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
</p>

[简体中文](README.md) | [English](README.en.md) | [日本語](README.ja.md) | Türkçe

Android ve Windows için ASMR ve doujin ses oynatıcısı. Arşivinizi düzenleyin, çevrimiçi dinleyin veya konuşmaları ve ortam seslerini farklı ses düzeylerinde birlikte çalın.

**[Son sürümü indir](https://github.com/NameIess-art/Doujin-Audio/releases/latest) · [Kullanım kılavuzu](https://github.com/NameIess-art/Doujin-Audio/wiki/Turkish) · [Sürüm notları](release_notes.md) · [Sorun bildir](https://github.com/NameIess-art/Doujin-Audio/issues)**

<p align="center">
  <img src="docs/screenshots/android-local-library-grid.png" alt="Android kitaplığı" width="22%">
  <img src="docs/screenshots/windows-my-page.png" alt="Windows’ta Ben sayfasındaki rastgele öneri ve dinleme süresi ısı haritası" width="74%">
</p>

[Tüm ekran görüntüleri](https://github.com/NameIess-art/Doujin-Audio/wiki/Turkish#ekran-görüntüleri)

## Öne çıkan özellikler

- **Birden fazla oturum** Her oturumun oynatma konumunu, ses düzeyini, altyazılarını ve ses efektlerini ayrı ayrı ayarlayın.
- **Yerel kitaplık** Ses ve video klasörlerini tarayın, eserlere kapaklarından göz atın ve RJ numarası gibi bilgileri düzenleyin.
- **Favoriler** Çevrimiçi ve yerel ağ favorilerinde RJ numarasıyla eşleşen tek bir yerel eser varsa bu kopya kullanılır. Kopya kaldırılınca özgün kaynağa dönülür.
- **Ben** Rastgele önerilen bir eseri dinleyin veya ısı haritasından günlük dinleme sürenizi inceleyin.
- **Çevrimiçi kataloglar** ASMR.ONE ve Japanese ASMR içeriklerini çevrimiçi dinleyin veya indirin.
- **Altyazılar ve metinler** Konuşmayı çevrimdışı olarak yazıya dökün veya mevcut metni sesle eşleştirin. Çevrilen altyazıları ayrı bir SRT dosyasına kaydedin.
- **Masaüstünde oynatma** Windows’ta oynatmayı klavye kısayollarıyla yönetin. Uygulama sistem tepsisindeyken de kayan altyazıları görebilirsiniz.

## Kurulum

[Son sürümün](https://github.com/NameIess-art/Doujin-Audio/releases/latest) **Assets** bölümünde, dosya adında cihazınıza uygun ifadeyi arayın.

| Cihaz | Dosya adındaki ifade |
| --- | --- |
| Android, mimari bilinmiyorsa | `universal` |
| Android 64 bit ARM | `arm64` |
| Android 32 bit ARM | `armv7` |
| Android x86_64 cihaz veya emülatör | `android-x64` |
| Windows 10/11 x64 | `-setup.exe` |

Android’de elle güncelleme yaparken aynı APK mimarisini seçin. Android, universal paketine geçişi sürüm düşürme olarak algılayabilir. Her paketin karşılık gelen bir `.sha256` dosyası vardır.

<details>
<summary>Kurulum ve sağlama toplamı dosyalarının adlarını göster</summary>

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

> **Eski sürümden geçiş** Android uygulama kimliği artık `com.doujin.audio`. Ad değişikliğinden önceki uygulamanın üzerine kurulamaz ve özel verileri otomatik olarak devralmaz. Önce eski uygulamadan bir `.dabackup` dosyası dışa aktarın. Uyumlu yedekler aynı platformda tamamen geri yüklenebilir. Farklı platformlar arasında yalnızca artımlı birleştirme yapılır.

## İlk adımlar ve gizlilik

Yerel kitaplığa bir medya klasörü ekleyin veya çevrimiçi bir katalog açın.

[Türkçe kılavuz](https://github.com/NameIess-art/Doujin-Audio/wiki/Turkish) · [Sorun giderme (Çince)](https://github.com/NameIess-art/Doujin-Audio/wiki/Data-and-Troubleshooting)

Çevrimdışı konuşma tanıma ve metin eşleştirme için önce model indirilir. Ses ve metin cihazınızda işlenir. Çeviri istediğinizde seçilen metin ayarladığınız çeviri hizmetine gönderilir.

## Katkıda bulunun

Hata bildirimleri, özellik önerileri ve çeviri düzeltmeleriyle katkıda bulunabilirsiniz. Hata bildirirken uygulama ve işletim sistemi sürümlerini ve hatayı yeniden oluşturma adımlarını ekleyin.

Flutter, AndroidX Media3, media_kit, libmpv ve diğer açık kaynak projelerine teşekkürler.

[Geliştirme ve sürümler](https://github.com/NameIess-art/Doujin-Audio/wiki/Development) · [Projeyi destekleyin](https://ifdian.net/a/nameIess) · [Gizlilik](PRIVACY.md) · [Güvenlik](SECURITY.md) · [GPL-3.0](LICENSE)

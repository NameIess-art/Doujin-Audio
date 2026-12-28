import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart' as semver;

import '../../../core/cache/app_cache_service.dart';
import '../../../core/errors/native_result.dart';
import '../../../core/immutable_collections.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_display.dart';
import '../../../core/platform/app_platform.dart';
import '../../../core/platform/update_platform_service.dart';

export 'app_update_models.dart';

import 'app_update_models.dart';

part 'app_update_github_models.dart';

class AppUpdateChecksumException extends FormatException {
  const AppUpdateChecksumException([
    super.message = 'Update checksum verification failed.',
  ]);
}

class AppUpdateDownloadCancelledException implements Exception {
  const AppUpdateDownloadCancelledException();
}

class AppUpdateService {
  AppUpdateService({
    UpdatePlatformService? platform,
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? temporaryDirectoryProvider,
    DateTime Function()? clock,
    bool? isWindows,
    bool? isAndroid,
    int maxDownloadBytes = defaultMaxDownloadBytes,
  }) : assert(maxDownloadBytes > 0),
       _platform = platform ?? UpdatePlatformService(),
       _httpClientFactory = httpClientFactory ?? (() => HttpClient()),
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory,
       _clock = clock ?? DateTime.now,
       _isWindows = isWindows ?? AppPlatform.isWindows,
       _isAndroid = isAndroid ?? AppPlatform.isAndroid,
       _maxDownloadBytes = maxDownloadBytes;

  static const String owner = 'NameIess-art';
  static const String repo = 'doujin-audio';
  static const ReleaseChannelConfig releaseChannel =
      ReleaseChannelConfig.stable;
  static const String releasesApi =
      'https://api.github.com/repos/$owner/$repo/releases?per_page=30';
  static const String latestReleasePage =
      'https://github.com/$owner/$repo/releases/latest';
  static const String repositoryPage = 'https://github.com/$owner/$repo';
  static const String releasesPage = 'https://github.com/$owner/$repo/releases';
  static const int defaultMaxDownloadBytes = 512 * 1024 * 1024;
  static const int _maxChecksumBytes = 64 * 1024;
  static const Duration _requestTimeout = Duration(seconds: 15);
  static const Duration _downloadIdleTimeout = Duration(seconds: 30);
  static const Duration _downloadProgressInterval = Duration(milliseconds: 75);
  final UpdatePlatformService _platform;
  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _temporaryDirectoryProvider;
  final DateTime Function() _clock;
  final bool _isWindows;
  final bool _isAndroid;
  final int _maxDownloadBytes;
  ({String path, String checksum, CachePathLease lease})? _verifiedDownload;
  HttpClient? _downloadClient;
  bool _downloadCancelled = false;
  SendPort? _hashCancellation;
  String? _downloadWritePath;
  bool _disposed = false;
  String? _activeDownloadIdentity;
  Future<File>? _activeDownload;
  final Set<void Function(double? progress)> _downloadListeners =
      <void Function(double? progress)>{};
  final Map<String, Future<UpdateInstallResult>> _activeInstalls =
      <String, Future<UpdateInstallResult>>{};

  void cancelDownload() {
    if (_activeDownload == null || _downloadCancelled) return;
    _downloadCancelled = true;
    _abortDownload();
  }

  void _abortDownload() {
    _hashCancellation?.send(null);
    _downloadClient?.close(force: true);
  }

  void _checkDownload() {
    if (_downloadCancelled) throw const AppUpdateDownloadCancelledException();
    if (_disposed) throw StateError('Update service has been disposed.');
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _abortDownload();
    _verifiedDownload?.lease.release();
    _verifiedDownload = null;
  }

  void releaseDownloadedUpdate(File file) {
    if (_verifiedDownload?.path != path.normalize(file.absolute.path)) return;
    _verifiedDownload?.lease.release();
    _verifiedDownload = null;
  }

  Future<AppUpdateInfo> checkLatest() async {
    final currentVersion = await currentAppVersion();
    if (_parseVersion(currentVersion.versionName) == null) {
      throw const FormatException('Current app version is unavailable.');
    }
    final client = _httpClientFactory();
    try {
      client.connectionTimeout = _requestTimeout;
    } catch (_) {
      // Test doubles and platform clients may not expose socket settings.
    }
    try {
      try {
        return await _checkLatestFromApi(client, currentVersion);
      } catch (error, stackTrace) {
        AppLogService.warning(
          'update_api_check_failed_falling_back_to_release_page',
          error: error,
          stackTrace: stackTrace,
        );
        return await _checkLatestFromReleasePage(client, currentVersion);
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<AppUpdateInfo> _checkLatestFromApi(
    HttpClient client,
    AppVersionInfo currentVersion,
  ) async {
    final request = await client
        .getUrl(Uri.parse(releasesApi))
        .timeout(_requestTimeout);
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.github+json',
    );
    request.headers.set(HttpHeaders.userAgentHeader, 'Doujin Audio updater');
    final response = await request.close().timeout(_requestTimeout);
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(_downloadIdleTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const HttpException('GitHub release request failed.');
    }
    final releases = await compute(_decodeGitHubReleases, body);
    final compatibleRelease = _selectCompatibleRelease(
      releases,
      currentVersion,
    );
    if (compatibleRelease == null) {
      return _noCompatibleRelease(currentVersion);
    }
    return _buildUpdateInfo(
      currentVersion: currentVersion,
      tagName: compatibleRelease.tagName,
      releaseName: compatibleRelease.name,
      releaseUrl: compatibleRelease.htmlUrl,
      publishedAt: compatibleRelease.publishedAt,
      assets: compatibleRelease.assets,
    );
  }

  Future<AppUpdateInfo> _checkLatestFromReleasePage(
    HttpClient client,
    AppVersionInfo currentVersion,
  ) async {
    final tagName = await _resolveLatestReleaseTag(client);
    if (!_isCompatibleTag(tagName, currentVersion)) {
      return _noCompatibleRelease(currentVersion);
    }
    final assets = await _fetchExpandedReleaseAssets(client, tagName);
    return _buildUpdateInfo(
      currentVersion: currentVersion,
      tagName: tagName,
      releaseName: 'Doujin Audio $tagName',
      releaseUrl: Uri.parse(
        'https://github.com/$owner/$repo/releases/tag/$tagName',
      ),
      assets: assets,
    );
  }

  static AppUpdateInfo _noCompatibleRelease(AppVersionInfo currentVersion) {
    return AppUpdateInfo(
      currentVersion: currentVersion,
      latestVersionName: currentVersion.versionName,
      tagName: '',
      assetName: null,
      assetUrl: null,
      checksumAssetUrl: null,
      releaseUrl: releasesPage,
      isUpdateAvailable: false,
      status: AppUpdateStatus.noCompatibleRelease,
    );
  }

  static _GitHubRelease? _selectCompatibleRelease(
    List<_GitHubRelease> releases,
    AppVersionInfo currentVersion,
  ) {
    final candidates = releases
        .where((release) {
          if (release.isDraft) return false;
          final tagName = release.tagName;
          if (!_isCompatibleTag(tagName, currentVersion)) return false;
          final version = _parseVersionFromTag(tagName);
          if (version == null) return false;
          final current = _parseVersion(currentVersion.versionName);
          final currentIsPrerelease = current?.isPreRelease == true;
          if (!currentIsPrerelease && version.isPreRelease) return false;
          if (!currentIsPrerelease && release.isPrerelease) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
    if (candidates.isEmpty) return null;
    candidates.sort((left, right) {
      final leftVersion = _parseVersionFromTag(left.tagName);
      final rightVersion = _parseVersionFromTag(right.tagName);
      if (leftVersion == null && rightVersion == null) return 0;
      if (leftVersion == null) return 1;
      if (rightVersion == null) return -1;
      return rightVersion.compareTo(leftVersion);
    });
    return candidates.first;
  }

  @visibleForTesting
  static Map<String, dynamic>? selectCompatibleReleaseForTesting(
    List<Map<String, dynamic>> releases,
    AppVersionInfo currentVersion,
  ) {
    return _selectCompatibleRelease(
      releases
          .map(_GitHubRelease.fromJson)
          .whereType<_GitHubRelease>()
          .toList(growable: false),
      currentVersion,
    )?.toJson();
  }

  @visibleForTesting
  static AppUpdateInfo buildUpdateInfoForTesting({
    required AppVersionInfo currentVersion,
    required String tagName,
    required String releaseUrl,
    required List<Map<String, dynamic>> assets,
    String? releaseName,
    DateTime? publishedAt,
  }) {
    final releaseUri = _parseGitHubWebUri(releaseUrl);
    if (releaseUri == null) {
      throw ArgumentError.value(releaseUrl, 'releaseUrl', 'Invalid web URL.');
    }
    return _buildUpdateInfo(
      currentVersion: currentVersion,
      tagName: tagName,
      releaseUrl: releaseUri,
      assets: assets
          .map(_GitHubAsset.fromJson)
          .whereType<_GitHubAsset>()
          .toList(growable: false),
      releaseName: releaseName,
      publishedAt: publishedAt,
    );
  }

  static bool _isCompatibleTag(String tagName, AppVersionInfo currentVersion) {
    final version = _parseVersionFromTag(tagName);
    if (version == null) return false;
    final current = _parseVersion(currentVersion.versionName);
    final currentIsPrerelease = current?.isPreRelease == true;
    return currentIsPrerelease || !version.isPreRelease;
  }

  Future<String> _resolveLatestReleaseTag(HttpClient client) async {
    final request = await client
        .getUrl(Uri.parse(latestReleasePage))
        .timeout(_requestTimeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.userAgentHeader, 'Doujin Audio updater');
    final response = await request.close().timeout(_requestTimeout);
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(_downloadIdleTimeout);
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (location != null && location.isNotEmpty) {
      final tagName = _tagNameFromReleaseUri(
        Uri.parse(latestReleasePage).resolve(location),
      );
      if (tagName != null) return tagName;
      throw const HttpException(
        'GitHub latest release redirected to an unexpected location.',
      );
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      final tagName = _tagNameFromReleaseHtml(body);
      if (tagName != null) return tagName;
    }
    throw const HttpException('GitHub latest release page request failed.');
  }

  Future<List<_GitHubAsset>> _fetchExpandedReleaseAssets(
    HttpClient client,
    String tagName,
  ) async {
    final uri = Uri.parse('$releasesPage/expanded_assets/$tagName');
    final request = await client.getUrl(uri).timeout(_requestTimeout);
    request.headers.set(HttpHeaders.userAgentHeader, 'Doujin Audio updater');
    final response = await request.close().timeout(_requestTimeout);
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(_downloadIdleTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const HttpException('GitHub release asset page request failed.');
    }
    final assets = _parseExpandedReleaseAssets(body);
    if (assets.isEmpty) {
      throw const FormatException('No release assets were found.');
    }
    return assets;
  }

  static AppUpdateInfo _buildUpdateInfo({
    required AppVersionInfo currentVersion,
    required String tagName,
    required Uri releaseUrl,
    required List<_GitHubAsset> assets,
    String? releaseName,
    DateTime? publishedAt,
  }) {
    final latestVersionName = _versionNameFromTag(tagName);
    final newer = _isNewerVersion(
      latestVersionName,
      currentVersion.versionName,
    );
    final updateAsset = _selectUpdateAsset(assets, currentVersion, tagName);
    final assetName = updateAsset?.name;
    final assetUrl = updateAsset?.browserDownloadUrl.toString();
    final checksumAsset = assetName == null
        ? null
        : assets.cast<_GitHubAsset?>().firstWhere(
            (asset) => asset?.name == '$assetName.sha256',
            orElse: () => null,
          );
    final status = !newer
        ? AppUpdateStatus.upToDate
        : updateAsset == null
        ? AppUpdateStatus.missingAsset
        : checksumAsset == null
        ? AppUpdateStatus.missingChecksum
        : AppUpdateStatus.updateAvailable;
    return AppUpdateInfo(
      currentVersion: currentVersion,
      latestVersionName: latestVersionName,
      tagName: tagName,
      releaseName: releaseName,
      assetName: assetName,
      assetUrl: assetUrl,
      checksumAssetUrl: checksumAsset?.browserDownloadUrl.toString(),
      releaseUrl: releaseUrl.toString(),
      publishedAt: publishedAt,
      isUpdateAvailable: status == AppUpdateStatus.updateAvailable,
      status: status,
    );
  }

  Future<AppVersionInfo> currentAppVersion() =>
      _platform.readCurrentAppVersion();

  Future<File> downloadUpdate(
    AppUpdateInfo info, {
    required void Function(double? progress) onProgress,
  }) async {
    if (_disposed) throw StateError('Update service has been disposed.');
    final identity =
        '${info.assetUrl}|${info.checksumAssetUrl}|${info.assetName}';
    final active = _activeDownload;
    if (active != null) {
      if (_activeDownloadIdentity == identity) {
        _downloadListeners.add(onProgress);
        try {
          return await active;
        } finally {
          _downloadListeners.remove(onProgress);
        }
      }
      try {
        await active;
      } catch (_) {
        // A different failed download must still release the single-flight slot.
      }
      return downloadUpdate(info, onProgress: onProgress);
    }

    _downloadCancelled = false;
    _activeDownloadIdentity = identity;
    _downloadListeners.add(onProgress);
    void broadcast(double? progress) {
      for (final listener in List<void Function(double?)>.from(
        _downloadListeners,
      )) {
        listener(progress);
      }
    }

    late final Future<File> future;
    future = _downloadUpdateOnce(info, onProgress: broadcast).whenComplete(() {
      if (identical(_activeDownload, future)) {
        _activeDownload = null;
        _activeDownloadIdentity = null;
        _downloadListeners.clear();
      }
    });
    _activeDownload = future;
    try {
      return await future;
    } finally {
      _downloadListeners.remove(onProgress);
    }
  }

  Future<File> _downloadUpdateOnce(
    AppUpdateInfo info, {
    required void Function(double? progress) onProgress,
  }) async {
    final tempDir = await _temporaryDirectoryProvider();
    _checkDownload();
    final assetName = info.assetName;
    final assetUrl = info.assetUrl;
    if (assetName == null || assetUrl == null || !info.canDownload) {
      throw const FormatException('No downloadable update is available.');
    }
    final updateDir = Directory(path.join(tempDir.path, 'updates'));
    if (!await updateDir.exists()) {
      await updateDir.create(recursive: true);
    }
    final file = File(
      path.join(
        updateDir.path,
        _safeFileName(
          assetName,
          extension: info.currentVersion.platform == 'windows'
              ? '.exe'
              : '.apk',
        ),
      ),
    );
    _checkDownload();
    final partialFile = File('${file.path}.part');
    final filePath = path.normalize(file.absolute.path);
    final cacheLease = AppCacheService.protectPaths(<String>[
      file.path,
      partialFile.path,
    ]);
    var retained = false;
    var ownsOutput = false;
    final client = _httpClientFactory();
    _downloadClient = client;
    try {
      client.connectionTimeout = _requestTimeout;
    } catch (_) {
      // Test doubles and platform clients may not expose socket settings.
    }
    try {
      final checksumUrl = info.checksumAssetUrl;
      if (checksumUrl == null || checksumUrl.isEmpty) {
        throw const FormatException(
          'The release does not provide a checksum for this update.',
        );
      }
      final expectedChecksum = await _downloadExpectedChecksum(
        client,
        checksumUrl,
        assetName,
      );
      _checkDownload();
      final verified = _verifiedDownload;
      if (verified?.path == filePath &&
          verified?.checksum == expectedChecksum &&
          await file.exists() &&
          await _downloadChecksum(file.path) == expectedChecksum) {
        onProgress(1);
        _checkDownload();
        final previous = _verifiedDownload;
        _verifiedDownload = (
          path: filePath,
          checksum: expectedChecksum,
          lease: cacheLease,
        );
        retained = true;
        previous?.lease.release();
        return file;
      }
      _checkDownload();
      if (_activeInstalls.containsKey(filePath)) {
        throw StateError('Cannot replace an update while it is installing.');
      }
      // Serialize destructive writes against install calls, which can start
      // while the checksum request or local verification is awaiting I/O.
      _downloadWritePath = filePath;
      releaseDownloadedUpdate(file);
      ownsOutput = true;
      if (await file.exists()) await file.delete();
      if (await partialFile.exists()) await partialFile.delete();
      _checkDownload();
      final request = await client
          .getUrl(Uri.parse(assetUrl))
          .timeout(_requestTimeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'Doujin Audio updater');
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw const HttpException('Update download failed.');
      }

      final total = response.contentLength;
      if (total > _maxDownloadBytes) {
        await response.listen(null).cancel();
        throw const HttpException(
          'Update download exceeds maximum allowed size.',
        );
      }
      var received = 0;
      final progressTimer = Stopwatch();
      final sink = partialFile.openWrite();
      try {
        if (total <= 0) onProgress(null);
        await for (final chunk in response.timeout(_downloadIdleTimeout)) {
          _checkDownload();
          received += chunk.length;
          if (received > _maxDownloadBytes) {
            throw const HttpException(
              'Update download exceeds maximum allowed size.',
            );
          }
          sink.add(chunk);
          if (total > 0 &&
              received < total &&
              (!progressTimer.isRunning ||
                  progressTimer.elapsed >= _downloadProgressInterval)) {
            progressTimer
              ..reset()
              ..start();
            onProgress(received / total);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (await _downloadChecksum(partialFile.path) != expectedChecksum) {
        throw const AppUpdateChecksumException();
      }
      await partialFile.rename(file.path);
      await file.setLastModified(_clock());
      _checkDownload();
      await AppCacheService.enforceLimit();
      _checkDownload();
      onProgress(1);
      _checkDownload();
      final previous = _verifiedDownload;
      // Android hands a FileProvider URI to an external installer and returns
      // before it finishes reading. Keep at most this one verified package until
      // replacement or service disposal; the native call's Future is too short.
      _verifiedDownload = (
        path: filePath,
        checksum: expectedChecksum,
        lease: cacheLease,
      );
      retained = true;
      previous?.lease.release();
      return file;
    } catch (error) {
      if (ownsOutput) {
        try {
          if (await partialFile.exists()) await partialFile.delete();
        } catch (cleanupError, cleanupStack) {
          AppLogService.warning(
            'update_partial_cleanup_failed',
            error: cleanupError,
            stackTrace: cleanupStack,
          );
        }
        try {
          if (await file.exists()) await file.delete();
        } catch (cleanupError, cleanupStack) {
          AppLogService.warning(
            'update_file_cleanup_failed',
            error: cleanupError,
            stackTrace: cleanupStack,
          );
        }
      }
      if (_downloadCancelled) throw const AppUpdateDownloadCancelledException();
      rethrow;
    } finally {
      client.close(force: true);
      if (_downloadWritePath == filePath) _downloadWritePath = null;
      if (identical(_downloadClient, client)) _downloadClient = null;
      if (!retained) cacheLease.release();
    }
  }

  Future<String> _downloadChecksum(String filePath) async {
    _checkDownload();
    final ready = ReceivePort();
    ready.listen((port) {
      _hashCancellation = port as SendPort;
      if (_downloadCancelled || _disposed) _hashCancellation!.send(null);
    });
    try {
      final checksum = await _fileChecksum(filePath, ready.sendPort);
      _checkDownload();
      return checksum;
    } finally {
      ready.close();
      _hashCancellation = null;
    }
  }

  static Future<String> _fileChecksum(
    String filePath, [
    SendPort? ready,
  ]) => Isolate.run(() async {
    // Stop reading before cleanup, without interrupting install verification.
    final cancellation = ready == null ? null : ReceivePort();
    var cancelled = false;
    cancellation?.listen((_) => cancelled = true);
    ready?.send(cancellation!.sendPort);
    try {
      final bytes = File(filePath).openRead().takeWhile((_) => !cancelled);
      final digest = await sha256.bind(bytes).first;
      return digest.toString();
    } finally {
      cancellation?.close();
    }
  });

  Future<String> _downloadExpectedChecksum(
    HttpClient client,
    String checksumUrl,
    String assetName,
  ) async {
    final request = await client
        .getUrl(Uri.parse(checksumUrl))
        .timeout(_requestTimeout);
    request.headers.set(HttpHeaders.userAgentHeader, 'Doujin Audio updater');
    final response = await request.close().timeout(_requestTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.listen(null).cancel();
      throw const HttpException('Update checksum download failed.');
    }
    if (response.contentLength > _maxChecksumBytes) {
      await response.listen(null).cancel();
      throw const AppUpdateChecksumException(
        'Update checksum file is too large.',
      );
    }
    final chunks = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(_downloadIdleTimeout)) {
      _checkDownload();
      if (chunks.length + chunk.length > _maxChecksumBytes) {
        throw const AppUpdateChecksumException(
          'Update checksum file is too large.',
        );
      }
      chunks.add(chunk);
    }
    final body = utf8.decode(chunks.takeBytes());
    return parseExpectedChecksum(body, assetName);
  }

  @visibleForTesting
  static String parseExpectedChecksum(String body, String assetName) {
    final trimmed = body.trim();
    final match = RegExp(
      r'^([a-fA-F0-9]{64})(?:\s+\*?.+)?$',
    ).firstMatch(trimmed);
    if (match == null) {
      throw const AppUpdateChecksumException('Update checksum file is invalid.');
    }
    final listedName = trimmed.split(RegExp(r'\s+')).skip(1).join(' ');
    if (listedName.isNotEmpty &&
        listedName.replaceFirst('*', '') != assetName) {
      throw const AppUpdateChecksumException(
        'Update checksum does not describe the selected asset.',
      );
    }
    return match.group(1)!.toLowerCase();
  }

  Future<bool> canInstallUnknownApps() async {
    if (!_isAndroid) return true;
    final result = await _platform.canInstallUnknownApps();
    _logNativeFailure('canInstallUnknownApps', result);
    return result.valueOrNull ?? false;
  }

  Future<bool> openInstallPermissionSettings() async {
    if (!_isAndroid) return false;
    final result = await _platform.openInstallPermissionSettings();
    _logNativeFailure('openInstallPermissionSettings', result);
    return result.valueOrNull ?? false;
  }

  Future<bool> openReleasePage(String url) async {
    try {
      final result = await _platform.openReleasePage(url);
      _logNativeFailure('openReleasePage', result);
      return result.valueOrNull ?? false;
    } catch (error, stackTrace) {
      AppLogService.warning(
        'open_release_page_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  Future<UpdateInstallResult> installUpdate(File file) async {
    if (_disposed) throw StateError('Update service has been disposed.');
    final installPath = path.normalize(file.absolute.path);
    final active = _activeInstalls[installPath];
    if (active != null) return active;
    if (_downloadWritePath == installPath) {
      throw StateError('Cannot install an update while it is downloading.');
    }
    late final Future<UpdateInstallResult> future;
    future = _installUpdateOnce(file).whenComplete(() {
      if (identical(_activeInstalls[installPath], future)) {
        _activeInstalls.remove(installPath);
      }
    });
    _activeInstalls[installPath] = future;
    return future;
  }

  Future<UpdateInstallResult> _installUpdateOnce(File file) async {
    final lease = AppCacheService.protectPaths([file.absolute.path]);
    try {
      final result = await _launchUpdateInstaller(file);
      if (!result.ok && !result.needsPermission) releaseDownloadedUpdate(file);
      return result;
    } catch (_) {
      releaseDownloadedUpdate(file);
      rethrow;
    } finally {
      lease.release();
    }
  }

  Future<UpdateInstallResult> _launchUpdateInstaller(File file) async {
    final verified = _verifiedDownload;
    final filePath = path.normalize(file.absolute.path);
    // A same-size replacement can preserve the original modification time.
    if (verified == null ||
        verified.path != filePath ||
        !await file.exists() ||
        await _fileChecksum(file.path) != verified.checksum) {
      return const UpdateInstallResult(
        ok: false,
        needsPermission: false,
        message:
            'Update checksum verification failed. Download the update again.',
      );
    }
    final result = _isWindows
        ? await _platform.installWindowsUpdate(file.path)
        : await _platform.installApk(file.path);
    _logNativeFailure('installUpdate', result);
    final installResult = result.valueOrNull;
    return installResult ??
        UpdateInstallResult(
          ok: false,
          needsPermission: false,
          message: result.errorOrNull,
        );
  }

  static void _logNativeFailure<T>(String method, NativeResult<T> result) {
    if (result case NativeFailure<T>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'update_platform_method_failed method=$method code=$code',
        error: <String, Object?>{'message': message, 'details': details},
      );
    }
  }

  static _GitHubAsset? _selectUpdateAsset(
    List<_GitHubAsset> assets,
    AppVersionInfo version,
    String tagName,
  ) {
    if (version.platform == 'windows') {
      final name = 'DoujinAudio-windows-x64-$tagName-setup.exe';
      return assets.cast<_GitHubAsset?>().firstWhere(
        (asset) => asset?.name == name,
        orElse: () => null,
      );
    }
    return _selectApkAsset(
      assets,
      androidAssetVariant: version.androidAssetVariant,
      tagName: tagName,
    );
  }

  static _GitHubAsset? _selectApkAsset(
    List<_GitHubAsset> assets, {
    String? androidAssetVariant,
    String? tagName,
  }) {
    final assetPrefix = releaseChannel.androidAssetPrefixFor(
      androidAssetVariant,
    );
    final exactName =
        tagName != null && tagName.isNotEmpty ? '$assetPrefix$tagName.apk' : null;
    return assets.cast<_GitHubAsset?>().firstWhere((asset) {
      final name = asset?.name ?? '';
      if (exactName != null) return name == exactName;
      return name.startsWith(assetPrefix) &&
          name.toLowerCase().endsWith('.apk');
    }, orElse: () => null);
  }

  @visibleForTesting
  static Map<String, dynamic>? selectApkAssetForTesting(
    List<Map<String, dynamic>> assets, {
    String? androidAssetVariant,
    String? tagName,
  }) => _selectApkAsset(
    assets
        .map(_GitHubAsset.fromJson)
        .whereType<_GitHubAsset>()
        .toList(growable: false),
    androidAssetVariant: androidAssetVariant,
    tagName: tagName,
  )?.toJson();

  static List<_GitHubAsset> _parseExpandedReleaseAssets(String html) {
    final links = RegExp(
      r'href="([^"]*/releases/download/[^"]+)"',
    ).allMatches(html);
    final assets = <_GitHubAsset>[];
    final seen = <String>{};
    for (final link in links) {
      final rawHref = link.group(1)?.replaceAll('&amp;', '&') ?? '';
      if (rawHref.isEmpty || !seen.add(rawHref)) continue;
      try {
        final uri = Uri.parse('https://github.com').resolve(rawHref);
        final name = uri.pathSegments.isNotEmpty
            ? Uri.decodeComponent(uri.pathSegments.last)
            : '';
        if (name.isEmpty) continue;
        final asset = _GitHubAsset.fromJson(<String, dynamic>{
          'name': name,
          'browser_download_url': uri.toString(),
        });
        if (asset != null) assets.add(asset);
      } on FormatException {
        continue;
      } on ArgumentError {
        continue;
      }
    }
    return assets;
  }

  @visibleForTesting
  static List<Map<String, dynamic>> parseExpandedReleaseAssetsForTesting(
    String html,
  ) => _parseExpandedReleaseAssets(
    html,
  ).map((asset) => asset.toJson()).toList(growable: false);

  static String? _tagNameFromReleaseHtml(String html) {
    final canonical = RegExp(
      r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"',
    ).firstMatch(html);
    if (canonical != null) {
      final canonicalUri = Uri.tryParse(canonical.group(1)!);
      if (canonicalUri != null) {
        final tagName = _tagNameFromReleaseUri(canonicalUri);
        if (tagName != null) return tagName;
      }
    }
    final releaseLink = RegExp(
      '/${RegExp.escape(owner)}/${RegExp.escape(repo)}/releases/tag/([^"\'<>\\s/?#]+)',
      caseSensitive: false,
    ).firstMatch(html);
    if (releaseLink == null) return null;
    try {
      final tagName = Uri.decodeComponent(releaseLink.group(1)!).trim();
      return tagName.isEmpty ? null : tagName;
    } on ArgumentError {
      return null;
    }
  }

  static String? _tagNameFromReleaseUri(Uri uri) {
    if (uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final segments = uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.length != 5 ||
        segments[0].toLowerCase() != owner.toLowerCase() ||
        segments[1].toLowerCase() != repo.toLowerCase() ||
        segments[2] != 'releases' ||
        segments[3] != 'tag') {
      return null;
    }
    final tagName = segments[4].trim();
    return tagName.isEmpty ? null : tagName;
  }

  static String _versionNameFromTag(String tagName) {
    final normalized = tagName.trim();
    return normalized.startsWith('v') ? normalized.substring(1) : normalized;
  }

  static bool _isNewerVersion(String latest, String current) {
    final latestVersion = _parseVersion(latest);
    final currentVersion = _parseVersion(current);
    if (latestVersion == null || currentVersion == null) return false;
    return latestVersion.compareTo(currentVersion) > 0;
  }

  static semver.Version? _parseVersionFromTag(String? tagName) {
    if (tagName == null) return null;
    return _parseVersion(_versionNameFromTag(tagName));
  }

  static semver.Version? _parseVersion(String value) {
    try {
      return semver.Version.parse(value.split('+').first.trim());
    } catch (_) {
      return null;
    }
  }

  static String _safeFileName(String value, {String extension = '.apk'}) {
    final updateExtension = extension;
    final cleaned = PathDisplay.safeFileName(
      value,
      replacement: '_',
      collapseWhitespace: false,
      fallback: 'DoujinAudio-update',
    );
    return cleaned.toLowerCase().endsWith(updateExtension)
        ? cleaned
        : '$cleaned$updateExtension';
  }
}

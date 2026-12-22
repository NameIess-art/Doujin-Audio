import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/data_support/application/storage_usage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/storage_usage_service');
  const scanEvents = EventChannel('test/storage_usage_service/scan_events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockStreamHandler(scanEvents, null);
  });

  MusicTrack track(String path, int? bytes) => MusicTrack(
    path: path,
    displayName: 'Track',
    groupKey: 'group',
    groupTitle: 'Group',
    groupSubtitle: '',
    isSingle: true,
    fileSizeBytes: bytes,
  );

  group('Windows library drives', () {
    final calls = <String>[];
    final tracks = <MusicTrack>[];
    final gateway = FileCachePlatformGateway(
      channel: channel,
      isWindows: () => true,
    );
    final service = StorageUsageService(
      fileCacheGateway: gateway,
      libraryTracks: () => tracks,
      cacheBytes: () async => 0,
    );

    setUp(() {
      calls.clear();
      tracks.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        final drive = (call.arguments as Map)['drive'] as String;
        calls.add(drive);
        if (drive == r'Z:\') {
          return {
            'ok': false,
            'errorCode': 'platform_error',
            'error': 'offline',
          };
        }
        return {
          'ok': true,
          'value': {
            'totalBytes': drive == r'D:\' ? 1000 : 2000,
            'availableBytes': drive == r'D:\' ? 200 : 500,
          },
        };
      });
    });

    test('counts a drive once across folders and path spellings', () async {
      tracks.addAll([
        track(r'd:\作品 A\track.mp3', 100),
        track('D:/作品 A/TRACK.mp3', 100),
        track(r'D:\其他\track.mp3', 75),
        track('https://example.org/remote.mp3', 750),
      ]);
      final usage = await service.load();
      expect(calls, [r'D:\']);
      expect(usage.drives, ['D:']);
      expect(usage.totalBytes, 1000);
      expect(usage.availableBytes, 200);
      expect(usage.audioLibraryBytes, 175);
      expect(usage.otherUsedBytes, 625);
    });

    test('sums all library drives including tracks of unknown size', () async {
      tracks.addAll([
        track('E:/music/track.wav', null),
        track(r'D:\a.mp3', 100),
      ]);
      final usage = await service.load();
      expect(calls, unorderedEquals([r'D:\', r'E:\']));
      expect(usage.drives, ['D:', 'E:']);
      expect(usage.totalBytes, 3000);
      expect(usage.availableBytes, 700);
      expect(usage.audioLibraryBytes, 100);
      expect(usage.otherUsedBytes, 2200);
    });

    test(
      'never substitutes the app drive for an empty or remote library',
      () async {
        tracks.addAll([
          track('https://example.org/online.mp3', 400),
          track('D:relative', 50),
        ]);
        final usage = await service.load();
        expect(usage.isAvailable, isFalse);
        expect(usage.noLocalDrives, isTrue);
        expect(calls, isEmpty);
      },
    );

    test('does not publish a partial sum for an offline drive', () async {
      tracks.addAll([track('D:/one.mp3', 100), track('Z:/two.mp3', 200)]);
      final usage = await service.load();
      expect(usage.isAvailable, isFalse);
      expect(usage.noLocalDrives, isFalse);
    });
  });

  test('sums distinct local tracks and derives other occupied space', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object?>{
        'ok': true,
        'value': <String, Object?>{
          'totalBytes': 1000,
          'availableBytes': 400,
          'storageRoots': <String>['/audio'],
        },
      };
    });
    final gateway = FileCachePlatformGateway(
      channel: channel,
      scanEvents: scanEvents,
      isAndroid: () => true,
    );
    final service = StorageUsageService(
      fileCacheGateway: gateway,
      cacheBytes: () async => 500,
      libraryTracks: () => [
        track('/audio/a.mp3', 100),
        track('/audio/./a.mp3', 100),
        track('https://example.com/remote.mp3', 200),
        track('/audio/invalid.mp3', -1),
      ],
    );

    final snapshot = await service.load();

    expect(snapshot.isAvailable, isTrue);
    expect(snapshot.totalBytes, 1000);
    expect(snapshot.availableBytes, 400);
    expect(snapshot.audioLibraryBytes, 100);
    expect(snapshot.applicationCacheBytes, 500);
    expect(snapshot.otherUsedBytes, 0);
    expect(
      snapshot.audioLibraryBytes +
          snapshot.applicationCacheBytes +
          snapshot.otherUsedBytes +
          snapshot.availableBytes,
      snapshot.totalBytes,
    );
  });

  test('counts only documents and files on the reported volume', () async {
    const primaryDocuments =
        'content://com.android.externalstorage.documents/tree/primary%3A';
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'ok': true,
        'value': {
          'totalBytes': 1000,
          'availableBytes': 400,
          'storageRoots': ['/storage/emulated/0', '/sdcard', primaryDocuments],
        },
      },
    );
    final service = StorageUsageService(
      fileCacheGateway: FileCachePlatformGateway(
        channel: channel,
        isAndroid: () => true,
      ),
      cacheBytes: () async => 100,
      libraryTracks: () => [
        track('/storage/emulated/0/Music/a.mp3', 50),
        track('/sdcard/Music/b.mp3', 50),
        track('$primaryDocuments/document/primary%3AMusic%2Fc.mp3', 50),
        track('$primaryDocuments::Music/d.mp3', 50),
        track(
          'content://com.android.externalstorage.documents/tree/1234-ABCD%3AMusic/document/1234-ABCD%3AMusic%2Fa.mp3',
          800,
        ),
        track('/storage/1234-ABCD/Music/a.mp3', 800),
        track('/storage/emulated/01/Music/a.mp3', 800),
        track('content://cloud.documents/document/primary%3AMusic', 800),
        track('https://example.com/a.mp3', 800),
      ],
    );

    final snapshot = await service.load();

    expect(snapshot.audioLibraryBytes, 200);
    expect(snapshot.applicationCacheBytes, 100);
    expect(snapshot.otherUsedBytes, 300);
  });

  test('unknown volume roots preserve cache and other used space', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'ok': true,
        'value': {'totalBytes': 1000, 'availableBytes': 400},
      },
    );
    final service = StorageUsageService(
      fileCacheGateway: FileCachePlatformGateway(
        channel: channel,
        isAndroid: () => true,
      ),
      cacheBytes: () async => 100,
      libraryTracks: () => [track('/unknown/a.mp3', 800)],
    );

    final snapshot = await service.load();

    expect(snapshot.audioLibraryBytes, 0);
    expect(snapshot.applicationCacheBytes, 100);
    expect(snapshot.otherUsedBytes, 500);
  });

  test(
    'returns unavailable when the platform cannot provide storage stats',
    () async {
      final gateway = FileCachePlatformGateway(
        channel: channel,
        scanEvents: scanEvents,
        isAndroid: () => false,
      );
      final service = StorageUsageService(
        fileCacheGateway: gateway,
        libraryTracks: () => const <MusicTrack>[],
      );

      final snapshot = await service.load();

      expect(snapshot.isAvailable, isFalse);
    },
  );

  test('uses shared cache accounting without native double counting', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object?>{
        'ok': true,
        'value': <String, Object?>{'totalBytes': 1000, 'availableBytes': 500},
      };
    });
    final service = StorageUsageService(
      fileCacheGateway: FileCachePlatformGateway(
        channel: channel,
        scanEvents: scanEvents,
        isAndroid: () => true,
      ),
      libraryTracks: () => const <MusicTrack>[],
      cacheBytes: () async => 125,
    );

    final snapshot = await service.load();

    expect(snapshot.applicationCacheBytes, 125);
    expect(snapshot.otherUsedBytes, 375);
  });

  test('offloads large track lists to background isolate accurately', () async {
    const primaryDocuments =
        'content://com.android.externalstorage.documents/tree/primary%3A';
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'ok': true,
        'value': {
          'totalBytes': 1000000,
          'availableBytes': 200000,
          'storageRoots': ['/audio', primaryDocuments],
        },
      },
    );
    final tracks = <MusicTrack>[
      for (var i = 0; i < 600; i++) track('/audio/track_$i.mp3', 100),
      // Duplicate equivalent path must not be double-counted.
      track('/audio/./track_0.mp3', 100),
      // SAF document on primary volume counts.
      track('$primaryDocuments/document/primary%3AMusic%2Fbonus.mp3', 250),
      // Out-of-volume and remote tracks must be ignored.
      track('/other/outside.mp3', 5000),
      track('https://example.com/remote.mp3', 5000),
      track('/audio/no_size.mp3', null),
    ];
    final service = StorageUsageService(
      fileCacheGateway: FileCachePlatformGateway(
        channel: channel,
        scanEvents: scanEvents,
        isAndroid: () => true,
      ),
      libraryTracks: () => tracks,
      cacheBytes: () async => 500,
    );

    final snapshot = await service.load();

    expect(snapshot.isAvailable, isTrue);
    expect(snapshot.audioLibraryBytes, 600 * 100 + 250);
    expect(snapshot.applicationCacheBytes, 500);
    expect(snapshot.otherUsedBytes, 800000 - (600 * 100 + 250) - 500);
  });
}

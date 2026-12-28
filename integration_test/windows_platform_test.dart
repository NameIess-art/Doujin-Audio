import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:doujin_audio/core/persistence/sqlite_database.dart';
import 'package:doujin_audio/core/platform/update_platform_service.dart';
import 'package:doujin_audio/core/platform/app_lifecycle_platform_service.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/platform/subtitle_overlay_platform_service.dart';
import 'package:doujin_audio/core/platform/windows_desktop_service.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/platform/windows_media_tools.dart';
import 'package:doujin_audio/features/player/application/windows_playback_bridge.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';

import 'windows_video_playback_test.dart';
import 'windows_end_session_test.dart';
import 'windows_chapter_playback_test.dart';

class _RecordingNativePlayer extends NativePlayer {
  _RecordingNativePlayer() : super(configuration: const PlayerConfiguration());

  final queueLoadCommands = <String>[];

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) {
    final name = command.first;
    if (name == 'loadfile' || name == 'loadlist') queueLoadCommands.add(name);
    return super.command(command, waitForInitialization: waitForInitialization);
  }
}

Future<({Offset origin, Size clientSize})> _readCaptionlessWindow({
  bool checkActivation = false,
  bool checkResize = false,
  int? cornerRadius,
  bool crossDisplay = false,
}) async {
  final result = await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    "\$testProcessId = $pid\n"
        "\$cornerRadius = ${cornerRadius ?? 0}\n"
        "\$crossDisplay = ${crossDisplay ? r'$true' : r'$false'}\n"
        "\$checkResize = ${checkResize ? r'$true' : r'$false'}\n"
        "\$checkActivation = ${checkActivation ? r'$true' : r'$false'}\n"
        r'''
$ErrorActionPreference = 'Stop'
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class CaptionTest {
  [StructLayout(LayoutKind.Sequential)]
  public struct Rect { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)]
  public struct Point { public int X, Y; }
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr window);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Point pt);
  [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
  [DllImport("user32.dll")] public static extern int GetWindowRgn(IntPtr window, IntPtr region);
  [DllImport("gdi32.dll")] public static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
  [DllImport("gdi32.dll")] public static extern bool PtInRegion(IntPtr region, int x, int y);
  [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int w, int h, uint flags);
  [DllImport("user32.dll")] public static extern int GetWindowLongW(IntPtr window, int index);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr window, StringBuilder name, int size);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr window, out Rect rect);
  [DllImport("user32.dll", EntryPoint="SendMessageW")] public static extern IntPtr SendSizing(IntPtr window, uint message, IntPtr wp, ref Rect lp);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr window, uint command);
  [DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wp, IntPtr lp);
}
'@
if ([CaptionTest]::SetThreadDpiAwarenessContext([IntPtr](-4)) -eq [IntPtr]::Zero) {
  throw 'Could not measure window bounds in physical pixels'
}
$window = (Get-Process -Id $testProcessId).MainWindowHandle
if ($window -eq [IntPtr]::Zero) { throw 'Test window missing' }
$name = New-Object System.Text.StringBuilder 256
[void][CaptionTest]::GetClassNameW($window, $name, $name.Capacity)
if (-not $name.ToString().StartsWith('DOUJIN_AUDIO_WIN32_WINDOW')) {
  throw "Unexpected window class: $name"
}
$style = [CaptionTest]::GetWindowLongW($window, -16)
if ($style -eq 0) { throw 'Could not read the test window style' }
if (($style -band 0x02000000) -eq 0) {
  throw 'The parent window can draw over the Flutter child'
}
if ($checkActivation) {
  $inactive = [CaptionTest]::SendMessageW($window, 0x86, [IntPtr]::Zero, [IntPtr]::Zero)
  if ($inactive -eq [IntPtr]::Zero) { throw 'Non-client deactivation was rejected' }
  [void][CaptionTest]::SendMessageW($window, 0x86, [IntPtr]1, [IntPtr]::Zero)
}
if ($crossDisplay) {
  Add-Type -AssemblyName System.Windows.Forms
  $source = [System.Windows.Forms.Screen]::FromHandle($window)
  $target = [System.Windows.Forms.Screen]::AllScreens |
    Where-Object { $_.DeviceName -ne $source.DeviceName } | Select-Object -First 1
  if ($target) {
    $work = $target.WorkingArea
    [void][CaptionTest]::SendMessageW($window, 0x231, [IntPtr]::Zero, [IntPtr]::Zero)
    try {
      if (-not [CaptionTest]::SetWindowPos($window, [IntPtr]::Zero, ($work.Left + 24), ($work.Top + 24), 0, 0, 0x15)) {
        throw 'Moving the test player to the second monitor failed'
      }
    } finally {
      [void][CaptionTest]::SendMessageW($window, 0x232, [IntPtr]::Zero, [IntPtr]::Zero)
    }
    [void][CaptionTest]::SendMessageW($window, 0, [IntPtr]::Zero, [IntPtr]::Zero)
    if ([System.Windows.Forms.Screen]::FromHandle($window).DeviceName -ne $target.DeviceName) {
      throw 'Floating player returned to its original monitor'
    }
    [Console]::Error.WriteLine("Floating player crossed $($source.DeviceName) to $($target.DeviceName)")
  }
}
$rect = New-Object CaptionTest+Rect
if (-not [CaptionTest]::GetWindowRect($window, [ref]$rect)) {
  throw 'Could not read the test window bounds'
}
$client = New-Object CaptionTest+Rect
if (-not [CaptionTest]::GetClientRect($window, [ref]$client)) {
  throw 'Could not read the test client area'
}
if ([CaptionTest]::IsZoomed($window)) {
  Add-Type -AssemblyName System.Windows.Forms
  $work = [System.Windows.Forms.Screen]::FromHandle($window).WorkingArea
  $origin = New-Object CaptionTest+Point
  if (-not [CaptionTest]::ClientToScreen($window, [ref]$origin)) {
    throw 'Could not locate the maximized client area'
  }
  # An auto-hidden taskbar may reserve one physical pixel on its edge.
  $insets = @(($origin.X - $work.Left), ($origin.Y - $work.Top),
              ($work.Right - $origin.X - $client.Right),
              ($work.Bottom - $origin.Y - $client.Bottom))
  foreach ($inset in $insets) {
    if ($inset -lt 0 -or $inset -gt 1) {
      throw "Maximized client missed the monitor work area (L T R B: $insets)"
    }
  }
} elseif (($rect.Right - $rect.Left) -ne $client.Right -or
    ($rect.Bottom - $rect.Top) -ne $client.Bottom) {
  throw "Native frame occupies part of the window ($($client.Right)x$($client.Bottom) client)"
}
if ($checkResize) {
  $child = [CaptionTest]::GetWindow($window, 5)
  $surface = New-Object CaptionTest+Rect
  [void][CaptionTest]::SendMessageW($window, 0x231, 0, 0)
  try {
    foreach ($delta in @(1, 17, 4, 0)) {
      $next = $rect
      $next.Left -= $delta
      $next.Top -= $delta
      [void][CaptionTest]::SendSizing($window, 0x214, 4, [ref]$next)
      if (-not [CaptionTest]::SetWindowPos($window, 0, $next.Left, $next.Top,
          ($next.Right - $next.Left), ($next.Bottom - $next.Top), 0x14)) {
        throw 'Resizing the runner failed'
      }
      if (-not [CaptionTest]::GetWindowRect($child, [ref]$surface) -or
          -not $surface.Equals($next)) { throw 'Flutter surface missed the new window bounds' }
    }
  } finally {
    [void][CaptionTest]::SendMessageW($window, 0x232, 0, 0)
  }
}
if ($cornerRadius) {
  $region = [CaptionTest]::CreateRectRgn(0,0,0,0)
  try {
    if ([CaptionTest]::GetWindowRgn($window, $region) -le 1) { throw 'Missing player region' }
    $radius = [int]($cornerRadius * [CaptionTest]::GetDpiForWindow($window) / 96)
    $inset = [int]($radius * 0.18)
    foreach ($x in @($inset, ($client.Right - 1 - $inset))) {
      foreach ($y in @($inset, ($client.Bottom - 1 - $inset))) {
        if ([CaptionTest]::PtInRegion($region, $x, $y)) { throw 'Rectangular corner outside capsule' }
      }
      if (-not [CaptionTest]::PtInRegion($region, $x, $radius)) { throw 'Player edge clipped' }
    }
  } finally {
    [void][CaptionTest]::DeleteObject($region)
  }
}
'{0},{1},{2},{3}' -f $rect.Left, $rect.Top, $client.Right, $client.Bottom
''',
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  if (crossDisplay && result.stderr.toString().isNotEmpty) {
    debugPrint(result.stderr.toString().trim());
  }
  final bounds = (result.stdout as String)
      .trim()
      .split(',')
      .map(double.parse)
      .toList();
  return (
    origin: Offset(bounds[0], bounds[1]),
    clientSize: Size(bounds[2], bounds[3]),
  );
}

Future<bool> _subtitlePassesClicks() async {
  final result = await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    "\$ownerId = $pid\n"
        r'''
$ErrorActionPreference = 'Stop'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class SubtitleTest {
  [DllImport("user32.dll", CharSet=CharSet.Unicode)]
  public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string windowClass, string title);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint owner);
  [DllImport("user32.dll")] public static extern int GetWindowLongW(IntPtr hwnd, int index);
}
'@
$hwnd = [IntPtr]::Zero
do {
  $hwnd = [SubtitleTest]::FindWindowEx([IntPtr]::Zero, $hwnd, 'DoujinAudioSubtitle', 'Doujin Audio subtitles')
  if ($hwnd -eq [IntPtr]::Zero) { throw 'Subtitle window missing' }
  [uint32]$owner = 0
  [void][SubtitleTest]::GetWindowThreadProcessId($hwnd, [ref]$owner)
} until ($owner -eq $ownerId)
[SubtitleTest]::GetWindowLongW($hwnd, -20) -band 0x20
''',
  ]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return int.parse(result.stdout.toString().trim()) != 0;
}

Future<int> _queryMaximizeButtonHitTest() async {
  final result = await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    "\$testProcessId = $pid\n"
        r'''
$ErrorActionPreference = 'Stop'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class HitTestHelper {
  [StructLayout(LayoutKind.Sequential)]
  public struct Rect { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)]
  public struct Point { public int X, Y; }
  [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr window, out Rect rect);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Point pt);
  [DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wp, IntPtr lp);
}
'@
[void][HitTestHelper]::SetThreadDpiAwarenessContext([IntPtr](-4))
$window = (Get-Process -Id $testProcessId).MainWindowHandle
if ($window -eq [IntPtr]::Zero) { throw 'Test window missing' }
$dpi = [HitTestHelper]::GetDpiForWindow($window)
$client = New-Object HitTestHelper+Rect
if (-not [HitTestHelper]::GetClientRect($window, [ref]$client)) { throw 'GetClientRect failed' }
$pt = New-Object HitTestHelper+Point
$pt.X = $client.Right - [int][Math]::Round(69 * $dpi / 96.0)
# This point is inside the usual resize border but below the caption's thin one.
$pt.Y = [int][Math]::Round(6 * $dpi / 96.0)
if (-not [HitTestHelper]::ClientToScreen($window, [ref]$pt)) { throw 'ClientToScreen failed' }
$lp = [IntPtr]((($pt.Y -band 0xFFFF) -shl 16) -bor ($pt.X -band 0xFFFF))
$hit = [HitTestHelper]::SendMessageW($window, 0x0084, [IntPtr]::Zero, $lp)
$hit.ToInt32()
''',
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return int.parse((result.stdout as String).trim());
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows caption command maximizes and restores the window', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
    final desktop = WindowsDesktopService.instance;
    await desktop.attach((_) async {});
    await tester.pumpAndSettle();
    final initial = desktop.maximized.value;

    Future<void> toggleMaximized() async {
      final changed = Completer<void>();
      final before = desktop.maximized.value;
      void onChange() {
        if (desktop.maximized.value != before && !changed.isCompleted) {
          changed.complete();
        }
      }

      desktop.maximized.addListener(onChange);
      try {
        await desktop.runWindowCommand(WindowsWindowCommand.toggleMaximized);
        await changed.future.timeout(const Duration(seconds: 5));
      } finally {
        desktop.maximized.removeListener(onChange);
      }
    }

    try {
      if (initial) await toggleMaximized();
      final events = <bool>[];
      void onResize() => events.add(desktop.windowResizing.value);
      desktop.windowResizing.addListener(onResize);
      try {
        await tester.runAsync(
          () => _readCaptionlessWindow(checkActivation: true, checkResize: true),
        );
        await tester.pumpAndSettle();
        expect(events, [true, false]);
      } finally {
        desktop.windowResizing.removeListener(onResize);
      }
      await desktop.setCaptionVisible(true);
      expect(await tester.runAsync(_queryMaximizeButtonHitTest), 9);
      await desktop.setCaptionVisible(false);
      expect(await tester.runAsync(_queryMaximizeButtonHitTest), isNot(9));
      await toggleMaximized();
      expect(desktop.maximized.value, isTrue);
      await tester.runAsync(_readCaptionlessWindow);
      await desktop.setFullscreen(true);
      try {
        await tester.runAsync(_readCaptionlessWindow);
      } finally {
        await desktop.setFullscreen(false);
      }
      await tester.pumpAndSettle();
      await tester.runAsync(_readCaptionlessWindow);
    } finally {
      if (desktop.maximized.value != initial) await toggleMaximized();
    }
    expect(desktop.maximized.value, initial);
    await tester.runAsync(_readCaptionlessWindow);
  });

  testWidgets('Windows floating player resizes and restores its client area', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final desktop = WindowsDesktopService.instance;
    await desktop.attach((_) async {});
    await tester.pumpAndSettle();
    final view = tester.view;
    Size logicalSize() => view.physicalSize / view.devicePixelRatio;
    final initiallyMaximized = desktop.maximized.value;

    Future<void> setMaximized(bool maximized) async {
      if (desktop.maximized.value == maximized) return;
      await desktop.runWindowCommand(WindowsWindowCommand.toggleMaximized);
      for (var attempt = 0; attempt < 60; attempt++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (desktop.maximized.value == maximized) break;
      }
      expect(desktop.maximized.value, maximized);
    }

    Future<void> waitForSize(Size target) async {
      for (var attempt = 0; attempt < 60; attempt++) {
        await tester.pump(const Duration(milliseconds: 16));
        final current = logicalSize();
        if ((current.width - target.width).abs() < 2 &&
            (current.height - target.height).abs() < 2) {
          return;
        }
      }
      expect(logicalSize(), target);
    }

    try {
      const channel = MethodChannel(WindowsDesktopChannel.name);
      final invalidGeometry = throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'invalid_argument',
        ),
      );
      await expectLater(
        channel.invokeMethod<void>('setFloatingPlayer', {'enabled': true}),
        invalidGeometry,
      );
      for (final maximized in [initiallyMaximized, !initiallyMaximized]) {
        await setMaximized(maximized);
        await tester.pumpAndSettle();
        final original = logicalSize();
        await desktop.setFloatingPlayer(true);
        expect(desktop.floatingPlayer.value, isTrue);
        await waitForSize(const Size(320, 184));
        for (final height in [55, 321]) {
          await expectLater(
            desktop.setFloatingPlayerHeight(height),
            invalidGeometry,
          );
        }
        final idle = (await tester.runAsync(
          () => _readCaptionlessWindow(cornerRadius: 28),
        ))!;
        expect(idle.clientSize.height / view.devicePixelRatio, closeTo(56, 1));
        await desktop.setFloatingPlayerHeight(104);
        final halfway = (await tester.runAsync(_readCaptionlessWindow))!;
        expect(halfway.origin, idle.origin);
        expect(
          halfway.clientSize.height / view.devicePixelRatio,
          closeTo(104, 1),
        );
        await desktop.setFloatingPlayerHeight(184);
        final expanded = (await tester.runAsync(
          () => _readCaptionlessWindow(checkActivation: true, cornerRadius: 22),
        ))!;
        final surfaceSize = view.physicalSize;
        expect(expanded.clientSize, surfaceSize);
        await desktop.setFloatingPlayerHeight(56);
        final collapsed = (await tester.runAsync(_readCaptionlessWindow))!;
        await tester.pumpAndSettle();
        expect(collapsed.origin, expanded.origin);
        expect(collapsed.clientSize.width, expanded.clientSize.width);
        expect(
          collapsed.clientSize.height / view.devicePixelRatio,
          closeTo(56, 1),
        );
        expect(view.physicalSize, surfaceSize);
        await desktop.setFloatingPlayerHeight(184);
        expect(await tester.runAsync(_readCaptionlessWindow), expanded);
        await tester.pumpAndSettle();
        expect(view.physicalSize, surfaceSize);
        if (maximized == initiallyMaximized) {
          await tester.runAsync(
            () => _readCaptionlessWindow(crossDisplay: true, cornerRadius: 22),
          );
          await waitForSize(const Size(320, 184));
          await desktop.setFloatingPlayerHeight(56);
          await tester.runAsync(() => _readCaptionlessWindow(cornerRadius: 28));
          // Normal second-instance activation restores the main window from
          // floating player mode with its original size and maximized state.
          final activate = await tester.runAsync(
            () => Process.run(Platform.resolvedExecutable, const []),
          );
          expect(activate?.exitCode, 0);
          for (var attempt = 0; attempt < 60; attempt++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (!desktop.floatingPlayer.value) break;
          }
          expect(desktop.floatingPlayer.value, isFalse);
        } else {
          await desktop.setFloatingPlayer(false);
        }
        await waitForSize(original);
        await tester.pumpAndSettle();
        expect(desktop.floatingPlayer.value, isFalse);
        expect(desktop.maximized.value, maximized);
        expect(
          (await tester.runAsync(_readCaptionlessWindow))?.clientSize,
          view.physicalSize,
        );
      }
    } finally {
      if (desktop.floatingPlayer.value) await desktop.setFloatingPlayer(false);
      await setMaximized(initiallyMaximized);
    }
  });

  testWidgets('Windows validates sessions after the focused notification', (
    tester,
  ) async {
    const channel = MethodChannel(NotificationsChannel.name);
    const session = {
      'id': 'focused',
      'playing': false,
      'title': 'Focused session',
      'hasNext': false,
      'hasPrevious': false,
    };
    Future<Map<String, Object?>?> sync(List<Object?> items) =>
        channel.invokeMapMethod<String, Object?>(
          NotificationsMethod.syncUnifiedPlaybackNotifications,
          {'mainSessionId': 'focused', 'items': items},
        );
    try {
      final result = await sync([
        session,
        {...session, 'id': 'other', 'playing': true},
      ]);
      expect(result?['ok'], isTrue);
      for (final invalid in [
        null,
        {'id': 'other'},
        {'playing': 1},
      ]) {
        final failure = await sync([session, invalid]);
        expect(failure?['ok'], isFalse);
        expect(failure?['errorCode'], 'invalid_argument');
      }
      expect((await sync([]))?['ok'], isTrue);
    } finally {
      await channel.invokeMethod<Object?>(
        NotificationsMethod.clearUnifiedPlaybackNotifications,
      );
    }
  });

  testWidgets(
    'Windows native channels and real multi-session playback',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.runAsync(() async {
        final version = await UpdatePlatformService().getAppVersion();
        expect(version.isOk, true, reason: version.errorOrNull);
        expect(version.valueOrNull!.platform, 'windows');
        expect(version.valueOrNull!.versionName, isNot(contains('+')));
        final storage = await FileCachePlatformGateway.instance
            .readStorageUsage();
        expect(storage, isNotNull);
        final drives = {
          Directory.current.absolute.path.substring(0, 3).toUpperCase(),
          Directory.systemTemp.absolute.path.substring(0, 3).toUpperCase(),
        };
        final gateway = FileCachePlatformGateway.instance;
        final libraryUsage = await gateway.readLibraryStorageUsage([
          for (final drive in drives) ...[
            '${drive}Music/中文作品.mp3',
            '${drive.toLowerCase()}Other/track.wav',
          ],
        ]);
        expect(libraryUsage?.storageRoots, unorderedEquals(drives));
        var expectedTotal = 0;
        for (final drive in drives) {
          final volume = await gateway.readLibraryStorageUsage(['${drive}audio.mp3']);
          expect(volume!.totalBytes, greaterThan(0));
          expectedTotal += volume.totalBytes;
        }
        expect(libraryUsage!.totalBytes, expectedTotal);
        expect(libraryUsage.availableBytes, inInclusiveRange(0, expectedTotal));
        const network = MethodChannel('doujin_audio/network');
        for (final url in [null, '', 'file:///C:/audio.wav', 'https:///']) {
          final invalid = await network.invokeMapMethod<String, Object?>(
            'resolveSystemProxy',
            {'url': url},
          );
          expect(invalid?['ok'], isFalse);
          expect(invalid?['errorCode'], 'invalid_argument');
        }
        final systemProxies = await Future.wait(
          List.generate(
            12,
            (index) => network.invokeMapMethod<String, Object?>(
              'resolveSystemProxy',
              {'url': 'https://example.com/proxy-check/$index'},
            ),
          ),
        );
        for (final proxy in systemProxies) {
          expect(proxy?['ok'], isTrue);
          expect(proxy?['value'], isA<String>());
        }
        final database = SqliteDatabase.inMemory();
        try {
          await database.execute('CREATE TABLE smoke (name TEXT NOT NULL)');
          await database.insert('smoke', {'name': '音声 Windows'});
          expect((await database.query('smoke')).single['name'], '音声 Windows');
        } finally {
          await database.close();
        }
        final overlay = SubtitleOverlayPlatformService();
        expect(await overlay.canDrawOverlays(), true);
        await overlay.updateStyle({
          'fontSize': 24.0,
          'textColor': '#ffffff',
          'backgroundOpacity': 0.0,
        });
        await overlay.updateSubtitle([(text: 'Windows subtitle smoke test', source: null)]);
        expect(await overlay.startOverlay(), isTrue);
        await overlay.updateSubtitle([
          (
            text: List.filled(30, 'Windows wrapping').join(' '),
            source: List.filled(25, 'Long audio title').join(' '),
          ),
          (text: 'Second caption', source: 'Audio B'),
        ]);
        await overlay.updateStyle({'fontSize': 36.0, 'borderDepth': 0.5});
        const overlayChannel = MethodChannel('doujin_audio/subtitle_overlay');
        final invalidSubtitleReply =
            await overlayChannel.invokeMapMethod<String, Object?>(
              'updateSubtitle',
              {
                'entries': [
                  {'text': 'Cue', 'source': 2},
                ],
              },
            );
        expect(invalidSubtitleReply?['ok'], isFalse);
        expect(invalidSubtitleReply?['errorCode'], 'invalid_argument');
        for (final key in ['fontSize', 'borderDepth', 'backgroundOpacity']) {
          for (final value in [double.nan, double.infinity]) {
            final invalidStyleReply =
                await overlayChannel.invokeMapMethod<String, Object?>(
                  'updateStyle',
                  {key: value},
                );
            expect(invalidStyleReply?['ok'], isFalse);
            expect(invalidStyleReply?['errorCode'], 'invalid_argument');
          }
        }
        await overlay.updateSubtitle([(text: '', source: null)]);
        expect(await _subtitlePassesClicks(), isTrue);
        await overlay.updateSubtitle([(text: '', source: 'Audio B')]);
        expect(await _subtitlePassesClicks(), isFalse);
        await overlay.updateSubtitle([(text: 'Short subtitle', source: null)]);
        await overlay.stopOverlay();
        await WindowsDesktopService.instance.setFullscreen(true);
        await WindowsDesktopService.instance.setFullscreen(false);
        expect(
          await AppLifecyclePlatformService().syncAppTheme(
            preset: 'rose',
            themeMode: 'system',
          ),
          isTrue,
        );
        expect(
          await AppLifecyclePlatformService().syncTrayMenu(
            open: '開く',
            toggle: '再生 / 一時停止',
            play: '再生',
            pause: '一時停止',
            previous: '前の曲',
            next: '次の曲',
            exit: '終了',
          ),
          isTrue,
        );
        const desktop = MethodChannel('doujin_audio/windows_desktop');
        final output = await desktop.invokeMapMethod<String, Object?>(
          'headphoneOutput',
        );
        expect(output, containsPair('ok', true));
        expect(output?['value'], isA<String>());
        final hotkeys = await desktop.invokeMapMethod<String, bool>(
          'getHotkeyStatus',
        );
        expect(
          hotkeys?.keys,
          unorderedEquals(['toggle', 'previous', 'next', 'showWindow']),
        );
        expect(hotkeys?.values, everyElement(isA<bool>()));
        final resumed = Completer<void>();
        await WindowsDesktopService.instance.attach((action) async {
          if (action == 'resume' && !resumed.isCompleted) resumed.complete();
        });
        final secondInstance = await Process.run(Platform.resolvedExecutable, [
          '--background',
        ]);
        expect(secondInstance.exitCode, 0);
        await resumed.future.timeout(const Duration(seconds: 5));
        const power = MethodChannel('doujin_audio/power');
        final timer = <String, Object?>{
          'timerMode': 0,
          'timerDurationMs': 3600000,
          'timerWaitingForPlayback': false,
          'timerEndsAtWallClockMs': DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
          'autoResumeEnabled': false,
          'autoResumeHour': 0,
          'autoResumeMinute': 0,
          'autoResumeAtMs': null,
          'pausedSessionIds': <String>[],
          'generation': 1,
        };
        try {
          final result = await power.invokeMapMethod<String, Object?>(
            'syncPlaybackTimerAlarms',
            timer,
          );
          expect(result?['ok'], true);
          const taskPrefix = kDebugMode
              ? 'DoujinAudio-Timer-Debug-'
              : 'DoujinAudio-Timer-';
          final scheduled = await Process.run('powershell.exe', [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value; '
                "\$task = Get-ScheduledTask -TaskPath '\\' -TaskName ('$taskPrefix' + \$sid) -ErrorAction Stop; "
                r'[pscustomobject]@{ triggers = @($task.Triggers | ForEach-Object { $_.CimClass.CimClassName }); '
                r'startWhenAvailable = $task.Settings.StartWhenAvailable; wakeToRun = $task.Settings.WakeToRun } '
                r'| ConvertTo-Json -Compress',
          ]);
          expect(scheduled.exitCode, 0, reason: scheduled.stderr.toString());
          final schedule =
              jsonDecode(scheduled.stdout as String) as Map<String, dynamic>;
          expect(schedule['triggers'], ['MSFT_TaskTimeTrigger']);
          expect(schedule['startWhenAvailable'], isFalse);
          expect(schedule['wakeToRun'], isTrue);
          final invalidTimers = <Map<String, Object?>>[
            for (final key in [
              'timerEndsAtWallClockMs',
              'autoResumeAtMs',
              'timerMode',
              'timerDurationMs',
              'pausedSessionIds',
            ])
              {...timer}..remove(key),
            {...timer, 'timerEndsAtWallClockMs': -1},
            {...timer, 'timerEndsAtWallClockMs': 9223372036854775807},
            {...timer, 'autoResumeAtMs': -1},
            {...timer, 'timerMode': 2},
            {...timer, 'timerDurationMs': 0},
            {...timer, 'generation': -1},
            {...timer, 'generation': 2147483648},
            {...timer, 'autoResumeHour': 24},
            {...timer, 'autoResumeMinute': 60},
            {
              ...timer,
              'pausedSessionIds': ['duplicate', ' duplicate '],
            },
          ];
          for (final payload in invalidTimers) {
            final invalidReply = await power.invokeMapMethod<String, Object?>(
              'syncPlaybackTimerAlarms',
              payload,
            );
            expect(invalidReply?['ok'], isFalse);
            expect(invalidReply?['errorCode'], 'invalid_argument');
          }
        } finally {
          timer['timerMode'] = null;
          timer['timerEndsAtWallClockMs'] = null;
          final result = await power.invokeMapMethod<String, Object?>(
            'syncPlaybackTimerAlarms',
            timer,
          );
          expect(result?['ok'], true);
        }
        // Wrong field types use the same error code as missing fields.
        final wrongTypeReply = await power.invokeMapMethod<String, Object?>(
          'syncPlaybackTimerAlarms',
          {...timer, 'timerEndsAtWallClockMs': 'invalid'},
        );
        expect(wrongTypeReply?['ok'], isFalse);
        expect(wrongTypeReply?['errorCode'], 'invalid_argument');
        MediaKit.ensureInitialized();
        final directory = await Directory.systemTemp.createTemp(
          'doujin_windows_playback_',
        );
        const fileCache = MethodChannel('doujin_audio/file_cache');
        for (final path in [
          null,
          '',
          'relative.wav',
          '${directory.path}\u0000',
        ]) {
          final invalidFolderReply =
              await fileCache.invokeMapMethod<String, Object?>(
                'openContainingFolder',
                {'path': ?path},
              );
          expect(invalidFolderReply?['ok'], isFalse);
          expect(invalidFolderReply?['errorCode'], 'invalid_argument');
        }
        // Missing absolute targets are rejected by the filesystem worker. Each
        // concurrent request must reply exactly once and preserve its error code.
        await Future.wait([
          for (var index = 0; index < 8; index++)
            fileCache
                .invokeMapMethod<String, Object?>('openContainingFolder', {
                  'path': '${directory.path}/missing-$index.wav',
                })
                .then((reply) {
                  expect(reply?['ok'], isFalse);
                  expect(reply?['errorCode'], 'invalid_argument');
                  expect(reply?['error'], isA<String>());
                  expect((reply?['error'] as String).isNotEmpty, isTrue);
                  expect(reply?.containsKey('details'), isTrue);
                }),
          desktop.invokeMapMethod<String, bool>('getHotkeyStatus').then((
            value,
          ) {
            expect(value?.keys, contains('toggle'));
          }),
        ]).timeout(const Duration(seconds: 5));
        final track = File('${directory.path}/音声 test.wav');
        const rate = 48000, seconds = 10;
        final bytes = ByteData(44 + rate * seconds * 2);
        void text(int offset, String value) {
          for (var i = 0; i < value.length; i++) {
            bytes.setUint8(offset + i, value.codeUnitAt(i));
          }
        }

        text(0, 'RIFF');
        bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
        text(8, 'WAVEfmt ');
        bytes.setUint32(16, 16, Endian.little);
        bytes.setUint16(20, 1, Endian.little);
        bytes.setUint16(22, 1, Endian.little);
        bytes.setUint32(24, rate, Endian.little);
        bytes.setUint32(28, rate * 2, Endian.little);
        bytes.setUint16(32, 2, Endian.little);
        bytes.setUint16(34, 16, Endian.little);
        text(36, 'data');
        bytes.setUint32(40, rate * seconds * 2, Endian.little);
        for (var sample = 0; sample < rate * seconds; sample++) {
          bytes.setInt16(
            44 + sample * 2,
            sample < rate * 3
                ? 0
                : (math.sin(sample * 2 * math.pi * 440 / rate) * 1000).round(),
            Endian.little,
          );
        }
        await track.writeAsBytes(bytes.buffer.asUint8List());
        final video = File('${directory.path}/视频 test.mp4');
        final conversion = await WindowsMediaTools.instance.start('ffmpeg', [
          '-nostdin',
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=black:s=320x180:r=24',
          '-i',
          track.path,
          '-t',
          '2',
          '-c:v',
          'mpeg4',
          '-c:a',
          'aac',
          video.path,
        ]);
        final conversionOutput = Future.wait([
          conversion.stdout.drain<void>(),
          conversion.stderr.drain<void>(),
        ]);
        expect(await conversion.exitCode, 0);
        await conversionOutput;
        final frame = await WindowsMediaTools.instance.extractImage(
          video.path,
          videoFrame: true,
        );
        expect(frame, isNotNull);
        expect(await File(frame!).length(), greaterThan(0));
        await File(frame).delete();
        expect(
          await WindowsMediaTools.instance.readDuration(track.path),
          const Duration(seconds: 10),
        );
        final players = <Player>[];
        final bridge = WindowsPlaybackBridge(
          idleReleaseDelay: Duration.zero,
          createPlayer: () {
            final native = _RecordingNativePlayer();
            final player = Player(platformPlayer: native);
            players.add(player);
            unawaited(native.setProperty('mute', 'yes'));
            if (const bool.fromEnvironment('WINDOWS_TEST_NULL_AUDIO')) {
              unawaited(native.setProperty('ao', 'null'));
            }
            return player;
          },
        )..startListening();
        var idleStructureEvents = 0, idleProgressEvents = 0;
        final structureSub = bridge.snapshots.listen((snapshot) {
          if (snapshot.sessionId.startsWith('idle-')) idleStructureEvents++;
        });
        final progressSub = bridge.progressUpdates.listen((progress) {
          if (progress.sessionId.startsWith('idle-')) idleProgressEvents++;
        });
        try {
          for (var i = 0; i < 50; i++) {
            final result = await bridge.prepareSession(
              sessionId: 'idle-$i',
              uri: track.uri,
              title: 'Idle $i',
              startPosition: const Duration(seconds: 2),
            );
            expect(result.isOk, true, reason: result.errorOrNull);
          }
          await Future<void>.delayed(Duration.zero);
          final registeredEvents = idleStructureEvents;
          final observation = Stopwatch()..start();
          while (observation.elapsed < const Duration(seconds: 60)) {
            await Future<void>.delayed(const Duration(seconds: 1));
            expect(players, isEmpty);
            expect(idleStructureEvents, registeredEvents);
            expect(idleProgressEvents, 0);
          }
          expect(players, isEmpty);
          expect(idleStructureEvents, registeredEvents);
          expect(idleProgressEvents, 0);
          final idleReport = <String, Object>{
            'sessionCount': 50,
            'observationMs': observation.elapsedMilliseconds,
            'playersCreated': players.length,
            'structuralEvents': idleStructureEvents - registeredEvents,
            'progressEvents': idleProgressEvents,
          };
          binding.reportData = {'windowsIdlePlayback': idleReport};
          debugPrint('WINDOWS_IDLE_PLAYBACK ${jsonEncode(idleReport)}');
          for (final id in ['one', 'two']) {
            final result = await bridge.prepareSession(
              sessionId: id,
              uri: track.uri,
              path: track.path,
              title: id,
              volume: id == 'one' ? 2.7 : 0,
              autoPlay: true,
              startPosition: const Duration(seconds: 1),
              audioEffects: NativeAudioEffects(
                channelSwapEnabled: true,
                state: AudioEffectsState(
                  eqEnabled: true,
                  eqBandLevels: {1000: 3},
                  noiseReductionEnabled: true,
                  volumeNormalizationEnabled: true,
                  skipSilenceEnabled: true,
                  panning: 0.3,
                ),
              ),
            );
            expect(result.isOk, true, reason: result.errorOrNull);
          }
          final deadline = DateTime.now().add(const Duration(seconds: 20));
          var playing = false;
          while (DateTime.now().isBefore(deadline)) {
            final state = (await bridge.snapshot()).valueOrNull!;
            if (state.sessions
                .where((s) => s.sessionId == 'one' || s.sessionId == 'two')
                .every(
                  (s) => s.playing && s.position > const Duration(seconds: 3),
                )) {
              playing = true;
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          final state = (await bridge.snapshot()).valueOrNull!;
          expect(
            playing,
            true,
            reason: state.sessions
                .map((s) => '${s.processingState}: ${s.error} @ ${s.position}')
                .join(', '),
          );
          final player = bridge.playerForSession('one');
          final nativePlayer = player!.platform! as _RecordingNativePlayer;
          expect(
            double.parse(await nativePlayer.getProperty('volume-max')),
            300,
          );
          expect(
            await nativePlayer.getProperty('audio-pitch-correction'),
            'yes',
          );
          final runtimeEffects = NativeAudioEffects(
            channelSwapEnabled: true,
            state: AudioEffectsState(eqEnabled: true, eqBandLevels: {1000: -3}),
          );
          expect(
            (await bridge.setAudioEffects('one', runtimeEffects)).isOk,
            true,
          );
          expect(await nativePlayer.getProperty('af'), contains('equalizer'));
          expect(
            double.parse(await nativePlayer.getProperty('volume-max')),
            300,
          );
          expect(
            await nativePlayer.getProperty('audio-pitch-correction'),
            'yes',
          );
          expect(
            double.parse(await nativePlayer.getProperty('volume')),
            closeTo(270, 0.01),
          );
          final queue = [
            for (var i = 0; i < 1000; i++)
              <String, Object?>{
                'uri': track.uri.toString(),
                'path': i == 0 ? track.path : '${track.path}#$i',
                'title': 'Queue $i',
              },
          ];
          final editing = bridge.updateQueue(
            'one',
            queue: queue,
            queueStartIndex: 0,
            queueRevision: 1,
            repeatOne: true,
          );
          final pauseStarted = Stopwatch()..start();
          final pausedOther = await bridge
              .pause('two')
              .timeout(const Duration(seconds: 2));
          expect(pausedOther.isOk, true, reason: pausedOther.errorOrNull);
          expect(pauseStarted.elapsed, lessThan(const Duration(seconds: 2)));
          expect(bridge.playerForSession('two'), isNull);
          expect((await editing).isOk, true);
          expect(bridge.playerForSession('one'), same(player));
          expect(players, hasLength(2));
          final entryBefore = await nativePlayer.getProperty('playlist/0/id');
          final positionBefore = player.state.position;
          final moved = await bridge.updateQueue(
            'one',
            queue: [...queue.skip(1), queue.first],
            queueStartIndex: 999,
            queueRevision: 2,
            repeatOne: true,
          );
          expect(moved.isOk, true, reason: moved.errorOrNull);
          expect(bridge.playerForSession('one'), same(player));
          expect(players, hasLength(2));
          expect(
            await nativePlayer.getProperty('playlist/999/id'),
            entryBefore,
          );
          expect(await nativePlayer.getProperty('playlist-pos'), '999');
          expect(
            player.state.position.inMilliseconds,
            inInclusiveRange(
              positionBefore.inMilliseconds - 100,
              positionBefore.inMilliseconds + 2000,
            ),
          );
          expect(idleStructureEvents, registeredEvents);
          expect(idleProgressEvents, 0);
          final limited = await bridge.setStopAfterCurrentTrack('one', true);
          expect(limited.isOk, isTrue, reason: limited.errorOrNull);
          expect(await nativePlayer.getProperty('playlist-count'), '1');
          nativePlayer.queueLoadCommands.clear();
          final restoreWatch = Stopwatch()..start();
          final restored = await bridge.setStopAfterCurrentTrack('one', false);
          restoreWatch.stop();
          debugPrint(
            'Windows 1000-entry queue restore: ${restoreWatch.elapsedMilliseconds} ms',
          );
          expect(restored.isOk, isTrue, reason: restored.errorOrNull);
          expect(nativePlayer.queueLoadCommands, ['loadlist']);
          expect(bridge.playerForSession('one'), same(player));
          expect(await nativePlayer.getProperty('playlist-count'), '1000');
          expect(
            await nativePlayer.getProperty('playlist/999/id'),
            entryBefore,
          );
          expect(await nativePlayer.getProperty('playlist-pos'), '999');
          nativePlayer.queueLoadCommands.clear();
          final reversed = await bridge.updateQueue(
            'one',
            queue: queue.reversed.toList(),
            queueStartIndex: 999,
            queueRevision: 3,
            repeatOne: true,
          );
          expect(reversed.isOk, isTrue, reason: reversed.errorOrNull);
          expect(nativePlayer.queueLoadCommands, ['loadlist']);
          expect(await nativePlayer.getProperty('playlist-count'), '1000');
          expect(
            await nativePlayer.getProperty('playlist/999/id'),
            entryBefore,
          );
          expect(await nativePlayer.getProperty('playlist-pos'), '999');
          expect(bridge.playerForSession('one'), same(player));
          await bridge.setRepeatOne(
            'one',
            true,
            queue: [
              {
                'uri': track.uri.toString(),
                'path': track.path,
                'title': 'same',
              },
            ],
          );
          expect(bridge.playerForSession('one'), same(player));
          await bridge.pause('one');
          expect(
            (await bridge.snapshot()).valueOrNull!.sessions
                .singleWhere((s) => s.sessionId == 'one')
                .playing,
            false,
          );
          expect(bridge.playerForSession('one'), isNull);
          expect(bridge.playerForSession('two'), isNull);
          const resumePosition = Duration(seconds: 4);
          expect((await bridge.seek('one', resumePosition)).isOk, true);
          final resumeSamples = <({Duration position, Duration? duration})>[];
          final resumeProgressSub = bridge.progressUpdates
              .where((sample) => sample.sessionId == 'one')
              .listen((sample) {
                resumeSamples.add((
                  position: sample.position,
                  duration: sample.duration,
                ));
              });
          try {
            final resumed = await bridge.play('one');
            expect(resumed.isOk, true, reason: resumed.errorOrNull);
            expect(resumed.valueOrNull!.position, resumePosition);
            expect(resumed.valueOrNull!.duration, const Duration(seconds: 10));
            await bridge.progressUpdates
                .firstWhere(
                  (sample) =>
                      sample.sessionId == 'one' &&
                      sample.position > resumePosition,
                )
                .timeout(const Duration(seconds: 5));
            expect(resumeSamples, isNotEmpty);
            for (final sample in resumeSamples) {
              expect(sample.position, greaterThanOrEqualTo(resumePosition));
              expect(sample.duration, const Duration(seconds: 10));
            }
          } finally {
            await resumeProgressSub.cancel();
          }
          expect(bridge.playerForSession('one'), isNot(same(player)));
          expect(players, hasLength(3));
          await bridge.pause('one');
          expect(bridge.playerForSession('one'), isNull);

          for (final mode in [
            'repeatOne',
            'repeatAll',
            'shuffle',
            'sequential',
            'oneShot',
          ]) {
            final queue = [
              for (var index = 0; index < (mode == 'oneShot' ? 1 : 3); index++)
                <String, Object?>{
                  'uri': track.uri.toString(),
                  'path': '${track.path}#$index',
                  'title': '$mode $index',
                },
            ];
            final index = queue.length == 1 ? 0 : 1;
            final prepared = await bridge.prepareSession(
              sessionId: mode,
              uri: track.uri,
              title: mode,
              queue: queue,
              queueStartIndex: index,
              repeatOne: mode == 'repeatOne',
              repeatAll: mode == 'repeatAll' || mode == 'shuffle',
              shuffle: mode == 'shuffle',
              autoPlay: true,
              startPosition: const Duration(seconds: 2),
            );
            expect(prepared.isOk, true, reason: prepared.errorOrNull);
            final decoder = bridge.playerForSession(mode)!;
            final readyUntil = DateTime.now().add(const Duration(seconds: 15));
            while ((!decoder.state.playing ||
                    decoder.state.position < const Duration(seconds: 1)) &&
                DateTime.now().isBefore(readyUntil)) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            expect(decoder.state.playing, true, reason: mode);
            final position = decoder.state.position;
            expect(
              (await bridge.setStopAfterCurrentTrack(mode, true)).isOk,
              true,
            );
            expect(decoder.state.playlist.medias, hasLength(1), reason: mode);
            expect(
              (await bridge.setStopAfterCurrentTrack(mode, false)).isOk,
              true,
            );
            expect(bridge.playerForSession(mode), same(decoder), reason: mode);
            expect(
              decoder.state.playlist.medias,
              hasLength(queue.length),
              reason: mode,
            );
            expect(
              decoder.state.position.inMilliseconds,
              inInclusiveRange(
                position.inMilliseconds - 100,
                position.inMilliseconds + 2000,
              ),
              reason: 'Cancellation must retain decoder position for $mode',
            );
            final restored = (await bridge.snapshot()).valueOrNull!.sessions
                .singleWhere((session) => session.sessionId == mode);
            expect(restored.queueIndex, index, reason: mode);
            expect(
              restored.retainedUris,
              hasLength(queue.length),
              reason: mode,
            );
            expect(
              (await bridge.setStopAfterCurrentTrack(mode, true)).isOk,
              true,
            );
            expect(
              (await bridge.seek(mode, const Duration(seconds: 9))).isOk,
              true,
            );
            final stoppedUntil = DateTime.now().add(
              const Duration(seconds: 15),
            );
            while (bridge.playerForSession(mode) != null &&
                DateTime.now().isBefore(stoppedUntil)) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            final stopped = (await bridge.snapshot()).valueOrNull!.sessions
                .singleWhere((session) => session.sessionId == mode);
            expect(stopped.playWhenReady, false, reason: mode);
            expect(stopped.processingState, 'completed', reason: mode);
            expect(stopped.queueIndex, index, reason: mode);
            expect(stopped.retainedUris, hasLength(queue.length), reason: mode);
            expect(bridge.playerForSession(mode), isNull, reason: mode);
            await bridge.removeSession(mode);
          }
        } finally {
          await structureSub.cancel();
          await progressSub.cancel();
          await bridge.dispose();
          await directory.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Windows front-back rendering follows the decoder layout and resets',
    (tester) async {
      await tester.runAsync(() async {
        MediaKit.ensureInitialized();
        final directory = await Directory.systemTemp.createTemp('sound-field-');
        final bridge = WindowsPlaybackBridge(
          idleReleaseDelay: Duration.zero,
          createPlayer: () {
            final player = Player();
            final native = player.platform! as NativePlayer;
            unawaited(native.setProperty('ao', 'null'));
            return player;
          },
        );

        NativeAudioEffects effects(double frontBack) => NativeAudioEffects(
          state: AudioEffectsState(frontBack: frontBack),
          channelSwapEnabled: false,
        );

        try {
          final queue = <Map<String, Object?>>[];
          for (final channels in [2, 1]) {
            final output = File('${directory.path}/$channels.wav');
            final process = await WindowsMediaTools.instance.start('ffmpeg', [
              '-nostdin',
              '-v',
              'error',
              '-f',
              'lavfi',
              '-i',
              'sine=frequency=440:sample_rate=44100:duration=15',
              '-ac',
              '$channels',
              output.path,
            ]);
            final drained = Future.wait([
              process.stdout.drain<void>(),
              process.stderr.drain<void>(),
            ]);
            expect(await process.exitCode, 0);
            await drained;
            queue.add({
              'uri': '${output.uri}',
              'path': output.path,
              'title': '$channels',
            });
          }

          const id = 'sound-field';
          final prepared = await bridge.prepareSession(
            sessionId: id,
            uri: Uri.parse(queue.first['uri'] as String),
            title: 'Stereo',
            autoPlay: true,
            queue: queue,
            audioEffects: effects(0.6),
          );
          expect(prepared.isOk, true, reason: prepared.errorOrNull);
          expect(prepared.valueOrNull!.audioEffects.frontBack, 0.6);
          final player = bridge.playerForSession(id)!;
          final native = player.platform! as NativePlayer;

          Future<void> expectFilter(String channels, Matcher matcher) async {
            final deadline = DateTime.now().add(const Duration(seconds: 5));
            var filter = '';
            var count = '';
            while (DateTime.now().isBefore(deadline)) {
              filter = await native.getProperty('af');
              count = await native.getProperty('audio-params/channel-count');
              if (count == channels && matcher.matches(filter, {})) return;
              await Future<void>.delayed(const Duration(milliseconds: 25));
            }
            expect(count, channels);
            expect(filter, matcher);
          }

          await expectFilter('2', contains('spatial_front.wav'));
          final adjusted = await bridge.setAudioEffects(id, effects(-0.5));
          expect(adjusted.isOk, true, reason: adjusted.errorOrNull);
          expect(adjusted.valueOrNull!.audioEffects.frontBack, -0.5);
          await expectFilter('2', contains('spatial_back.wav'));

          await player.jump(1);
          await expectFilter('1', isNot(contains('spatial_back.wav')));
          await player.jump(0);
          await expectFilter('2', contains('spatial_back.wav'));

          final reset = await bridge.setAudioEffects(id, effects(0));
          expect(reset.isOk, true, reason: reset.errorOrNull);
          expect(reset.valueOrNull!.audioEffects.frontBack, 0);
          await expectFilter('2', isNot(contains('spatial_back.wav')));
        } finally {
          await bridge.dispose();
          await directory.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Windows keeps media request headers and query parameters after queue edits',
    (tester) async {
      await tester.runAsync(() async {
        MediaKit.ensureInitialized();
        final bridge = WindowsPlaybackBridge(
          createPlayer: () {
            final player = Player();
            unawaited(
              (player.platform! as NativePlayer).setProperty('ao', 'null'),
            );
            return player;
          },
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requests = <String, Completer<(Uri, String?)>>{
          '/first.wav': Completer(),
          '/second.wav': Completer(),
        };
        final directory = await Directory.systemTemp.createTemp(
          'doujin_native_http_',
        );
        try {
          final audio = File('${directory.path}/fixture.wav');
          final ffmpeg = await WindowsMediaTools.instance.start('ffmpeg', [
            '-nostdin',
            '-v',
            'error',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=440:sample_rate=8000:duration=20',
            audio.path,
          ]);
          final drained = Future.wait([
            ffmpeg.stdout.drain<void>(),
            ffmpeg.stderr.drain<void>(),
          ]);
          expect(await ffmpeg.exitCode, 0);
          await drained;
          final payload = await audio.readAsBytes();
          server.listen((request) async {
            final received = requests[request.uri.path];
            if (received != null && !received.isCompleted) {
              received.complete((
                request.uri,
                request.headers.value('x-media-fixture'),
              ));
            }
            request.response.headers.contentType = ContentType('audio', 'wav');
            request.response.contentLength = payload.length;
            request.response.add(payload);
            await request.response.close();
          });

          Uri source(String name) => Uri(
            scheme: 'http',
            host: server.address.address,
            port: server.port,
            path: '/$name.wav',
            queryParameters: {'version': '$name+fixture'},
          );
          Map<String, Object?> item(String name) => {
            'uri': source(name).toString(),
            'title': name,
            'httpHeaders': {'X-Media-Fixture': name},
          };
          Future<void> expectRequest(String name) async {
            final (uri, header) = await requests['/$name.wav']!.future.timeout(
              const Duration(seconds: 5),
            );
            expect(uri.queryParameters, {'version': '$name+fixture'});
            expect(uri.hasFragment, isFalse);
            expect(header, name);
          }

          const session = 'native-http';
          final prepared = await bridge.prepareSession(
            sessionId: session,
            uri: source('first'),
            title: 'first',
            queue: [item('first')],
            autoPlay: true,
          );
          expect(prepared.isOk, isTrue, reason: prepared.errorOrNull);
          await expectRequest('first');

          final edited = await bridge.updateQueue(
            session,
            queue: [item('first'), item('second')],
            queueRevision: 1,
          );
          expect(edited.isOk, isTrue, reason: edited.errorOrNull);
          final player = bridge.playerForSession(session)!;
          await player.jump(1);
          await expectRequest('second');
        } finally {
          await bridge.dispose();
          await server.close(force: true);
          await directory.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );
  registerWindowsVideoPlaybackTest();
  registerWindowsEndSessionTest();
  registerWindowsChapterPlaybackTest();
}

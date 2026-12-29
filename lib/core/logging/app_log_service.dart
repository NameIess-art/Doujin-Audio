import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

abstract final class AppLogService {
  static const _logFileName = 'doujin_audio.log';
  static const _maxLogBytes = 1024 * 1024;
  static const _sensitiveKey =
      r'(?:token|password|passwd|authorization|api[_-]?key|access[_-]?token|refresh[_-]?token)';
  static final _httpUrl = RegExp(r'https?://[^\s]+');
  static final _bearerToken = RegExp(
    r'\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+',
    caseSensitive: false,
  );
  static final _doubleQuotedKeyValue = RegExp(
    '"($_sensitiveKey)"(\\s*:\\s*)"(?:\\\\.|[^"\\\\])*"',
    caseSensitive: false,
  );
  static final _singleQuotedKeyValue = RegExp(
    "'($_sensitiveKey)'(\\s*:\\s*)'(?:\\\\.|[^'\\\\])*'",
    caseSensitive: false,
  );
  static final _doubleQuotedValue = RegExp(
    '$_sensitiveKey(\\s*[:=]\\s*)"(?:\\\\.|[^"\\\\])*"',
    caseSensitive: false,
  );
  static final _singleQuotedValue = RegExp(
    "$_sensitiveKey(\\s*[:=]\\s*)'(?:\\\\.|[^'\\\\])*'",
    caseSensitive: false,
  );
  static final _unquotedValue = RegExp(
    '\\b($_sensitiveKey)\\b(\\s*[:=]\\s*)(?!["\\\'])'
    '([^,;&\\r\\n}]*?)'
    '(?=\\s+\\b$_sensitiveKey\\b\\s*[:=]|[,;&\\r\\n}]|\$)',
    caseSensitive: false,
  );

  static IOSink? _sink;
  static DebugPrintCallback? _previousDebugPrint;
  static bool _debugPrintHooked = false;
  static bool _initialized = false;
  static Future<void>? _initializing;
  static String? _logDirectoryPath;
  static int _bytesSinceRotation = 0;
  static bool _rotationScheduled = false;
  static Future<void> _rotationTask = Future<void>.value();
  static final List<String> _pendingWrites = <String>[];
  static int _droppedPendingWrites = 0;

  static String? get logDirectoryPath => _logDirectoryPath;
  static bool get _performanceLoggingEnabled => kDebugMode || kProfileMode;

  static Future<void> initialize({
    @visibleForTesting
    Future<Directory> Function()? supportDirectoryProvider,
  }) {
    if (_initialized) return Future<void>.value();
    final existing = _initializing;
    if (existing != null) return existing;
    late final Future<void> pending;
    pending = _initializeInternal(
      supportDirectoryProvider: supportDirectoryProvider,
    ).whenComplete(() {
      if (identical(_initializing, pending)) {
        _initializing = null;
      }
    });
    _initializing = pending;
    return pending;
  }

  static Future<void> ensureInitialized() => initialize();

  static Future<void> _initializeInternal({
    Future<Directory> Function()? supportDirectoryProvider,
  }) async {
    if (!_debugPrintHooked) {
      _previousDebugPrint = debugPrint;
      debugPrint = _debugPrint;
      _debugPrintHooked = true;
    }

    try {
      final supportDir =
          await (supportDirectoryProvider ?? getApplicationSupportDirectory)();
      final logDir = Directory(path.join(supportDir.path, 'logs'));
      await logDir.create(recursive: true);
      _logDirectoryPath = logDir.path;

      final logFile = File(path.join(logDir.path, _logFileName));
      _bytesSinceRotation = await _rotateIfNeeded(logFile);
      final sink = _openSink(logFile);
      _sink = sink;
      _initialized = true;
      _drainPendingWrites(sink);
      _write('INFO', 'logging_started directory=${logDir.path}');
    } catch (error, stackTrace) {
      _previousDebugPrint?.call(
        'AppLogService.initialize failed: $error\n$stackTrace',
      );
    }
  }

  static void installFlutterErrorHandler() {
    final previousHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      _write('FLUTTER', details.exceptionAsString());
      final stack = details.stack;
      if (stack != null) {
        _write('STACK', stack.toString());
      }

      if (previousHandler != null) {
        previousHandler(details);
      } else {
        FlutterError.presentError(details);
      }
    };
  }

  static void installPlatformErrorHandler() {
    final previousHandler = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stackTrace) {
      AppLogService.error(
        'platform_uncaught_error',
        error: error,
        stackTrace: stackTrace,
      );
      return previousHandler?.call(error, stackTrace) ?? false;
    };
  }

  static void info(String message) {
    _write('INFO', message);
  }

  static void warning(String message, {Object? error, StackTrace? stackTrace}) {
    _writeWithError('WARNING', message, error: error, stackTrace: stackTrace);
  }

  static void error(String message, {Object? error, StackTrace? stackTrace}) {
    _writeWithError('ERROR', message, error: error, stackTrace: stackTrace);
  }

  static T measureSync<T>(
    String event,
    T Function() action, {
    Map<String, Object?> details = const <String, Object?>{},
  }) {
    if (!_performanceLoggingEnabled) return action();
    final stopwatch = Stopwatch()..start();
    try {
      return developer.Timeline.timeSync(event, action, arguments: details);
    } finally {
      stopwatch.stop();
      _write(
        'PERF',
        '$event elapsedUs=${stopwatch.elapsedMicroseconds}${_formatDetails(details)}',
      );
    }
  }

  static Future<T> measureAsync<T>(
    String event,
    Future<T> Function() action, {
    Map<String, Object?> details = const <String, Object?>{},
  }) async {
    if (!_performanceLoggingEnabled) return action();
    final task = developer.TimelineTask()..start(event, arguments: details);
    final stopwatch = Stopwatch()..start();
    try {
      return await action();
    } finally {
      stopwatch.stop();
      final elapsedMs = stopwatch.elapsedMilliseconds;
      task.finish(arguments: <String, Object?>{'elapsedMs': elapsedMs});
      _write('PERF', '$event elapsedMs=$elapsedMs${_formatDetails(details)}');
    }
  }

  static void logZoneError(Object error, StackTrace stackTrace) {
    AppLogService.error(
      'zone_uncaught_error',
      error: error,
      stackTrace: stackTrace,
    );
  }

  static void _debugPrint(String? message, {int? wrapWidth}) {
    if (message != null && message.isNotEmpty) {
      _write('DEBUG', message);
    }
    _previousDebugPrint?.call(message, wrapWidth: wrapWidth);
  }

  static Future<int> _rotateIfNeeded(File logFile) async {
    if (!await logFile.exists()) return 0;
    final length = await logFile.length();
    if (length <= _maxLogBytes) return length;

    final rotatedFile = File('${logFile.path}.1');
    if (await rotatedFile.exists()) {
      await rotatedFile.delete();
    }
    await logFile.rename(rotatedFile.path);
    return 0;
  }

  static void _write(String level, String message) {
    final timestamp = DateTime.now().toIso8601String();
    final line = '$timestamp [$level] ${sanitize(message)}';
    final sink = _sink;
    if (sink == null) {
      if (_pendingWrites.length < 128) {
        _pendingWrites.add(line);
      } else {
        _droppedPendingWrites++;
      }
      return;
    }
    _writeLine(sink, line);
    if (_bytesSinceRotation > _maxLogBytes && !_rotationScheduled) {
      _rotationScheduled = true;
      _rotationTask = _rotationTask
          .then((_) => _rotateRuntime())
          .catchError((Object error, StackTrace stackTrace) {
            _previousDebugPrint?.call(
              'AppLogService rotation task failed: $error\n$stackTrace',
            );
          });
    }
  }

  static IOSink _openSink(File logFile) {
    final sink = logFile.openWrite(mode: FileMode.append);
    unawaited(
      sink.done.catchError((Object error, StackTrace stackTrace) {
        if (identical(_sink, sink)) {
          _sink = null;
          _initialized = false;
        }
        _previousDebugPrint?.call(
          'AppLogService sink error: $error\n$stackTrace',
        );
      }),
    );
    return sink;
  }

  static void _writeLine(IOSink sink, String line) {
    final bytes = utf8.encode('$line\n');
    sink.add(bytes);
    _bytesSinceRotation += bytes.length;
  }

  static Future<void> _rotateRuntime() async {
    try {
      final directory = _logDirectoryPath;
      if (directory == null) return;
      final logFile = File(path.join(directory, _logFileName));
      final sink = _sink;
      _sink = null;
      if (sink != null) {
        try {
          await sink.flush();
        } finally {
          await sink.close();
        }
      }
      final existingBytes = await _rotateIfNeeded(logFile);
      final nextSink = _openSink(logFile);
      _bytesSinceRotation = existingBytes;
      _sink = nextSink;
      _drainPendingWrites(nextSink);
    } catch (error, stackTrace) {
      _previousDebugPrint?.call(
        'AppLogService runtime rotation failed: $error\n$stackTrace',
      );
      if (_sink == null && _logDirectoryPath != null) {
        try {
          final logFile = File(path.join(_logDirectoryPath!, _logFileName));
          final recoveredSink = _openSink(logFile);
          _bytesSinceRotation = 0;
          _sink = recoveredSink;
          _drainPendingWrites(recoveredSink);
        } catch (reopenError, reopenStackTrace) {
          _previousDebugPrint?.call(
            'AppLogService reopen after rotation failure failed: '
            '$reopenError\n$reopenStackTrace',
          );
        }
      }
    } finally {
      _rotationScheduled = false;
    }
  }

  static void _drainPendingWrites(IOSink sink) {
    for (final line in _pendingWrites) {
      _writeLine(sink, line);
    }
    _pendingWrites.clear();
    if (_droppedPendingWrites > 0) {
      final dropped = _droppedPendingWrites;
      _droppedPendingWrites = 0;
      _writeLine(
        sink,
        '${DateTime.now().toIso8601String()} [WARNING] log_buffer_overflow dropped=$dropped',
      );
    }
  }

  static String sanitize(String message) {
    if (message.isEmpty) return message;
    final hasUrl = message.contains('://');
    final hasDelimiter = hasUrl || message.contains(':') || message.contains('=');
    if (!hasDelimiter && !message.contains('b') && !message.contains('B')) {
      return message;
    }
    final lower = message.toLowerCase();
    final hasAuthScheme = lower.contains('bearer') || lower.contains('basic ');
    final hasSensitiveKey =
        hasDelimiter &&
        (lower.contains('token') ||
            lower.contains('passw') ||
            lower.contains('authorization') ||
            lower.contains('api'));
    if (!hasUrl && !hasAuthScheme && !hasSensitiveKey) {
      return message;
    }
    var sanitized = message;
    if (hasUrl) {
      sanitized = sanitized.replaceAllMapped(_httpUrl, (match) {
        final value = match.group(0)!;
        final uri = Uri.tryParse(value);
        if (uri == null) return value;
        if (!uri.hasQuery && uri.userInfo.isEmpty) return value;
        var cleaned = uri.replace(
          userInfo: uri.userInfo.isNotEmpty ? 'REDACTED' : '',
          query: '',
        ).toString();
        if (uri.userInfo.isNotEmpty) {
          cleaned = cleaned.replaceFirst('://REDACTED@', '://[REDACTED]@');
        }
        return cleaned;
      });
    }
    if (hasAuthScheme) {
      sanitized = sanitized.replaceAllMapped(
        _bearerToken,
        (match) => '${match.group(1)} [REDACTED]',
      );
    }
    if (hasSensitiveKey) {
      final hasDoubleQuote = sanitized.contains('"');
      final hasSingleQuote = sanitized.contains("'");
      if (hasDoubleQuote) {
        sanitized = sanitized.replaceAllMapped(
          _doubleQuotedKeyValue,
          (match) => '"${match.group(1)}"${match.group(2)}"[REDACTED]"',
        );
        sanitized = sanitized.replaceAllMapped(_doubleQuotedValue, (match) {
          final prefix = match
              .group(0)!
              .substring(0, match.group(0)!.indexOf('"') + 1);
          return '$prefix[REDACTED]"';
        });
      }
      if (hasSingleQuote) {
        sanitized = sanitized.replaceAllMapped(
          _singleQuotedKeyValue,
          (match) => "'${match.group(1)}'${match.group(2)}'[REDACTED]'",
        );
        sanitized = sanitized.replaceAllMapped(_singleQuotedValue, (match) {
          final prefix = match
              .group(0)!
              .substring(0, match.group(0)!.indexOf("'") + 1);
          return "$prefix[REDACTED]'";
        });
      }
      sanitized = sanitized.replaceAllMapped(
        _unquotedValue,
        (match) => '${match.group(1)}${match.group(2)}[REDACTED]',
      );
    }
    return sanitized;
  }

  static String _formatDetails(Map<String, Object?> details) {
    if (details.isEmpty) return '';
    final encoded = details.entries
        .where((entry) => entry.value != null)
        .map((entry) => '${entry.key}=${entry.value}')
        .join(' ');
    return encoded.isEmpty ? '' : ' $encoded';
  }

  static void _writeWithError(
    String level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    final details = StringBuffer(message);
    if (error != null) {
      details.write(' error=$error');
    }
    if (stackTrace != null) {
      details.write('\n$stackTrace');
    }
    _write(level, details.toString());
  }

  static Future<void> flush() async {
    try {
      await _initializing;
      await _rotationTask;
      final sink = _sink;
      if (sink != null) {
        await sink.flush();
      }
    } catch (error, stackTrace) {
      _previousDebugPrint?.call(
        'AppLogService.flush failed: $error\n$stackTrace',
      );
    }
  }

  static Future<void> dispose() async {
    await _initializing;
    await _rotationTask;
    final sink = _sink;
    _sink = null;
    if (sink != null) {
      try {
        await sink.flush();
      } catch (error, stackTrace) {
        _previousDebugPrint?.call(
          'AppLogService.dispose flush failed: $error\n$stackTrace',
        );
      } finally {
        try {
          await sink.close();
        } catch (error, stackTrace) {
          _previousDebugPrint?.call(
            'AppLogService.dispose close failed: $error\n$stackTrace',
          );
        }
      }
    }
  }

  @visibleForTesting
  static Future<void> resetForTest() async {
    await dispose();
    if (_debugPrintHooked && _previousDebugPrint != null) {
      debugPrint = _previousDebugPrint!;
      _previousDebugPrint = null;
    }
    _debugPrintHooked = false;
    _initialized = false;
    _initializing = null;
    _logDirectoryPath = null;
    _bytesSinceRotation = 0;
    _rotationScheduled = false;
    _rotationTask = Future<void>.value();
    _pendingWrites.clear();
    _droppedPendingWrites = 0;
  }
}

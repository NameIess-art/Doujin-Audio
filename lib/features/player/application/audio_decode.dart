import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_full/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_full/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new_full/return_code.dart';

import '../../../core/platform/windows_media_tools.dart';

/// Returns false only when the caller cancelled its own decode session.
Future<bool> runAudioDecode(
  String source,
  List<String> outputArguments, {
  bool Function()? isCancelled,
  WindowsMediaTools? windowsTools,
  List<String> inputArguments = const [],
}) async {
  if (!Platform.isWindows && !Platform.isAndroid) {
    throw UnsupportedError('Audio decoding is unavailable on this platform');
  }
  var input = source;
  if (Platform.isAndroid && source.startsWith('content://')) {
    input = await FFmpegKitConfig.getSafParameterForRead(source) ?? '';
    if (input.isEmpty) {
      throw FileSystemException('Cannot access audio document', source);
    }
  }
  if (isCancelled?.call() == true) return false;
  final args = [
    '-y',
    '-nostdin',
    '-v',
    'error',
    ...inputArguments,
    '-i',
    input,
    '-vn',
    ...outputArguments,
  ];
  late final Future<int> exitCode;
  late final void Function() cancel;
  if (Platform.isWindows) {
    final process = await (windowsTools ?? WindowsMediaTools.instance).start(
      'ffmpeg',
      args,
    );
    final errors = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final output = process.stdout.drain<void>();
    exitCode = process.exitCode.then((code) async {
      await output;
      final message = await errors;
      if (code != 0 && isCancelled?.call() != true) {
        throw ProcessException('ffmpeg', args, message, code);
      }
      return code;
    });
    cancel = process.kill;
  } else {
    final done = Completer<int>();
    final session = await FFmpegKit.executeWithArgumentsAsync(args, (
      result,
    ) async {
      try {
        done.complete(
          ReturnCode.isSuccess(await result.getReturnCode()) ? 0 : 1,
        );
      } catch (error, stack) {
        done.completeError(error, stack);
      }
    });
    exitCode = done.future;
    final id = session.getSessionId();
    cancel = () {
      if (id != null) unawaited(FFmpegKit.cancel(id));
    };
  }
  final timer = isCancelled == null
      ? null
      : Timer.periodic(const Duration(milliseconds: 200), (timer) {
          if (!isCancelled()) return;
          timer.cancel();
          cancel();
        });
  try {
    final code = await exitCode;
    if (isCancelled?.call() == true) return false;
    if (code != 0) throw FileSystemException('Cannot decode audio', source);
    return true;
  } finally {
    timer?.cancel();
  }
}

import 'dart:async';
import 'dart:io';

/// A single upload. A paused file consumer must also pause the HTTP body.
final class LanUploadTransfer
    extends StreamTransformerBase<List<int>, List<int>> {
  LanUploadTransfer({required this.idleTimeout, required Duration deadline}) {
    _deadline = Timer(deadline, _timeout);
  }

  static const maxBytes = 512 * 1024 * 1024;
  final Duration idleTimeout;
  late final Timer _deadline;
  StreamController<List<int>>? _output;
  StreamSubscription<List<int>>? _input;
  Exception? _failure;
  int received = 0;

  void _timeout() => _abort(TimeoutException('upload_timeout'));
  void cancel() => _abort(const HttpException('upload_cancelled'));

  void _abort(Exception error) {
    if (_failure != null) return;
    _failure = error;
    _input?.pause();
    unawaited(_output?.close());
  }

  void checkActive() {
    if (_failure case final error?) throw error;
  }

  @override
  Stream<List<int>> bind(Stream<List<int>> stream) {
    late final StreamController<List<int>> output;
    output = StreamController<List<int>>(
      sync: true,
      onListen: () {
        if (output.isClosed) return;
        _input = stream
            .timeout(idleTimeout, onTimeout: (_) => _timeout())
            .listen(
              (chunk) {
                received += chunk.length;
                if (received > maxBytes) {
                  _abort(const HttpException('upload_too_large'));
                } else {
                  output.add(chunk);
                }
              },
              onError: (Object error, StackTrace stack) {
                output.addError(error, stack);
              },
              onDone: output.close,
              cancelOnError: true,
            );
      },
      onPause: () => _input?.pause(),
      onResume: () => _input?.resume(),
      // Cancelling an incomplete HttpRequest destroys its socket. Keep it
      // paused until the handler has sent the timeout or size-limit response.
      onCancel: () => _failure == null ? _input?.cancel() : null,
    );
    _output = output;
    return output.stream;
  }

  Future<void> dispose() async {
    _deadline.cancel();
    _output = null;
    await _input?.cancel();
  }
}

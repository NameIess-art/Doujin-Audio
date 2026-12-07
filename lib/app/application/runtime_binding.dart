import 'dart:async';

abstract interface class RuntimeBinding {
  Future<void> dispose();
}

final class CallbackRuntimeBinding implements RuntimeBinding {
  CallbackRuntimeBinding(this._onDispose);

  final FutureOr<void> Function() _onDispose;
  bool _disposed = false;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _onDispose();
  }
}

import '../../../core/async/request_cancellation.dart';

final class AsmrRequestCancellationToken extends RequestCancellation {
  AsmrRequestCancellationToken() : super(const AsmrRequestCancelled());
}

final class AsmrRequestCancelled implements Exception {
  const AsmrRequestCancelled();
}

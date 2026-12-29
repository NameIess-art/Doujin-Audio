import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ui/interaction_deferred_stream.dart';
import '../../features/player/application/listening_activity_service.dart';
import '../../features/player/domain/listening_activity.dart';

export '../../features/player/domain/listening_activity.dart';

final listeningActivityServiceProvider = Provider<ListeningActivityService?>(
  (ref) => null,
);

final listeningDashboardServiceProvider = Provider<ListeningActivityService?>(
  (ref) => ref.watch(listeningActivityServiceProvider),
);

final listeningOtherDeviceShareProvider = FutureProvider.autoDispose<double?>((
  ref,
) {
  ref.watch(listeningActivityProvider.select((state) => state.value?.days));
  return ref.watch(listeningDashboardServiceProvider)?.loadOtherDeviceShare();
});

final listeningActivityProvider = StreamProvider<ListeningActivityView>(
  (ref) => interactionDeferredValueStream(
    ref.watch(listeningActivityServiceProvider)?.states ??
        Stream.value(const ListeningActivityView()),
  ),
);

import 'package:path/path.dart' as path;

import '../../features/asmr/application/asmr_download_models.dart';
import '../../features/asmr/application/asmr_download_subtitles.dart';
import '../../features/asmr/application/asmr_work_content_mapping.dart';
import '../../features/player/application/playback_subtitle_service.dart';
import '../../features/player/domain/online_subtitle_store.dart';

Stream<DownloadSubtitle> downloadSubtitlesForTask(
  AsmrDownloadTaskSnapshot task,
  OnlineSubtitleStore store,
) async* {
  final tracks = flattenAsmrPlayableTracks(task.work, task.selectedRoots);
  for (final track in tracks) {
    final relative = track.remoteMetadata?['trackRelativePath'];
    if (relative is! String || !task.completedFilePaths.contains(relative)) {
      continue;
    }
    var primary = true;
    await for (final file in savedOnlineSubtitles(track, store)) {
      if (file.content.isEmpty) continue;
      yield (
        audio: task.actualOutputPaths[relative] ?? relative,
        extension: path.extension(file.id),
        bytes: file.content,
        primary: primary,
      );
      primary = false;
    }
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../media/cover_image_resolution.dart';

enum WorkLibraryDisplayMode { list, grid }

final coverImageResolutionProvider = Provider<CoverImageResolution>(
  (_) => CoverImageResolution.balanced,
);

final workLibraryDisplayModeProvider = Provider<WorkLibraryDisplayMode>(
  (_) => WorkLibraryDisplayMode.list,
);

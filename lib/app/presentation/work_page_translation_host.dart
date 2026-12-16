import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/translation/text_translation_service.dart';
import '../../core/widgets/page_translation_scope.dart';
import '../state/app_runtime_providers.dart';

class WorkPageTranslationHost extends ConsumerWidget {
  const WorkPageTranslationHost({
    super.key,
    required this.child,
    this.scene = TextTranslationScene.browse,
  });

  final Widget child;
  final TextTranslationScene scene;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PageTranslationScope(
    language: ref.watch(appLanguageProviderInstanceProvider),
    translator: ref.watch(textTranslationServiceProvider),
    scene: scene,
    child: child,
  );
}

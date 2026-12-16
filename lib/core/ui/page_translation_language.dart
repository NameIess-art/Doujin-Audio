import 'package:flutter/foundation.dart';

import '../app_language.dart';

abstract interface class PageTranslationLanguage
    implements AppTextTranslator, Listenable {
  AppLanguage get language;
}

import 'package:flutter/foundation.dart';

@immutable
class WindowsAudioOutputDevice {
  const WindowsAudioOutputDevice({
    required this.id,
    required this.name,
    required this.isHeadphone,
    required this.isDefault,
  });

  final String id;
  final String name;
  final bool isHeadphone;
  final bool isDefault;

  @override
  bool operator ==(Object other) =>
      other is WindowsAudioOutputDevice &&
      other.id == id &&
      other.name == name &&
      other.isHeadphone == isHeadphone &&
      other.isDefault == isDefault;

  @override
  int get hashCode => Object.hash(id, name, isHeadphone, isDefault);
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../application/voice_avatar_service.dart';

class VoiceActorLabel extends StatefulWidget {
  const VoiceActorLabel({
    super.key,
    required this.name,
    required this.child,
    this.aliases = const [],
    this.size = 24,
  });

  static const gap = 6.0;
  static const chipSize = 22.0;
  final String name;
  final List<String> aliases;
  final double size;
  final Widget child;

  @override
  State<VoiceActorLabel> createState() => _VoiceActorLabelState();
}

class _VoiceActorLabelState extends State<VoiceActorLabel> {
  static final _service = VoiceAvatarService();
  late Future<Uint8List?> _image = _service.load(widget.name, widget.aliases);

  @override
  void didUpdateWidget(VoiceActorLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.name != oldWidget.name ||
        !listEquals(widget.aliases, oldWidget.aliases)) {
      _image = _service.load(widget.name, widget.aliases);
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.name.trim();
    if (name.isEmpty) return widget.child;
    final size = widget.size;
    final placeholder = ColoredBox(
      color: Colors
          .primaries[name.runes.fold<int>(
            0,
            (a, b) => (31 * a + b) % Colors.primaries.length,
          )]
          .shade800,
      child: Center(
        child: Text(
          name.characters.first,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: Colors.white,
            fontSize: size * .56,
            height: 1,
          ),
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Center(
            // Keep the chip's 20dp content line and use 1dp of padding on each side.
            heightFactor: size == VoiceActorLabel.chipSize ? 20 / size : 1,
            widthFactor: 1,
            child: ClipOval(
              child: SizedBox.square(
                dimension: size,
                child: FutureBuilder<Uint8List?>(
                  key: ObjectKey(_image),
                  future: _image,
                  builder: (context, snapshot) {
                    final bytes = snapshot.data;
                    if (bytes == null) return placeholder;
                    return Image.memory(
                      bytes,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => placeholder,
                      frameBuilder: (_, child, frame, _) =>
                          frame == null ? placeholder : child,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: VoiceActorLabel.gap),
        Flexible(child: widget.child),
      ],
    );
  }
}

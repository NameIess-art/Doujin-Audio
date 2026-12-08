import 'package:flutter/material.dart';

import '../media/time_text_formatters.dart';

class DurationOverlay extends StatelessWidget {
  const DurationOverlay({super.key, required this.duration});

  static const _decoration = BoxDecoration(
    color: Color(0xA3000000),
    borderRadius: BorderRadius.all(Radius.circular(4)),
  );
  static const _padding = EdgeInsets.symmetric(horizontal: 4, vertical: 2);
  static const _textStyle = TextStyle(
    color: Colors.white,
    fontSize: 10,
    fontWeight: FontWeight.w600,
    height: 1.1,
  );

  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (duration <= Duration.zero) return const SizedBox.shrink();
    return DecoratedBox(
      decoration: _decoration,
      child: Padding(
        padding: _padding,
        child: Text(formatDurationCompact(duration), style: _textStyle),
      ),
    );
  }
}

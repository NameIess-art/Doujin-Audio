import 'package:flutter/material.dart';

TextSpan rjCodeSpan(String digits, {TextStyle? style, Color? markColor}) =>
    TextSpan(
      style: style,
      children: [
        TextSpan(
          text: 'RJ',
          style: TextStyle(color: markColor, fontWeight: FontWeight.w900),
        ),
        if (digits.isNotEmpty) TextSpan(text: digits),
      ],
    );

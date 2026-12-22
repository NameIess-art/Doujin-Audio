import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:characters/characters.dart';
import 'package:charset/charset.dart';
import 'package:flutter/foundation.dart' show immutable, listEquals;
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as paths;

import '../logging/app_log_service.dart';
import 'subtitle_parser.dart';

enum WorkTextEncoding {
  utf8('UTF-8'),
  utf16Le('UTF-16 LE'),
  utf16Be('UTF-16 BE'),
  shiftJis('Shift-JIS'),
  gbk('GBK');

  const WorkTextEncoding(this.label);
  final String label;
}

enum WorkDocType {
  text,
  markdown,
  pdf;

  static WorkDocType fromPath(String filePath) {
    final lower = filePath.toLowerCase();
    if (lower.endsWith('.md')) return WorkDocType.markdown;
    if (lower.endsWith('.pdf')) return WorkDocType.pdf;
    return WorkDocType.text;
  }
}

@immutable
class PreparedWorkText {
  PreparedWorkText({
    required this.encoding,
    required List<String> textBlocks,
    required List<md.Node> markdownNodes,
  }) : textBlocks = List.unmodifiable(textBlocks),
       markdownNodes = List.unmodifiable(markdownNodes);

  final WorkTextEncoding encoding;
  final List<String> textBlocks;
  final List<md.Node> markdownNodes;
  bool get isEmpty => textBlocks.isEmpty && markdownNodes.isEmpty;
}

PreparedWorkText prepareWorkText(
  (Uint8List, WorkDocType, WorkTextEncoding?) request,
) {
  final decoded = decodeWorkText(request.$1, overrideEncoding: request.$3);
  final text = decoded.text;
  if (request.$2 == WorkDocType.markdown) {
    // Parse the complete document so references and block syntax cross display boundaries.
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parseLines(const LineSplitter().convert(text));
    return PreparedWorkText(
      encoding: decoded.encoding,
      textBlocks: const [],
      markdownNodes: nodes,
    );
  }
  final blocks = <String>[];
  var start = 0;
  while (start < text.length) {
    var end = start + 16 * 1024;
    if (end >= text.length) {
      end = text.length;
    } else {
      // Prefer a nearby line ending, but bound single-line layout and searching
      // as well. A missing newline must not turn a whole script into one Text.
      final lookaheadEnd = (end + 1024).clamp(0, text.length);
      final newline = text.substring(end, lookaheadEnd).indexOf('\n');
      if (newline >= 0) end += newline + 1;
      if (end < text.length) {
        final boundary = CharacterRange.at(text, end);
        end = boundary.stringBeforeLength;
        // An exceptionally large single grapheme stays intact even when it
        // exceeds the normal block limit (for example, many combining marks).
        if (end <= start) end = text.length - boundary.stringAfterLength;
      }
    }
    blocks.add(text.substring(start, end));
    start = end;
  }
  return PreparedWorkText(
    encoding: decoded.encoding,
    textBlocks: blocks,
    markdownNodes: const [],
  );
}

@immutable
class WorkTextFile {
  const WorkTextFile({
    required this.name,
    required this.relativePath,
    required this.path,
    this.fallbackUrls = const [],
    this.fileSizeBytes,
  });

  final String name;
  final String relativePath;
  final String path;
  final List<String> fallbackUrls;
  final int? fileSizeBytes;

  WorkDocType get docType {
    final namedType = WorkDocType.fromPath(name);
    return namedType != WorkDocType.text
        ? namedType
        : WorkDocType.fromPath(path);
  }

  bool get isPdf => docType == WorkDocType.pdf;
  bool get isMarkdown => docType == WorkDocType.markdown;

  bool get isSubtitle {
    final extension = paths.extension(name).toLowerCase();
    // Plain TXT scripts are also accepted by the parser, but their extension
    // alone does not establish that a work contains subtitles.
    return extension != '.txt' &&
        supportedSubtitleExtensions.contains(extension);
  }

  String get displayName {
    final dotIndex = name.lastIndexOf('.');
    if (dotIndex > 0) {
      return name.substring(0, dotIndex);
    }
    return name;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkTextFile &&
          name == other.name &&
          relativePath == other.relativePath &&
          path == other.path &&
          fileSizeBytes == other.fileSizeBytes &&
          listEquals(fallbackUrls, other.fallbackUrls);

  @override
  int get hashCode => Object.hash(
    name,
    relativePath,
    path,
    fileSizeBytes,
    Object.hashAll(fallbackUrls),
  );
}

({String text, WorkTextEncoding encoding}) decodeWorkText(
  Uint8List bytes, {
  WorkTextEncoding? overrideEncoding,
}) {
  if (bytes.isEmpty) {
    return (text: '', encoding: overrideEncoding ?? WorkTextEncoding.utf8);
  }

  if (overrideEncoding != null) {
    final text = _decodeWithEncoding(bytes, overrideEncoding);
    return (text: text, encoding: overrideEncoding);
  }

  // 1. Check for UTF-8 BOM: 0xEF, 0xBB, 0xBF
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    final text = utf8.decode(bytes.sublist(3), allowMalformed: true);
    return (text: text, encoding: WorkTextEncoding.utf8);
  }

  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return (
      text: _decodeUtf16(bytes, littleEndian: true, start: 2),
      encoding: WorkTextEncoding.utf16Le,
    );
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return (
      text: _decodeUtf16(bytes, littleEndian: false, start: 2),
      encoding: WorkTextEncoding.utf16Be,
    );
  }

  // 2. Try strict UTF-8
  try {
    final text = utf8.decode(bytes, allowMalformed: false);
    return (text: text, encoding: WorkTextEncoding.utf8);
  } on FormatException {
    // Not valid UTF-8, proceed to Shift-JIS vs GBK
  }

  // 3. Detect between Shift-JIS and GBK
  final detected = Charset.detect(bytes, orders: [shiftJis, gbk]);
  if (detected == gbk) {
    return (
      text: _decodeWithEncoding(bytes, WorkTextEncoding.gbk),
      encoding: WorkTextEncoding.gbk,
    );
  } else if (detected == shiftJis) {
    return (
      text: _decodeWithEncoding(bytes, WorkTextEncoding.shiftJis),
      encoding: WorkTextEncoding.shiftJis,
    );
  }

  final canShiftJis = Charset.canDecode(shiftJis, bytes);
  final canGbk = Charset.canDecode(gbk, bytes);
  if (canShiftJis && !canGbk) {
    return (
      text: _decodeWithEncoding(bytes, WorkTextEncoding.shiftJis),
      encoding: WorkTextEncoding.shiftJis,
    );
  }
  if (canGbk && !canShiftJis) {
    return (
      text: _decodeWithEncoding(bytes, WorkTextEncoding.gbk),
      encoding: WorkTextEncoding.gbk,
    );
  }

  // Default fallback: Shift-JIS (standard for Japanese voice drama) -> GBK -> UTF-8
  try {
    final text = shiftJis.decode(bytes);
    return (text: text, encoding: WorkTextEncoding.shiftJis);
  } catch (_) {
    try {
      final text = gbk.decode(bytes);
      return (text: text, encoding: WorkTextEncoding.gbk);
    } catch (_) {
      return (
        text: utf8.decode(bytes, allowMalformed: true),
        encoding: WorkTextEncoding.utf8,
      );
    }
  }
}

String _decodeWithEncoding(Uint8List bytes, WorkTextEncoding encoding) {
  String stripBom(String value) =>
      value.startsWith('\uFEFF') ? value.substring(1) : value;
  try {
    switch (encoding) {
      case WorkTextEncoding.utf8:
        return stripBom(utf8.decode(bytes, allowMalformed: true));
      case WorkTextEncoding.utf16Le:
        return stripBom(_decodeUtf16(bytes, littleEndian: true, start: 0));
      case WorkTextEncoding.utf16Be:
        return stripBom(_decodeUtf16(bytes, littleEndian: false, start: 0));
      case WorkTextEncoding.shiftJis:
        return shiftJis.decode(bytes);
      case WorkTextEncoding.gbk:
        return gbk.decode(bytes);
    }
  } catch (_) {
    return stripBom(utf8.decode(bytes, allowMalformed: true));
  }
}

String _decodeUtf16(
  Uint8List bytes, {
  required bool littleEndian,
  required int start,
}) {
  final codeUnits = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    codeUnits.add(
      littleEndian
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1],
    );
  }
  return String.fromCharCodes(codeUnits);
}

final class WorkPdfSource {
  const WorkPdfSource(this.path, {Directory? scratch}) : _scratch = scratch;

  final String path;
  final Directory? _scratch;

  Future<void> release() async {
    final scratch = _scratch;
    if (scratch == null) return;
    try {
      await scratch.delete(recursive: true);
    } on FileSystemException catch (error, stackTrace) {
      AppLogService.warning(
        'remove_work_pdf_cache_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

final class WorkTextReadRequest {
  bool _cancelled = false;
  void Function()? abort;
  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    abort?.call();
    abort = null;
  }
}

final class WorkTextReadCancelled implements Exception {
  const WorkTextReadCancelled();
}

final class WorkTextDocumentTooLarge implements Exception {
  const WorkTextDocumentTooLarge(this.maxBytes);

  final int maxBytes;

  @override
  String toString() => 'Document exceeds the $maxBytes byte limit.';
}

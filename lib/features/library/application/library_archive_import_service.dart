import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show
        InputFileStream,
        InputMemoryStream,
        ZipDirectory,
        ZipFileHeader,
        getCrc32;
import 'package:charset/charset.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/media/audio_detail.dart';
import '../../../core/media/media_file_support.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';

class ArchiveImportCancelled implements Exception {
  const ArchiveImportCancelled();
}

enum ArchiveImportErrorCode {
  unsupportedFormat,
  unsupportedFeature,
  corruptArchive,
  emptyArchive,
  unsafePath,
  tooManyEntries,
  tooLarge,
  destinationUnavailable,
  ioError,
}

class ArchiveImportException implements Exception {
  const ArchiveImportException(this.code, [this.message = '']);
  final ArchiveImportErrorCode code;
  final String message;
  @override
  String toString() => 'ArchiveImportException(${code.name}: $message)';
}

class ArchiveImportCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class ArchiveImportProgress {
  const ArchiveImportProgress({
    required this.extractedFiles,
    required this.totalFiles,
    required this.extractedBytes,
    this.currentEntryName = '',
  });
  final int extractedFiles;
  final int totalFiles;
  final int extractedBytes;
  final String currentEntryName;
  double? get fraction =>
      totalFiles > 0 ? (extractedFiles / totalFiles).clamp(0.0, 1.0) : null;
}

class ArchiveImportResult {
  const ArchiveImportResult({
    required this.destinationRoot,
    required this.workFolderPath,
    required this.workFolderName,
    required this.extractedFileCount,
    required this.mediaFileCount,
    required this.totalBytes,
    this.detectedRjCode,
  });
  final String destinationRoot;
  final String workFolderPath;
  final String workFolderName;
  final int extractedFileCount;
  final int mediaFileCount;
  final int totalBytes;
  final String? detectedRjCode;
}

String decodeZipEntryNameBytes(
  Uint8List rawBytes, {
  required bool isUtf8FlagSet,
}) {
  try {
    return utf8.decode(rawBytes, allowMalformed: isUtf8FlagSet);
  } on FormatException {
    final detected = Charset.detect(rawBytes, orders: [shiftJis, gbk]);
    return detected == gbk ? gbk.decode(rawBytes) : shiftJis.decode(rawBytes);
  }
}

typedef ArchiveSafCopy =
    Future<bool> Function({
      required String sourcePath,
      required String folder,
      required String relativePath,
      required bool overwrite,
    });

class LibraryArchiveImportService {
  LibraryArchiveImportService({
    this.maxEntryCount = 5000,
    this.maxExpandedBytes = 16 * 1024 * 1024 * 1024,
    this.maxCentralDirectoryBytes = 16 * 1024 * 1024,
    this.maxEntryPathBytes = 1024,
    this.maxPathDepth = 32,
    Future<Directory> Function()? temporaryDirectory,
    ArchiveSafCopy? copyFileToSafFolder,
    Future<bool> Function(String path)? deleteSafPath,
    Future<bool> Function(String folderPath)? safPathExists,
  }) : _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _deleteSafPath =
           deleteSafPath ??
           FileCachePlatformGateway.instance.deleteDocumentPath,
       _safPathExists = safPathExists,
       _copy = copyFileToSafFolder;

  final int maxEntryCount;
  final int maxExpandedBytes;
  final int maxCentralDirectoryBytes;
  final int maxEntryPathBytes;
  final int maxPathDepth;
  final Future<bool> Function(String) _deleteSafPath;
  final Future<bool> Function(String)? _safPathExists;
  final Future<Directory> Function() _temporaryDirectory;
  final ArchiveSafCopy? _copy;

  Future<ArchiveImportResult> importZipArchive({
    required String archivePath,
    required String destinationRoot,
    ArchiveImportCancelToken? cancelToken,
    void Function(ArchiveImportProgress)? onProgress,
  }) async {
    _checkCancelled(cancelToken);
    if (path.extension(archivePath).toLowerCase() != '.zip') {
      throw const ArchiveImportException(
        ArchiveImportErrorCode.unsupportedFormat,
      );
    }
    final saf = PathMatcher.isContentUri(destinationRoot);
    if (destinationRoot.trim().isEmpty ||
        (saf && _copy == null && !Platform.isAndroid)) {
      throw const ArchiveImportException(
        ArchiveImportErrorCode.destinationUnavailable,
      );
    }
    try {
      final input = InputFileStream(_local(archivePath));
      try {
        final stem = path.basenameWithoutExtension(archivePath);
        final (name, files) = await _plan(input, stem, cancelToken);
        var folder = name;
        var target = '$destinationRoot::$folder';
        if (saf) {
          // Native copies can reuse existing directories. Never roll back an
          // unverified native folder. Custom stores without a probe retain
          // non-overwriting copies and must supply a fresh destination.
          final exists =
              _safPathExists ??
              (_copy == null
                  ? FileCachePlatformGateway.instance.documentPathExistence
                  : null);
          if (exists != null) {
            for (var suffix = 2; ; suffix++) {
              _checkCancelled(cancelToken);
              final occupied = await exists(target);
              if (occupied == null) {
                throw const ArchiveImportException(
                  ArchiveImportErrorCode.destinationUnavailable,
                );
              }
              if (!occupied) break;
              folder = '$name ($suffix)';
              target = '$destinationRoot::$folder';
            }
          }
        }
        _checkCancelled(cancelToken);
        final stage = await _createStage(destinationRoot, saf);
        var committed = false;
        var copiedAnyToSaf = false;
        try {
          var count = 0;
          var media = 0;
          var bytes = 0;
          for (final file in files.entries) {
            _checkCancelled(cancelToken);
            final relative = file.key;
            final output = File(
              _local(
                path.join(
                  stage.path,
                  saf ? 'entry' : relative.replaceAll('/', path.separator),
                ),
              ),
            );
            if (!saf) await output.parent.create(recursive: true);
            bytes += await _extract(
              input,
              file.value,
              output,
              maxExpandedBytes - bytes,
              cancelToken,
            );
            _checkCancelled(cancelToken);
            if (saf) {
              final copy =
                  _copy ?? FileCachePlatformGateway.instance.copyFileToFolder;
              if (!await copy(
                sourcePath: output.path,
                folder: destinationRoot,
                relativePath: '$folder/$relative',
                overwrite: false,
              )) {
                throw ArchiveImportException(
                  ArchiveImportErrorCode.ioError,
                  relative,
                );
              }
              copiedAnyToSaf = true;
              await output.delete();
            }
            if (isSupportedMediaFile(relative)) media++;
            count++;
            onProgress?.call(
              ArchiveImportProgress(
                extractedFiles: count,
                totalFiles: files.length,
                extractedBytes: bytes,
                currentEntryName: relative,
              ),
            );
          }
          _checkCancelled(cancelToken);
          if (!saf) {
            for (var suffix = 2; ; suffix++) {
              target = path.join(destinationRoot, folder);
              if (await FileSystemEntity.type(
                    _local(target),
                    followLinks: false,
                  ) ==
                  FileSystemEntityType.notFound) {
                break;
              }
              folder = '$name ($suffix)';
            }
            _checkCancelled(cancelToken);
            await stage.rename(_local(target));
            committed = true;
          }
          return ArchiveImportResult(
            destinationRoot: destinationRoot,
            workFolderPath: target,
            workFolderName: folder,
            extractedFileCount: count,
            mediaFileCount: media,
            totalBytes: bytes,
            detectedRjCode: AudioDetail.findRjCodeInText('$name $stem'),
          );
        } catch (_) {
          if (copiedAnyToSaf) {
            try {
              await _deleteSafPath(target);
            } catch (_) {
              // Preserve the original cancellation or extraction failure.
            }
          }
          rethrow;
        } finally {
          if (!committed) await stage.delete(recursive: true);
        }
      } finally {
        await input.close();
      }
    } on ArchiveImportException {
      rethrow;
    } on ArchiveImportCancelled {
      rethrow;
    } on RangeError catch (e) {
      throw ArchiveImportException(
        ArchiveImportErrorCode.corruptArchive,
        e.toString(),
      );
    } on FormatException catch (e) {
      throw ArchiveImportException(
        ArchiveImportErrorCode.corruptArchive,
        e.message,
      );
    } on Exception catch (e) {
      throw ArchiveImportException(
        ArchiveImportErrorCode.ioError,
        e.toString(),
      );
    }
  }

  Future<(String, Map<String, _Entry>)> _plan(
    InputFileStream input,
    String stem,
    ArchiveImportCancelToken? cancelToken,
  ) async {
    final entries = await _readDirectory(input, this, cancelToken);
    if (entries.isEmpty) {
      throw const ArchiveImportException(ArchiveImportErrorCode.emptyArchive);
    }
    final first = entries.first.parts.first;
    final flatten = entries.every(
      (e) => e.parts.length > 1 && e.parts.first == first,
    );
    final base = _sanitize(flatten ? first : stem);
    final name = base.isEmpty ? 'Imported Archive' : base;
    final files = <String, _Entry>{};
    final seen = <String>{};
    for (final entry in entries) {
      if (files.isNotEmpty && files.length % 128 == 0) {
        await Future<void>.delayed(Duration.zero);
        _checkCancelled(cancelToken);
      }
      final parts = entry.parts.skip(flatten ? 1 : 0).map(_sanitize).toList();
      final relative = parts.join('/');
      if (parts.contains('') || !seen.add(relative.toLowerCase())) {
        throw ArchiveImportException(
          ArchiveImportErrorCode.unsafePath,
          relative,
        );
      }
      files[relative] = entry;
    }
    return (name, files);
  }

  Future<Directory> _createStage(String root, bool saf) async {
    try {
      final parent = saf
          ? await _temporaryDirectory()
          : Directory(_local(root));
      await parent.create(recursive: true);
      return await parent.createTemp('.doujin_import_');
    } on Exception catch (e) {
      throw ArchiveImportException(
        ArchiveImportErrorCode.destinationUnavailable,
        e.toString(),
      );
    }
  }
}

String _local(String value) {
  if (!Platform.isWindows || value.startsWith(r'\\?\')) return value;
  final absolute = path.normalize(path.absolute(value));
  if (absolute.length < 220) return value;
  return absolute.startsWith(r'\\')
      ? r'\\?\UNC\' + absolute.substring(2)
      : r'\\?\' + absolute;
}

void _checkCancelled(ArchiveImportCancelToken? token) {
  if (token?.isCancelled == true) throw const ArchiveImportCancelled();
}

final _device = RegExp(
  r'^(con|prn|aux|nul|(?:com|lpt)[1-9\u00B9\u00B2\u00B3]) *(?:\.|$)',
  caseSensitive: false,
);
final _illegal = RegExp(r'[<>:"|?*\x00-\x1f/\\]');
final _trailing = RegExp(r'[. ]+$');

String _sanitize(String part) {
  final clean = part.replaceAll(_illegal, '_').replaceFirst(_trailing, '');
  return _device.hasMatch(clean) ? '_$clean' : clean;
}

const _junk = {'__macosx', '.ds_store', 'thumbs.db', 'desktop.ini'};

List<String> _parts(String name) {
  final normalized = name.replaceAll(r'\', '/');
  final parts = normalized
      .split('/')
      .where((p) => p.isNotEmpty && p != '.')
      .toList();
  if (normalized.startsWith('/') ||
      name.contains('\x00') ||
      parts.contains('..') ||
      (parts.isNotEmpty && RegExp(r'^[a-zA-Z]:').hasMatch(parts.first))) {
    throw ArchiveImportException(ArchiveImportErrorCode.unsafePath, name);
  }
  return parts;
}

typedef _Entry = ({
  List<String> parts,
  int method,
  int compressedSize,
  int size,
  int crc,
  int offset,
});

void _require(bool valid) {
  if (!valid) {
    throw const ArchiveImportException(ArchiveImportErrorCode.corruptArchive);
  }
}

void _checkZipFeatures(int flags, int method) {
  // AES uses method 99, even when the underlying compression is DEFLATE.
  if (flags & 1 != 0 || (method != 0 && method != 8)) {
    throw const ArchiveImportException(
      ArchiveImportErrorCode.unsupportedFeature,
    );
  }
}

// Bound the reverse scan to the EOCD and maximum ZIP comment. Reading headers
// individually preserves legacy filename bytes and limits metadata before inflate.
Future<List<_Entry>> _readDirectory(
  InputFileStream input,
  LibraryArchiveImportService limits,
  ArchiveImportCancelToken? token,
) async {
  final length = input.length;
  _require(length >= 22);
  final signature = input.readUint32();
  _require(signature == 0x04034b50 || signature == ZipDirectory.eocdSignature);
  final start = max(0, length - 22 - 0xffff);
  input.position = start;
  final tail = ByteData.sublistView(input.toUint8List());
  var end = tail.lengthInBytes - 22;
  while (end >= 0) {
    if (tail.getUint32(end, Endian.little) == ZipDirectory.eocdSignature &&
        end + 22 + tail.getUint16(end + 20, Endian.little) ==
            tail.lengthInBytes) {
      break;
    }
    end--;
  }
  _require(end >= 0);
  input.position = start + end + 4;
  _require(input.readUint32() == 0);
  var diskCount = input.readUint16();
  var count = input.readUint16();
  var size = input.readUint32();
  var offset = input.readUint32();
  var boundary = start + end;
  if (boundary >= 20) {
    input.position = boundary - 20;
    if (input.readUint32() == ZipDirectory.zip64EocdLocatorSignature) {
      _require(input.readUint32() == 0);
      final record = input.readUint64();
      _require(
        record >= 0 && record <= boundary - 76 && input.readUint32() == 1,
      );
      boundary = record;
      input.position = record;
      _require(input.readUint32() == ZipDirectory.zip64EocdSignature);
      input.skip(12);
      _require(input.readUint64() == 0);
      diskCount = input.readUint64();
      count = input.readUint64();
      size = input.readUint64();
      offset = input.readUint64();
    }
  }
  _require(
    count >= 0 &&
        count == diskCount &&
        size >= 0 &&
        offset >= 0 &&
        offset == boundary - size,
  );
  if (size > limits.maxCentralDirectoryBytes) {
    throw const ArchiveImportException(ArchiveImportErrorCode.tooLarge);
  }
  if (count > limits.maxEntryCount) {
    throw const ArchiveImportException(ArchiveImportErrorCode.tooManyEntries);
  }
  final entries = <_Entry>[];
  input.position = offset;
  for (var i = 0; i < count; i++) {
    if (i > 0 && i % 128 == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    _checkCancelled(token);
    final pos = input.position;
    _require(
      boundary - pos >= 46 && input.readUint32() == ZipFileHeader.signature,
    );
    input.skip(24);
    final nameLength = input.readUint16();
    if (nameLength > limits.maxEntryPathBytes) {
      throw const ArchiveImportException(ArchiveImportErrorCode.unsafePath);
    }
    final extraLength = input.readUint16();
    final commentLength = input.readUint16();
    final next = pos + 46 + nameLength + extraLength + commentLength;
    _require(nameLength > 0 && next <= boundary);
    input.position = pos + 4;
    final raw = input.readBytes(next - pos - 4).toUint8List();
    final bytes = Uint8List.sublistView(raw, 42, 42 + nameLength);
    final fields = ByteData.sublistView(raw);
    final flags = fields.getUint16(4, Endian.little);
    final method = fields.getUint16(6, Endian.little);
    _checkZipFeatures(flags, method);
    // A legacy Shift-JIS trail byte can be 0x5c. Check ambiguous separators
    // again after decoding, before flattening or discarding directory entries.
    final utf8Flag = flags & 0x800 != 0;
    var depth = 0;
    var inSegment = false;
    for (final byte in bytes) {
      final separator = byte == 0x2f || (utf8Flag && byte == 0x5c);
      if (!separator && !inSegment) depth++;
      if (byte == 0 || depth > limits.maxPathDepth) {
        throw const ArchiveImportException(ArchiveImportErrorCode.unsafePath);
      }
      inSegment = !separator;
    }
    final header = ZipFileHeader()..read(InputMemoryStream(raw));
    final name = decodeZipEntryNameBytes(bytes, isUtf8FlagSet: utf8Flag);
    final parts = _parts(name);
    if (parts.length > limits.maxPathDepth) {
      throw const ArchiveImportException(ArchiveImportErrorCode.unsafePath);
    }
    final attrs = header.externalFileAttributes;
    if (parts.isEmpty ||
        parts.any((p) => _junk.contains(p.toLowerCase())) ||
        name.endsWith('/') ||
        name.endsWith(r'\') ||
        attrs & 0x10 != 0 ||
        attrs >> 28 == 4) {
      continue;
    }
    final local = header.localHeaderOffset;
    _require(header.diskNumberStart == 0 && local >= 0 && local <= offset - 30);
    input.position = local;
    _require(input.readUint32() == 0x04034b50);
    input.skip(2);
    final localFlags = input.readUint16();
    final localMethod = input.readUint16();
    _checkZipFeatures(localFlags, localMethod);
    _require(localFlags == flags && localMethod == method);
    input.skip(16);
    final localNameLength = input.readUint16();
    final localExtraLength = input.readUint16();
    final data = local + 30 + localNameLength + localExtraLength;
    _require(
      localNameLength == nameLength &&
          header.compressedSize >= 0 &&
          header.compressedSize <= offset - data,
    );
    final localName = input.readBytes(nameLength).toUint8List();
    for (var j = 0; j < nameLength; j++) {
      _require(localName[j] == bytes[j]);
    }
    entries.add((
      parts: parts,
      method: header.compressionMethod,
      compressedSize: header.compressedSize,
      size: header.uncompressedSize,
      crc: header.crc32,
      offset: data,
    ));
    input.position = next;
  }
  _require(input.position == boundary);
  return entries;
}

Future<int> _extract(
  InputFileStream input,
  _Entry entry,
  File output,
  int remaining,
  ArchiveImportCancelToken? token,
) async {
  final deflated = entry.method == 8;
  Stream<List<int>> compressed() async* {
    input.position = entry.offset;
    var left = entry.compressedSize;
    while (left > 0) {
      _checkCancelled(token);
      // Bound even a high-ratio DEFLATE burst before the next async write.
      final chunk = input
          .readBytes(min(left, deflated ? 8192 : 65536))
          .toUint8List();
      _require(chunk.isNotEmpty);
      left -= chunk.length;
      yield chunk;
    }
  }

  final chunks = deflated
      ? ZLibDecoder(raw: true).bind(compressed())
      : compressed();
  var written = 0;
  var crc = 0;
  final sink = await output.open(mode: FileMode.write);
  try {
    await for (final chunk in chunks) {
      _checkCancelled(token);
      if (chunk.length > remaining - written) {
        throw const ArchiveImportException(ArchiveImportErrorCode.tooLarge);
      }
      await sink.writeFrom(chunk);
      crc = getCrc32(chunk, crc);
      written += chunk.length;
    }
    _require(written == entry.size && crc == entry.crc);
    return written;
  } finally {
    await sink.close();
  }
}

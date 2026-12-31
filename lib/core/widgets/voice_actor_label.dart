import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'scroll_activity_gate.dart';
import 'page_header_inset.dart';
import '../media/voice_avatar_service.dart';

class VoiceActorLabel extends StatefulWidget {
  const VoiceActorLabel({
    super.key,
    required this.name,
    required this.child,
    this.aliases = const [],
    this.catalogKey,
    this.size = 24,
    this.catalog,
  });

  static const gap = 6.0;
  static const chipSize = 22.0;
  static const catalogSize = 20.0;
  final VoiceAvatarCatalog? catalog;
  final String? catalogKey;
  String? get asmrOneId => catalogKey?.startsWith('online:') == true
      ? catalogKey!.substring('online:'.length)
      : null;
  String get portraitKey =>
      VerifiedVoiceProfile.resolve(name, asmrOneId)?.id ?? catalogKey ?? name;
  final String name;
  final List<String> aliases;
  final double size;
  final Widget child;

  @override
  State<VoiceActorLabel> createState() => _VoiceActorLabelState();
}

/// One queue per editor. Only mounted, visible labels compete for network slots.
class VoiceAvatarCatalog {
  VoiceAvatarCatalog({VoiceAvatarService? service})
    : _service = service ?? _VoiceActorLabelState._service;

  final VoiceAvatarService _service;
  // Reuse the same byte identity for Flutter's image cache. Bound encoded
  // portraits to 4 MiB per editor even if the upstream returns large images.
  static const _maxEntries = 128;
  static const _maxEntryBytes = 32 * 1024;
  final _recent = <String, Uint8List>{};

  Uint8List? _cached(String name) {
    final bytes = _recent.remove(name);
    if (bytes != null) _recent[name] = bytes;
    return bytes;
  }

  void _remember(String name, Uint8List bytes) {
    if (bytes.length > _maxEntryBytes || _disposed) return;
    if (_recent.length >= _maxEntries) _recent.remove(_recent.keys.first);
    _recent[name] = bytes;
  }

  final _waiting = <_VoiceActorLabelState>{};
  final _ready = <_VoiceActorLabelState>{};
  ValueListenable<bool>? _scrolling;
  Timer? _search;
  bool _scheduled = false;
  bool _disposed = false;
  int _active = 0;

  bool get _idle => !_disposed && _scrolling?.value != true && _search == null;

  void searchChanged() {
    _search?.cancel();
    _search = Timer(const Duration(milliseconds: 150), () {
      _search = null;
      _schedule();
    });
  }

  void _register(_VoiceActorLabelState label) {
    if (_disposed) return;
    if (_scrolling == null) {
      _scrolling = ScrollActivityGate.scrollingListenableOf(label.context);
      _scrolling?.addListener(_schedule);
    }
    _waiting.add(label);
    _schedule();
  }

  void _schedule() {
    if (!_idle || _scheduled || (_waiting.isEmpty && _ready.isEmpty)) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_idle) return;
      for (final label in _waiting.toList()) {
        if (label._visible) {
          _waiting.remove(label);
          _ready.add(label);
        }
      }
      _drain();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _drain() {
    while (_idle && _active < 3 && _ready.isNotEmpty) {
      final label = _ready.first;
      _ready.remove(label);
      if (!label._visible) {
        _waiting.add(label);
        continue;
      }
      _active++;
      unawaited(
        label._read(cacheOnly: false).whenComplete(() {
          _active--;
          _drain();
        }),
      );
    }
  }

  void _remove(_VoiceActorLabelState label) {
    _waiting.remove(label);
    _ready.remove(label);
  }

  void dispose() {
    _disposed = true;
    _search?.cancel();
    _scrolling?.removeListener(_schedule);
    _waiting.clear();
    _ready.clear();
    _recent.clear();
  }
}

class _VoiceActorLabelState extends State<VoiceActorLabel> {
  static final _service = VoiceAvatarService();
  Uint8List? _bytes;
  int _generation = 0;
  double _inset = 0;

  bool get _visible {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return true;
    final y = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    return y + box.size.height > _inset && y < viewport.paintBounds.bottom;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.catalog != null) {
      _inset = PageHeaderInset.of(context);
      MediaQuery.sizeOf(context);
      widget.catalog!._schedule();
    }
    if (_generation == 0) _start();
  }

  void _start() {
    _generation++;
    final catalog = widget.catalog;
    _bytes = catalog?._cached(widget.portraitKey);
    if (_bytes != null) return;
    // A disk hit must not wait behind unrelated slow network lookups.
    unawaited(_read(cacheOnly: catalog != null));
  }

  Future<void> _read({required bool cacheOnly}) async {
    final generation = _generation;
    final catalog = widget.catalog;
    bool current() => mounted && generation == _generation;
    bool allowed() => current() && catalog!._idle && _visible;
    final bytes = await (catalog?._service ?? _service).lookup(
      widget.name,
      widget.aliases,
      asmrOneId: widget.asmrOneId,
      cacheOnly: cacheOnly,
      canFetch: catalog == null || cacheOnly ? null : allowed,
    );
    if (!current()) return;
    if (bytes == null) {
      if (catalog != null && (cacheOnly || !allowed())) catalog._register(this);
      return;
    }
    catalog?._remember(widget.portraitKey, bytes);
    setState(() => _bytes = bytes);
  }

  @override
  void didUpdateWidget(VoiceActorLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.catalogKey != oldWidget.catalogKey ||
        widget.name != oldWidget.name ||
        widget.catalog != oldWidget.catalog ||
        !listEquals(widget.aliases, oldWidget.aliases)) {
      oldWidget.catalog?._remove(this);
      _start();
    }
  }

  @override
  void dispose() {
    widget.catalog?._remove(this);
    super.dispose();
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
            child: SizedBox.square(
              dimension: size,
              child: ClipOval(
                child: _bytes == null
                    ? placeholder
                    : Image.memory(
                        _bytes!,
                        cacheWidth:
                            (size * MediaQuery.devicePixelRatioOf(context))
                                .ceil(),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => placeholder,
                        frameBuilder: (_, child, frame, _) =>
                            frame == null ? placeholder : child,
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

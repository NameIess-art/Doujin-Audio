part of 'floating_playback_panel.dart';

typedef _MenuRow = ({
  String label,
  String number,
  String duration,
  bool playing,
});

class _FloatingMenu extends StatefulWidget {
  const _FloatingMenu({
    required this.title,
    required this.countLabel,
    required this.backLabel,
    required this.count,
    required this.selected,
    required this.close,
    required this.onPick,
    required this.row,
  });
  final String title, countLabel, backLabel;
  final int count, selected;
  final VoidCallback close;
  final ValueChanged<int> onPick;
  final _MenuRow Function(int) row;
  @override
  State<_FloatingMenu> createState() => _FloatingMenuState();
}

class _FloatingMenuState extends State<_FloatingMenu> {
  late int _cursor = math.max(0, widget.selected);
  late final _scroll = ScrollController(
    initialScrollOffset:
        math.max(0, math.min(_cursor - 1, widget.count - 3)) * 32.0,
  );
  final _focus = FocusNode();
  bool _keyboard = false;

  @override
  void initState() {
    super.initState();
    _focus.requestFocus();
  }

  @override
  void didUpdateWidget(_FloatingMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    _cursor = math.max(0, math.min(_cursor, widget.count - 1));
  }

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return MouseRegion(
      onHover: (_) {
        if (_keyboard) {
          setState(() => _keyboard = false);
        }
      },
      child: Focus(
        focusNode: _focus,
        onKeyEvent: (node, event) {
          if (widget.count <= 0 || event is KeyUpEvent) {
            return KeyEventResult.ignored;
          }
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.space) {
            widget.onPick(_cursor);
            return KeyEventResult.handled;
          }
          if (key != LogicalKeyboardKey.arrowDown &&
              key != LogicalKeyboardKey.arrowUp) {
            return KeyEventResult.ignored;
          }
          setState(() {
            _keyboard = true;
            _cursor = (_cursor + (key == LogicalKeyboardKey.arrowDown ? 1 : -1))
                .clamp(0, widget.count - 1);
          });
          if (_scroll.hasClients) {
            _scroll.jumpTo(
              (_cursor * 32.0 - 32).clamp(
                0.0,
                _scroll.position.maxScrollExtent,
              ),
            );
          }
          return KeyEventResult.handled;
        },
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  _FloatingControl(
                    label: widget.backLabel,
                    icon: Icons.chevron_left_rounded,
                    onPressed: widget.close,
                  ),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _floatingTitleStyle(colors),
                    ),
                  ),
                  Text(widget.countLabel, style: _floatingTimeStyle(colors)),
                ],
              ),
            ),
            Divider(
              height: 1,
              indent: 16,
              endIndent: 16,
              color: colors.outlineVariant.withValues(alpha: .55),
            ),
            Expanded(
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(scrollbars: false),
                child: DragOnlyScrollbar(
                  controller: _scroll,
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    itemExtent: 32,
                    itemCount: widget.count,
                    itemBuilder: (context, index) {
                      final row = widget.row(index);
                      final selected = widget.selected == index;
                      final focused = _keyboard && index == _cursor;
                      final ink = selected
                          ? colors.primary
                          : colors.onSurfaceVariant;
                      final radius = BorderRadius.circular(10);
                      return Semantics(
                        selected: selected,
                        child: Material(
                          color: selected
                              ? colors.primary.withValues(alpha: .12)
                              : Colors.transparent,
                          shape: RoundedRectangleBorder(
                            borderRadius: radius,
                            side: focused
                                ? BorderSide(
                                    color: colors.primary,
                                    width: MediaQuery.highContrastOf(context)
                                        ? 2
                                        : 1,
                                  )
                                : BorderSide.none,
                          ),
                          child: AppEntryInkWell(
                            canRequestFocus: false,
                            borderRadius: radius,
                            onTap: () => widget.onPick(index),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 26,
                                    child: row.playing
                                        ? Icon(
                                            Icons.equalizer_rounded,
                                            size: 17,
                                            color: colors.primary,
                                          )
                                        : row.number.isEmpty
                                        ? Icon(
                                            Icons.music_note_rounded,
                                            size: 16,
                                            color: ink,
                                          )
                                        : FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Text(
                                              row.number,
                                              style: _floatingTimeStyle(colors),
                                            ),
                                          ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      row.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: selected
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                        color: selected
                                            ? ink
                                            : colors.onSurface,
                                      ),
                                    ),
                                  ),
                                  if (row.duration.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: Text(
                                        row.duration,
                                        style: _floatingTimeStyle(colors),
                                      ),
                                    ),
                                  if (selected && row.number.isEmpty)
                                    Icon(
                                      Icons.check_rounded,
                                      color: ink,
                                      size: 16,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

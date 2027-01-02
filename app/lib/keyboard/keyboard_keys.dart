import 'package:flutter/material.dart';

import '../models/engine.dart';
import '../models/layout.dart';
import 'keyboard_controller.dart';
import 'syllable_hint.dart';

class KeyboardKeycap extends StatelessWidget {
  const KeyboardKeycap({
    super.key,
    required this.controller,
    required this.color,
    required this.pressed,
    required this.child,
    this.outlined = false,
  });

  final KeyboardController controller;
  final Color color;
  final bool pressed;
  final bool outlined;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final fb = controller.settings.feedback;
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: fb.keyGapHorizontalDp,
        vertical: fb.keyGapVerticalDp,
      ),
      decoration: BoxDecoration(
        color: pressed ? p.keyPressed : color,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
        border: fb.keyBorderStroke || outlined
            ? Border.all(color: p.keyShadow.withValues(alpha: 0.65), width: 0.9)
            : null,
        boxShadow: pressed || p.elevationDp == 0
            ? null
            : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))],
      ),
      child: child,
    );
  }
}

class KeyboardSidebar extends StatelessWidget {
  const KeyboardSidebar(this.controller, {
    super.key,
    required this.visibleRows,
    this.items = const [],
  });

  final KeyboardController controller;
  final int visibleRows;
  final List<KeyBubbleItem> items;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final syllables = c.snapshot.possibleSyllables;
    final showSyllables = c.kind == KeyboardKind.t9 && syllables.isNotEmpty;
    final entries = showSyllables
        ? [
            for (final (i, s) in syllables.indexed)
              KeyBubbleItem(s.syllable, KeyAction.input('select_possible_syllable', {'index': i})),
          ]
        : items;
    final fb = c.settings.feedback;
    return _ScrollableSidebar(
      key: ValueKey((c.kind, showSyllables, showSyllables ? c.snapshot.t9SyllableSlotKey : '')),
      palette: c.palette,
      margin: EdgeInsets.symmetric(
        horizontal: fb.keyGapHorizontalDp,
        vertical: fb.keyGapVerticalDp,
      ),
      visibleRows: visibleRows,
      items: entries,
      isSymbolCategory: c.kind == KeyboardKind.symbol || c.kind == KeyboardKind.emoji,
      selectedCategory: c.activeCategory,
      syllables: showSyllables ? syllables : const [],
      inferred: showSyllables ? c.snapshot.inferredT9Syllable : null,
      onDispatch: c.dispatch,
    );
  }
}

class _ScrollableSidebar extends StatefulWidget {
  final ThemePalette palette;
  final EdgeInsets margin;
  final int visibleRows;
  final List<KeyBubbleItem> items;
  final bool isSymbolCategory;
  final int selectedCategory;
  final List<PossibleSyllable> syllables;
  final String? inferred;
  final ValueChanged<KeyAction> onDispatch;

  const _ScrollableSidebar({
    super.key,
    required this.palette,
    required this.margin,
    required this.visibleRows,
    required this.items,
    required this.isSymbolCategory,
    required this.selectedCategory,
    required this.syllables,
    required this.inferred,
    required this.onDispatch,
  });

  @override
  State<_ScrollableSidebar> createState() => _ScrollableSidebarState();
}

class _ScrollableSidebarState extends State<_ScrollableSidebar> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final items = widget.items;
    return Container(
      margin: widget.margin,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: p.functionKeyBg,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
      ),
      child: RawScrollbar(
        controller: _scrollController,
        thumbVisibility: items.length > widget.visibleRows,
        thickness: 2.5,
        radius: const Radius.circular(2),
        mainAxisMargin: 10,
        crossAxisMargin: 2.5,
        thumbColor: p.hintText.withValues(alpha: 0.48),
        child: LayoutBuilder(
          builder: (_, box) => ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.zero,
            physics: const ClampingScrollPhysics(),
            itemExtent: box.maxHeight / widget.visibleRows,
            itemCount: items.length,
            itemBuilder: (_, i) {
              final isSyllableSelected =
                  i < widget.syllables.length && widget.syllables[i].selected;
              final selected =
                  (items[i].action.type == 'select_category' && i == widget.selectedCategory) ||
                      isSyllableSelected;
              final inferred = widget.inferred == items[i].label;
              return Semantics(
                selected: selected,
                hint: inferred ? '当前推断读音' : isSyllableSelected ? '已锁定读音' : null,
                child: InkWell(
                  onTap: () => widget.onDispatch(items[i].action),
                  child: Container(
                    key: inferred ? const Key('t9_inferred') :
                        isSyllableSelected ? const Key('t9_locked') : null,
                    decoration: BoxDecoration(
                      color: isSyllableSelected ? p.accent :
                          selected ? p.keyBg : Colors.transparent,
                      border: inferred ? Border(left: BorderSide(color: p.accent, width: 3)) : null,
                    ),
                    alignment: Alignment.center,
                    padding: EdgeInsets.only(left: inferred ? 1 : 4, right: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        items[i].label,
                        style: TextStyle(
                          color: isSyllableSelected ? p.accentText : p.keyText,
                          fontSize: widget.isSymbolCategory ? 14 : 18.5,
                          fontWeight: selected || inferred ? FontWeight.w700 : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

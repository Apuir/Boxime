import 'package:flutter/material.dart';

import '../models/layout.dart';

/// Keep filtering inside the IME independent of a host InputConnection.
class ClipboardFilters extends StatelessWidget {
  const ClipboardFilters({
    super.key,
    required this.groups,
    required this.selected,
    required this.onSelect,
    this.palette,
  });

  final List<String> groups;
  final String? selected;
  final ValueChanged<String?> onSelect;
  final ThemePalette? palette;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: palette == null ? 44 : 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: groups.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (_, i) {
          final value = i == 0 ? null : groups[i - 1];
          final label = switch (value) {
            null => '全部',
            '' => '未分组',
            '全部' || '未分组' => '#$value',
            _ => value,
          };
          final active = value == selected;
          return Semantics(
            selected: active,
            button: true,
            child: Material(
              color: active
                  ? palette?.accent ?? colors.primaryContainer
                  : palette?.functionKeyBg ?? colors.surfaceContainer,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => onSelect(value),
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    maxWidth: 152,
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: palette == null ? 12 : 8,
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: palette == null ? 14 : 13,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        color: active
                            ? palette?.accentText ?? colors.onPrimaryContainer
                            : palette?.keyText ?? colors.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

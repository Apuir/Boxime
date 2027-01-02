import 'dart:async';

import 'package:flutter/material.dart';

import '../models/engine.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';
import 'keyboard_keys.dart';
import 'tool_metadata.dart';

/// Compact left-aligned composing strip floating directly above the candidate bar.
/// Reserves fixed vertical height (transparent when idle or on Symbol/Number
/// panels) so keys never jump vertically on the first keypress.
class PreeditStrip extends StatelessWidget {
  final KeyboardController controller;
  static const height = 28.0;

  const PreeditStrip(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final preedit = controller.isComposingLayout && !controller.passwordField
        ? controller.snapshot.preedit : '';
    if (preedit.isEmpty) return const SizedBox(height: height);
    final p = controller.palette;
    final frame = controller.snapshot;
    final head = frame.candidates.firstOrNull;
    final parts = preedit.split("'");
    final editable = !controller.expanded &&
        parts.length > 1 && head != null && head.pinyin == preedit &&
        head.consumedLen == frame.rawInput.length &&
        head.text.runes.length == parts.length &&
        RegExp(r'^[㐀-鿿]+$').hasMatch(head.text);

    return SizedBox(
      height: height,
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Container(
          margin: const EdgeInsets.only(left: 8, bottom: 3, right: 8),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 3),
          decoration: BoxDecoration(
            color: p.keyBg,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: p.keyShadow.withValues(alpha: 0.35), width: 0.7),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 6,
                offset: const Offset(0, 1.5),
              ),
            ],
          ),
          child: editable ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < parts.length; i++) ...[
                if (i > 0) Text("'", style: TextStyle(color: p.accent)),
                GestureDetector(
                  key: ValueKey('edit_syllable_$i'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (_) => controller.freezeCandidateOrder(),
                  onTap: () => controller.input({'kind': 'edit_syllable', 'index': i}),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: FittedBox(fit: BoxFit.scaleDown, child: Text(
                      parts[i],
                      semanticsLabel: '改词 ${parts[i]}',
                      style: TextStyle(color: p.keyText, fontWeight: FontWeight.w600, fontSize: 14),
                    )),
                  ),
                ),
              ],
            ]),
          ) : Text.rich(
            TextSpan(
              children: [
                for (var i = 0; i < parts.length; i++) ...[
                  if (i > 0)
                    TextSpan(
                      text: "'",
                      style: TextStyle(color: p.accent, fontWeight: FontWeight.w700),
                    ),
                  TextSpan(
                    text: parts[i],
                    style: TextStyle(color: p.keyText, fontWeight: FontWeight.w600),
                  ),
                ],
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, height: 1.15, letterSpacing: 0.25),
          ),
        ),
      ),
    );
  }
}

class CandidateBar extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  final double barHeight;
  static const height = 52.0;

  const CandidateBar(
    this.controller, {
    super.key,
    this.showTelemetry = false,
    this.barHeight = height,
  });

  @override
  State<CandidateBar> createState() => _CandidateBarState();
}

class _CandidateBarState extends State<CandidateBar> {
  bool _requested = false;
  KeyboardController get c => widget.controller;

  bool _scroll(ScrollNotification event) {
    if (event is ScrollStartNotification) {
      c.freezeCandidateOrder();
      _requested = false;
    }
    if (event is OverscrollNotification &&
        event.overscroll > 0 &&
        !_requested &&
        c.snapshot.hasMoreSingles) {
      _requested = true;
      c.input({'kind': 'load_more_singles'});
    }
    return false;
  }

  Widget _candidate(int index) {
    final candidate = c.snapshot.candidates[index];
    final p = c.palette;
    final behavior = c.settings.inputBehavior;
    final choosing = c.snapshot.backendTag == 'revising';
    final annotation = !choosing && behavior.showCandidateComment
        ? (candidate.comment?.isNotEmpty == true ? candidate.comment : candidate.pinyin)
        : null;
    var label = choosing ? candidate.comment ?? candidate.text : candidate.text;
    if (!c.expanded && !choosing && index > 0 && label.length >= 6) {
      final head = c.snapshot.candidates.first.text.characters;
      final chars = label.characters;
      final common = head.iterator;
      final shared = chars.takeWhile((ch) => common.moveNext() && common.current == ch).length;
      if (shared >= 4 && shared < chars.length) label = '…${chars.skip(shared - 1)}';
    }
    final displayText = behavior.showCandidateIndex ? '${index + 1}. $label' : label;
    final hasNote = annotation != null && annotation.isNotEmpty;
    final fontSize = candidate.kind == 'emoji' ? 22.0 : behavior.candidateFontSizeSp;
    final text = Text(
      displayText,
      semanticsLabel: candidate.text,
      style: TextStyle(
        fontSize: hasNote ? fontSize * 0.9 : fontSize,
        fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
        color: p.keyText,
        height: hasNote ? 1.05 : null,
      ),
    );
    final content = hasNote
        ? Column(mainAxisSize: MainAxisSize.min, children: [
            text,
            Text(annotation, style: TextStyle(fontSize: 10, color: p.hintText, height: 1)),
          ])
        : text;
    void select() => c.dispatch(KeyAction.input('select_candidate', {'index': index}));
    final longPress = choosing ? null : () => c.openCandidateActions(index);
    final radius = BorderRadius.circular(11);
    return Listener(
      key: ValueKey((c.snapshot.generation, candidate.id, candidate.text)),
      onPointerDown: (_) => c.freezeCandidateOrder(),
      child: c.expanded
          ? _PanelKey(
              controller: c,
              color: p.keyBg,
              outlined: behavior.showCandidateBorder,
              onTap: select,
              onLongPress: longPress,
              child: content,
            )
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
              child: Material(
                color: index == 0 ? p.keyBg : p.functionKeyBg.withValues(alpha: 0.85),
                borderRadius: radius,
                child: InkWell(
                  borderRadius: radius,
                  onTap: select,
                  onLongPress: longPress,
                  child: Container(
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minWidth: 42),
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    decoration: BoxDecoration(
                      borderRadius: radius,
                      border: behavior.showCandidateBorder
                          ? Border.all(color: p.keyShadow.withValues(alpha: 0.45), width: 0.8)
                          : null,
                    ),
                    child: FittedBox(fit: BoxFit.scaleDown, child: content),
                  ),
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bh = widget.barHeight;
    final vPad = bh < 48 ? 3.0 : 6.0;
    if (c.converting) {
      final choices = c.conversions;
      return SizedBox(
        height: bh,
        child: Row(children: [
          _ToolIcon(palette: c.palette,
            icon: c.kind == KeyboardKind.number ? Icons.abc : Icons.pin_outlined,
            tooltip: c.kind == KeyboardKind.number ? '输入字母' : '输入数字',
            onTap: () => c.switchLayout(
              c.kind == KeyboardKind.number ? KeyboardKind.qwerty : KeyboardKind.number,
              preserveLanguage: true, pushHistory: false,
            )),
          Expanded(child: choices.isEmpty
            ? Text('输入算式、单位、金额或 date', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color:c.palette.keyText,fontSize:13))
            : ListView.separated(scrollDirection: Axis.horizontal,
                key: ValueKey(choices.last), itemCount:choices.length,
                separatorBuilder: (_,_) => const SizedBox(width: 6),
                itemBuilder: (_,i) => TextButton(
                  onPressed: ()=>c.finishConversion(choices[i]),
                  child:Text(choices[i],style:TextStyle(
                    color: c.palette.keyText, fontWeight: i==0?FontWeight.w700:FontWeight.w400,
                    fontSize:17,
                  )),
                ))),
          _ToolIcon(palette: c.palette, icon: Icons.close_rounded, tooltip: '取消转换',
              onTap: () => c.finishConversion()),
        ]),
      );
    }
    if (c.passwordField && c.kind != KeyboardKind.symbol && c.kind != KeyboardKind.emoji) {
      return SizedBox(
        height: bh,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(Icons.lock_outline_rounded, size: 18, color: c.palette.hintText),
              const SizedBox(width: 6),
              Expanded(
                child: Text('密码输入', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: c.palette.keyText)),
              ),
              _ToolIcon(
                key: const Key('toolbar_dismiss_btn'),
                palette: c.palette,
                icon: Icons.keyboard_hide_outlined,
                tooltip: '收起键盘',
                onTap: () => c.executeTool(BoximeToolId.dismiss),
              ),
            ],
          ),
        ),
      );
    }
    if (c.overlay == KeyboardOverlay.toolDrawer) {
      return _ToolDrawerHeader(c, barHeight: bh);
    }
    if (c.overlay == KeyboardOverlay.toolbarCustomize) {
      return _ToolbarCustomizeHeader(c, barHeight: bh);
    }
    if (c.overlay == KeyboardOverlay.themePicker) {
      return _ThemePickerHeader(c, barHeight: bh);
    }
    if (c.overlay == KeyboardOverlay.clipboardPanel || c.overlay == KeyboardOverlay.phrasePanel) {
      return _ClipboardPhraseHeader(c, barHeight: bh);
    }
    if (c.overlay == KeyboardOverlay.textEditPanel) {
      return _TextEditHeader(c, barHeight: bh);
    }
    if (c.overlay == KeyboardOverlay.voiceOverlay) {
      return _VoiceHeader(c, barHeight: bh);
    }
    if (c.overlay == KeyboardOverlay.none &&
        c.snapshot.rawInput.isEmpty &&
        c.handwritingCandidates.isEmpty &&
        (c.activeSmsCode != null || c.quickPaste != null)) {
      return SizedBox(
        height: bh,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: vPad, horizontal: 7),
          child: _shortcutRow(c.palette),
        ),
      );
    }
    if (c.kind == KeyboardKind.symbol || c.kind == KeyboardKind.emoji) {
      return _SymbolToolbar(c, barHeight: bh);
    }
    if (c.kind == KeyboardKind.handwriting && c.handwritingCandidates.isNotEmpty) {
      return SizedBox(
        height: bh,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: vPad, horizontal: 7),
          child: _handwritingCandidateRow(c.palette),
        ),
      );
    }
    final s = c.snapshot;
    final p = c.palette;
    final count = c.isComposingLayout ? s.candidates.length : 0;
    const physics = AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics());
    if (c.expanded && count > 0) {
      return _ExpandedCandidatePanel(
        controller: c,
        candidate: _candidate,
        onLoadMore: () {
          if (c.snapshot.hasMoreSingles) {
            c.input({'kind': 'load_more_singles'});
          }
        },
      );
    }
    return SizedBox(
      height: bh,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: vPad, horizontal: 7),
        child: count > 0 ? _composingRow(count, physics) : _idleToolbar(p),
      ),
    );
  }

  Widget _handwritingCandidateRow(ThemePalette p) {
    final items = c.handwritingCandidates;
    final behavior = c.settings.inputBehavior;
    return Row(
      key: const Key('handwriting_candidate_row'),
      children: [
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.zero,
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 4),
            itemBuilder: (_, i) {
              final item = items[i];
              final hasPinyin = item.pinyin.isNotEmpty;
              final chipRadius = BorderRadius.circular(11);
              return Material(
                color: i == 0 ? p.keyBg : p.functionKeyBg.withValues(alpha: 0.85),
                borderRadius: chipRadius,
                child: InkWell(
                  key: Key('hw_cand_$i'),
                  onTap: () => c.commitHandwritingCandidate(i),
                  borderRadius: chipRadius,
                  child: Container(
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minWidth: 48),
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 2),
                    decoration: BoxDecoration(
                      borderRadius: chipRadius,
                      border: behavior.showCandidateBorder
                          ? Border.all(color: p.keyShadow.withValues(alpha: 0.45), width: 0.8)
                          : null,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: hasPinyin
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  item.pinyin,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: i == 0 ? p.accent : p.hintText,
                                    fontWeight: FontWeight.w600,
                                    height: 1.0,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  item.text,
                                  style: TextStyle(
                                    fontSize: behavior.candidateFontSizeSp * 0.94,
                                    fontWeight: i == 0 ? FontWeight.w600 : FontWeight.w400,
                                    color: p.keyText,
                                    height: 1.08,
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              item.text,
                              style: TextStyle(
                                fontSize: behavior.candidateFontSizeSp,
                                fontWeight: i == 0 ? FontWeight.w600 : FontWeight.w400,
                                color: p.keyText,
                              ),
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Container(
          width: 1,
          height: 20,
          margin: const EdgeInsets.symmetric(horizontal: 5),
          color: p.hintText.withValues(alpha: 0.22),
        ),
        _BarCircleButton(
          key: const Key('hw_clear_candidates_btn'),
          palette: p,
          icon: Icons.close_rounded,
          tooltip: '清空笔迹与候选',
          onTap: c.clearHandwriting,
        ),
      ],
    );
  }

  Widget _composingRow(int count, ScrollPhysics physics) {
    final s = c.snapshot;
    final p = c.palette;
    final target = c.actionCandidate;
    if (target != null) {
      return _CandidateActions(c, target);
    }
    final isPredictionBar = s.rawInput.isEmpty && count > 0;
    return Row(children: [
      Expanded(
        child: !c.expanded
            ? NotificationListener<ScrollNotification>(
                onNotification: _scroll,
                child: ListView.builder(
                  key: ValueKey((s.rawInput, s.backendTag == 'revising' ? s.generation : 0)),
                  padding: EdgeInsets.zero,
                  physics: physics,
                  scrollDirection: Axis.horizontal,
                  itemCount: count,
                  itemBuilder: (_, i) => _candidate(i),
                ),
              )
            : Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '  候选词 ($count)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.hintText, fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ),
      ),
      if (widget.showTelemetry)
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text('F0 ${c.fastUs} µs', style: TextStyle(fontSize: 11, color: p.hintText)),
        ),
      if (widget.showTelemetry && s.stage == 'ai_refined_frame1')
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          margin: const EdgeInsets.only(left: 4),
          decoration: BoxDecoration(
            color: p.accent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            'F1 AI',
            style: TextStyle(color: p.accentText, fontSize: 11, fontWeight: FontWeight.bold),
          ),
        ),
      Container(
        width: 1,
        height: 20,
        margin: const EdgeInsets.symmetric(horizontal: 5),
        color: p.hintText.withValues(alpha: 0.22),
      ),
      if (s.backendTag == 'revising' || s.backendTag == 'revised')
        _BarCircleButton(
          palette: p,
          icon: Icons.undo_rounded,
          tooltip: s.backendTag == 'revising' ? '取消改词' : '撤销改词',
          onTap: () => c.input({'kind': 'undo_revision'}),
        )
      else if (isPredictionBar && !c.expanded)
        _BarCircleButton(
          key: const Key('prediction_dismiss_btn'),
          palette: p,
          icon: Icons.close_rounded,
          tooltip: '关闭联想并显示工具栏',
          onTap: c.dismissPredictions,
        )
      else
        _BarCircleButton(
          key: const Key('candidate_expand_btn'),
          palette: p,
          icon: c.expanded ? Icons.expand_less : Icons.expand_more,
          tooltip: c.expanded ? '收起候选词' : '展开全部候选词',
          onTap: () => c.expand(!c.expanded),
        ),
    ]);
  }

  Widget _shortcutRow(ThemePalette p) {
    final sms = c.activeSmsCode;
    final clip = c.quickPaste;
    if (sms == null && clip == null) return _idleToolbar(p);
    final isCode = sms != null || clip?.isCode == true;
    final color = isCode ? p.accentText : p.keyText;
    final text = sms != null
        ? '${sms.code}  ·  ${sms.source}'
        : clip!.text.replaceAll(RegExp(r'[\r\n]+'), ' ⏎ ');
    return Row(
      children: [
        _ToolIcon(
          key: const Key('toolbar_expand_btn'),
          palette: p,
          icon: Icons.grid_view_rounded,
          tooltip: '展开更多工具',
          onTap: c.toggleToolDrawer,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Material(
            key: Key(sms == null ? 'quick_paste_chip' : 'sms_code_chip'),
            color: isCode ? p.accent : p.keyBg,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              onTap: sms == null ? c.commitQuickPaste : c.commitActiveSmsCode,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    Icon(sms == null ? Icons.content_paste_rounded : Icons.sms_outlined,
                        size: 17, color: color),
                    const SizedBox(width: 6),
                    Text(isCode ? '填入' : '粘贴',
                        style: TextStyle(color: isCode ? color : p.accent,
                            fontWeight: FontWeight.w700, fontSize: 13)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        _ToolIcon(
          key: Key(sms == null ? 'quick_paste_dismiss_btn' : 'sms_code_dismiss_btn'),
          palette: p,
          icon: Icons.close_rounded,
          tooltip: sms == null ? '忽略快捷粘贴' : '忽略验证码',
          onTap: sms == null ? c.dismissQuickPaste : c.dismissActiveSmsCode,
        ),
      ],
    );
  }

  Widget _idleToolbar(ThemePalette p) {
    final pinned = c.settings.toolbar.pinnedTools;
    final notice = c.statusNotice;
    return Row(
      children: [
        _ToolIcon(
          key: const Key('toolbar_expand_btn'),
          palette: p,
          icon: c.privateSession ? Icons.shield_outlined : Icons.grid_view_rounded,
          tooltip: c.privateSession ? '无痕输入中，展开工具箱' : '展开更多工具',
          active: c.privateSession,
          onTap: c.toggleToolDrawer,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: notice != null
              ? GestureDetector(
                  onTap: c.clearNotice,
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: p.functionKeyBg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      notice,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.keyText),
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (_, constraints) {
                    const minSlotWidth = 42.0;
                    final fitsWithoutScroll = pinned.length * minSlotWidth <= constraints.maxWidth;
                    if (fitsWithoutScroll) {
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          for (final tool in pinned) _buildPinnedItem(p, tool),
                        ],
                      );
                    }
                    return ListView.separated(
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      itemCount: pinned.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 4),
                      itemBuilder: (_, i) => _buildPinnedItem(p, pinned[i]),
                    );
                  },
                ),
        ),
        if (widget.showTelemetry)
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 2),
            child: Text('F0 ${c.fastUs} µs', style: TextStyle(fontSize: 11, color: p.hintText)),
          ),
        if (c.settings.toolbar.showDismissButton) ...[
          const SizedBox(width: 2),
          _ToolIcon(
            key: const Key('toolbar_dismiss_btn'),
            palette: p,
            icon: Icons.keyboard_hide_outlined,
            tooltip: '收起键盘',
            onTap: () => c.executeTool(BoximeToolId.dismiss),
          ),
        ],
      ],
    );
  }

  Widget _buildPinnedItem(ThemePalette p, BoximeToolId tool) {
    final spec = describeTool(tool, c);
    return _ToolIcon(
      key: ValueKey('toolbar_item_${tool.wire}'),
      palette: p,
      icon: spec.icon,
      tooltip: spec.tooltip,
      active: spec.active,
      onTap: () => c.executeTool(tool),
    );
  }
}

class _ToolDrawerHeader extends StatelessWidget {
  final KeyboardController controller;
  final double barHeight;

  const _ToolDrawerHeader(this.controller, {this.barHeight = CandidateBar.height});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final notice = controller.statusNotice;
    return SizedBox(
      height: barHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: barHeight < 48 ? 3 : 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                notice ?? (controller.privateSession ? '工具箱 · 无痕输入' : '工具箱'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.keyText,
                  fontSize: notice != null ? 13 : 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            _ToolPill(
              palette: p,
              icon: Icons.edit_outlined,
              label: '自定义',
              tooltip: '自定义工具栏',
              onTap: controller.openToolbarCustomize,
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolbarCustomizeHeader extends StatelessWidget {
  final KeyboardController controller;
  final double barHeight;

  const _ToolbarCustomizeHeader(this.controller, {this.barHeight = CandidateBar.height});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return SizedBox(
      height: barHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: barHeight < 48 ? 3 : 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回工具箱',
              onTap: () => controller.setOverlay(KeyboardOverlay.toolDrawer),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                '自定义工具栏',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            _ToolPill(
              palette: p,
              label: '重置',
              tooltip: '恢复默认工具栏',
              onTap: controller.resetToolbar,
            ),
            const SizedBox(width: 6),
            _ToolPill(
              palette: p,
              label: '完成',
              tooltip: '完成自定义',
              active: true,
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
          ],
        ),
      ),
    );
  }
}

class _VoiceHeader extends StatelessWidget {
  final KeyboardController controller;
  final double barHeight;

  const _VoiceHeader(this.controller, {this.barHeight = CandidateBar.height});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return SizedBox(
      height: barHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: barHeight < 48 ? 3 : 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回键盘',
              onTap: controller.cancelVoiceOverlay,
            ),
            const SizedBox(width: 6),
            Icon(Icons.mic_rounded, size: 17, color: p.accent),
            const SizedBox(width: 5),
            Text(
              '离线语音输入',
              style: TextStyle(color: p.keyText, fontSize: 14, fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            _ToolIcon(
              palette: p,
              icon: Icons.tune_rounded,
              tooltip: '语音设置',
              onTap: () {
                controller.cancelVoiceOverlay();
                controller.editor.openSettingsApp();
              },
            ),
            _ToolIcon(
              palette: p,
              icon: Icons.close_rounded,
              tooltip: '关闭语音',
              onTap: controller.cancelVoiceOverlay,
            ),
          ],
        ),
      ),
    );
  }
}

class _ClipboardPhraseHeader extends StatelessWidget {
  final KeyboardController controller;
  final double barHeight;

  const _ClipboardPhraseHeader(this.controller, {this.barHeight = CandidateBar.height});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final onClipboard = controller.overlay == KeyboardOverlay.clipboardPanel;
    final items = controller.clipboardItems;
    final hasUnpinned = onClipboard && items.any((e) => !e.pinned);
    return SizedBox(
      height: barHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: barHeight < 48 ? 3 : 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回键盘',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: _ToolPill(
                palette: p,
                label: items.isEmpty ? '剪贴板' : '剪贴板 (${items.length})',
                tooltip: '查看剪贴板历史',
                active: onClipboard,
                onTap: () => controller.setOverlay(KeyboardOverlay.clipboardPanel),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _ToolPill(
                palette: p,
                label: '常用语',
                tooltip: '查看常用语',
                active: !onClipboard,
                onTap: () => controller.setOverlay(KeyboardOverlay.phrasePanel),
              ),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 56,
              child: hasUnpinned
                  ? _ToolPill(
                      key: const Key('clipboard_clear_btn'),
                      palette: p,
                      label: '清空',
                      tooltip: '清空未置顶剪贴板记录',
                      onTap: controller.clearClipboardEntries,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _ThemePickerHeader extends StatelessWidget {
  final KeyboardController controller;
  final double barHeight;

  const _ThemePickerHeader(this.controller, {this.barHeight = CandidateBar.height});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return SizedBox(
      height: barHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: barHeight < 48 ? 3 : 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回工具箱',
              onTap: () => controller.setOverlay(KeyboardOverlay.toolDrawer),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                '选择主题',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            _ToolPill(
              palette: p,
              label: '编辑主题',
              tooltip: '外观与主题设置',
              onTap: () {
                controller.setOverlay(KeyboardOverlay.none);
                controller.editor.openSettingsApp();
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ExpandedCandidatePanel extends StatefulWidget {
  final KeyboardController controller;
  final Widget Function(int) candidate;
  final VoidCallback onLoadMore;

  const _ExpandedCandidatePanel({
    required this.controller,
    required this.candidate,
    required this.onLoadMore,
  });

  @override
  State<_ExpandedCandidatePanel> createState() => _ExpandedCandidatePanelState();
}

// A null index reserves a grid slot for handwriting without renumbering candidates.
typedef _GridSlot = ({int? index, int span});

class _ExpandedCandidatePanelState extends State<_ExpandedCandidatePanel> {
  final ScrollController _gridScroll = ScrollController();
  Timer? _bsDelay;
  Timer? _bsRepeat;
  bool _bsInFlight = false;
  bool _bsExhausted = false;
  bool _requestedMore = false;

  KeyboardController get c => widget.controller;

  @override
  void dispose() {
    _stopBackspace();
    _gridScroll.dispose();
    super.dispose();
  }

  void _stopBackspace() {
    _bsDelay?.cancel();
    _bsRepeat?.cancel();
    _bsDelay = null;
    _bsRepeat = null;
    _bsInFlight = false;
    _bsExhausted = false;
  }

  Future<void> _runBackspaceTick({required bool first}) async {
    if (_bsInFlight || _bsExhausted) return;
    _bsInFlight = true;
    try {
      final res = await c.backspaceStep(giveHapticOnEmpty: first);
      if (!res.deleted || !res.hasMore) {
        _bsExhausted = true;
        _bsRepeat?.cancel();
        _bsRepeat = null;
      }
    } finally {
      _bsInFlight = false;
    }
  }

  void _startBackspace() {
    _stopBackspace();
    unawaited(_runBackspaceTick(first: true));
    _bsDelay = Timer(const Duration(milliseconds: 360), () {
      if (!mounted || _bsExhausted) return;
      _bsRepeat = Timer.periodic(const Duration(milliseconds: 65), (_) {
        if (!mounted || _bsExhausted) {
          _bsRepeat?.cancel();
          return;
        }
        unawaited(_runBackspaceTick(first: false));
      });
    });
  }

  void _scrollPage(int direction) {
    c.editor.performHaptic();
    if (!_gridScroll.hasClients) return;
    final pos = _gridScroll.position;
    final step = (pos.viewportDimension * 0.85).clamp(60.0, 400.0);
    final target = (pos.pixels + direction * step).clamp(0.0, pos.maxScrollExtent);
    if (direction > 0 && target >= pos.maxScrollExtent - 24 && c.snapshot.hasMoreSingles) {
      widget.onLoadMore();
    }
    unawaited(
      _gridScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
      ),
    );
  }

  List<List<_GridSlot>> _buildRows(int cols) {
    final rows = <List<_GridSlot>>[];
    var used = 0;
    var insertedLookup = false;

    void add(int? index, int span) {
      if (rows.isEmpty || used + span > cols) {
        rows.add([]);
        used = 0;
      }
      rows.last.add((index: index, span: span));
      used += span;
    }

    for (final (index, item) in c.snapshot.candidates.indexed) {
      final length = item.text.characters.length;
      if (c.candidateSingleOnly && (item.kind == 'emoji' || length != 1)) continue;
      final span = c.english ? (length / 5).ceil() : (length / 2).ceil();
      if (!insertedLookup && rows.length == 5 && used + span > cols) {
        add(null, 2);
        insertedLookup = true;
      }
      add(index, span.clamp(1, cols));
    }
    if (!insertedLookup) add(null, 2);
    return rows;
  }

  Widget _grid(BuildContext context, BoxConstraints box) {
    final cols = (box.maxWidth / 62).round().clamp(2, 7);
    final rows = _buildRows(cols);
    return NotificationListener<ScrollNotification>(
      onNotification: (event) {
        if (event is ScrollStartNotification) _requestedMore = false;
        if (event is ScrollUpdateNotification &&
            !_requestedMore && event.metrics.extentAfter <= 40 && c.snapshot.hasMoreSingles) {
          _requestedMore = true;
          widget.onLoadMore();
        }
        return false;
      },
      child: ListView.builder(
        controller: _gridScroll,
        padding: EdgeInsets.zero,
        physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
        itemExtent: (box.maxHeight / 6).clamp(36.0, 56.0),
        itemCount: rows.length,
        itemBuilder: (_, i) {
          final row = rows[i];
          final used = row.fold(0, (sum, slot) => sum + slot.span);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final slot in row)
                Expanded(
                  flex: slot.span,
                  child: slot.index == null ? _handwriting() : widget.candidate(slot.index!),
                ),
              if (used < cols) Spacer(flex: cols - used),
            ],
          );
        },
      ),
    );
  }

  Widget _handwriting() => _PanelKey(
    key: const Key('expanded_hw_lookup_btn'),
    controller: c,
    color: c.palette.functionKeyBg,
    onTap: () {
      c.editor.performHaptic();
      c.openTemporaryHandwriting(clearComposing: true);
    },
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.draw_outlined, size: 17, color: c.palette.keyText),
      const SizedBox(width: 4),
      Text('手写找字', style: TextStyle(color: c.palette.keyText, fontSize: 15)),
    ]),
  );

  Widget _actions() {
    final p = c.palette;
    final single = c.candidateSingleOnly;
    final label = TextStyle(fontSize: 15 * c.activeFontScale, fontWeight: FontWeight.w600);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _PanelKey(
          key: const Key('expanded_back_btn'),
          controller: c,
          color: p.accent,
          onTap: () {
            c.editor.performHaptic();
            c.expand(false);
          },
          child: Text('返回', style: label.copyWith(color: p.accentText)),
        )),
        Expanded(child: Listener(
          key: const Key('expanded_backspace_btn'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _startBackspace(),
          onPointerUp: (_) => _stopBackspace(),
          onPointerCancel: (_) => _stopBackspace(),
          child: Semantics(
            label: '删除',
            onTap: () => c.backspaceStep(),
            child: _PanelKey(
              controller: c,
              color: p.functionKeyBg,
              child: Icon(Icons.backspace_outlined, size: 22, color: p.keyText),
            ),
          ),
        )),
        for (final up in [true, false])
          Expanded(child: _PanelKey(
            key: Key(up ? 'expanded_page_up_btn' : 'expanded_page_down_btn'),
            controller: c,
            color: p.functionKeyBg,
            onTap: () => _scrollPage(up ? -1 : 1),
            child: Icon(
              up ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              semanticLabel: up ? '上一页' : '下一页',
              size: 22,
              color: p.keyText,
            ),
          )),
        Expanded(child: Semantics(
          toggled: single,
          child: _PanelKey(
            key: const Key('expanded_single_filter_btn'),
            controller: c,
            color: single ? p.accent : p.functionKeyBg,
            onTap: () {
              c.editor.performHaptic();
              c.toggleCandidateSingleOnly();
            },
            child: Text('单字', style: label.copyWith(color: single ? p.accentText : p.keyText)),
          ),
        )),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = c.actionCandidate;
    final showSyllables = c.kind == KeyboardKind.t9 && c.snapshot.possibleSyllables.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 5, 4, 2),
      child: Column(children: [
        if (target != null) SizedBox(height: 44, child: _CandidateActions(c, target)),
        Expanded(child: LayoutBuilder(builder: (_, box) {
          final side = (box.maxWidth * 0.17).clamp(44.0, 68.0);
          return Row(
            key: const Key('expanded_candidate_panel'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showSyllables)
                SizedBox(width: side, child: KeyboardSidebar(c, visibleRows: 6)),
              Expanded(child: LayoutBuilder(builder: _grid)),
              SizedBox(width: side, child: _actions()),
            ],
          );
        })),
      ]),
    );
  }
}

class _PanelKey extends StatefulWidget {
  const _PanelKey({
    super.key,
    required this.controller,
    required this.color,
    required this.child,
    this.outlined = false,
    this.onTap,
    this.onLongPress,
  });

  final KeyboardController controller;
  final Color color;
  final Widget child;
  final bool outlined;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<_PanelKey> createState() => _PanelKeyState();
}

class _PanelKeyState extends State<_PanelKey> {
  bool _pressed = false;

  void _press(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapCancel: () => _press(false),
        onLongPress: widget.onLongPress,
        child: KeyboardKeycap(
          controller: widget.controller,
          color: widget.color,
          pressed: _pressed,
          outlined: widget.outlined,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: widget.child)),
          ),
        ),
      ),
    ),
  );
}

class _TextEditHeader extends StatelessWidget {
  final KeyboardController controller;
  final double barHeight;

  const _TextEditHeader(this.controller, {this.barHeight = CandidateBar.height});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return SizedBox(
      height: barHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: barHeight < 48 ? 3 : 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回键盘',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                controller.textEditSelecting ? '正在选择文本' : '文本编辑',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: controller.textEditSelecting ? p.accent : p.keyText,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (controller.canReselect)
              TextButton(
                onPressed: () => controller.browseCommit(),
                child: Text(controller.browsingCommit ? '全部候选' : '重选原词',
                    style: TextStyle(color: p.accent)),
              ),
            for (final tool in [BoximeToolId.undo, BoximeToolId.redo])
              _ToolIcon(
                key: Key('text_edit_${tool.wire}'),
                palette: p,
                icon: describeTool(tool, controller).icon,
                tooltip: tool.label,
                onTap: () => controller.executeTool(tool),
              ),
          ],
        ),
      ),
    );
  }
}

class _SymbolToolbar extends StatefulWidget {
  final KeyboardController controller;
  final double barHeight;

  const _SymbolToolbar(
    this.controller, {
    this.barHeight = CandidateBar.height,
  });

  @override
  State<_SymbolToolbar> createState() => _SymbolToolbarState();
}

class _SymbolToolbarState extends State<_SymbolToolbar> {
  Timer? _delay;
  Timer? _repeat;
  bool _inFlight = false;
  bool _exhausted = false;

  Future<void> _step({required bool first}) async {
    if (_inFlight || _exhausted) return;
    _inFlight = true;
    try {
      final res = await widget.controller.backspaceStep(giveHapticOnEmpty: first);
      if (!res.deleted || !res.hasMore) {
        _exhausted = true;
        _repeat?.cancel();
        _repeat = null;
      }
    } finally {
      _inFlight = false;
    }
  }

  void _startDelete() {
    _stopDelete();
    unawaited(_step(first: true));
    _delay = Timer(const Duration(milliseconds: 360), () {
      if (!mounted || _exhausted) return;
      _repeat = Timer.periodic(const Duration(milliseconds: 65), (_) {
        if (!mounted || _exhausted) {
          _repeat?.cancel();
          return;
        }
        unawaited(_step(first: false));
      });
    });
  }

  void _stopDelete() {
    _delay?.cancel();
    _repeat?.cancel();
    _delay = null;
    _repeat = null;
    _inFlight = false;
    _exhausted = false;
  }

  @override
  void dispose() {
    _stopDelete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = c.palette;
    final bh = widget.barHeight;
    return SizedBox(
      height: bh,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: bh < 48 ? 3 : 6, horizontal: 10),
        child: Row(children: [
          const Spacer(),
          _ToolIcon(
            key: const Key('symbol_lock_btn'),
            palette: p,
            icon: c.symbolLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
            tooltip: c.symbolLocked ? '取消锁定' : '锁定连续输入',
            active: c.symbolLocked,
            onTap: c.toggleSymbolLock,
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            label: '删除',
            child: Listener(
              key: const Key('symbol_backspace_btn'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) => _startDelete(),
              onPointerUp: (_) => _stopDelete(),
              onPointerCancel: (_) => _stopDelete(),
              child: Container(
                height: 36,
                width: 40,
                decoration: BoxDecoration(
                  color: p.functionKeyBg,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(Icons.backspace_outlined, size: 19, color: p.keyText),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _ToolPill extends StatelessWidget {
  final ThemePalette palette;
  final IconData? icon;
  final String label;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  const _ToolPill({
    super.key,
    required this.palette,
    required this.label,
    required this.tooltip,
    required this.onTap,
    this.icon,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = active ? palette.accent : palette.functionKeyBg;
    final fg = active ? palette.accentText : palette.keyText;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: fg),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ToolIcon extends StatelessWidget {
  final ThemePalette palette;
  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  const _ToolIcon({
    super.key,
    required this.palette,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = active ? palette.accent : Colors.transparent;
    final fg = active ? palette.accentText : palette.keyText.withValues(alpha: 0.84);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(11),
          child: SizedBox(
            height: 36,
            width: 36,
            child: Icon(icon, size: 21, color: fg),
          ),
        ),
      ),
    );
  }
}

class _BarCircleButton extends StatelessWidget {
  final ThemePalette palette;
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _BarCircleButton({
    super.key,
    required this.palette,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: palette.functionKeyBg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            height: 34,
            width: 34,
            child: Icon(icon, size: 20, color: palette.keyText),
          ),
        ),
      ),
    );
  }
}


class _CandidateActions extends StatelessWidget {
  final KeyboardController c;
  final Candidate word;
  const _CandidateActions(this.c, this.word);
  @override
  Widget build(BuildContext context) => Row(
    key: const Key('candidate_action_bar'),
    children: [
      Expanded(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            if (!c.privateSession) ...[
              _ToolPill(key: const Key('candidate_demote_btn'), palette: c.palette,
                icon: Icons.arrow_downward_rounded, label: '减少推荐', tooltip: '减少推荐这个词',
                onTap: c.demoteActionCandidate),
              if (c.snapshot.rawInput.isNotEmpty)
                _ToolPill(key: const Key('candidate_pin_btn'), palette: c.palette,
                  icon: word.isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  label: word.isPinned ? '取消固定' : '固定首选', tooltip: '个人词库',
                  onTap: () => c.manageCandidate(false)),
            ],
            _ToolPill(key: const Key('candidate_copy_btn'), palette: c.palette,
              icon: Icons.copy_rounded, label: '复制', tooltip: '复制候选文本',
              onTap: c.copyActionCandidate),
            if (!c.privateSession)
              _ToolPill(key: const Key('candidate_forget_btn'), palette: c.palette,
                icon: Icons.delete_outline_rounded, label: '忘记该词', tooltip: '仅清除个人记录',
                onTap: () => c.manageCandidate(true)),
          ]),
        ),
      ),
      _ToolIcon(palette: c.palette, icon: Icons.close_rounded, tooltip: '取消',
        onTap: c.closeCandidateActions),
    ],
  );
}

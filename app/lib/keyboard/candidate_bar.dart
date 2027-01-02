import 'dart:async';

import 'package:flutter/material.dart';

import '../models/engine.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';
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
    if (!choosing && index > 0 && label.length >= 6) {
      final head = c.snapshot.candidates.first.text.characters;
      final chars = label.characters;
      final common = head.iterator;
      final shared = chars.takeWhile((ch) => common.moveNext() && common.current == ch).length;
      if (shared >= 4 && shared < chars.length) label = '…${chars.skip(shared - 1)}';
    }
    final displayText = behavior.showCandidateIndex ? '${index + 1}. $label' : label;
    final chipRadius = BorderRadius.circular(c.expanded ? p.cornerRadiusDp : 11);
    final chipBg = c.expanded
        ? p.keyBg
        : (index == 0 ? p.keyBg : p.functionKeyBg.withValues(alpha: 0.85));
    return Listener(
      key: ValueKey((c.snapshot.generation, candidate.id, candidate.text)),
      onPointerDown: (_) => c.freezeCandidateOrder(),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 3,
          vertical: c.expanded ? 3 : 2,
        ),
        child: Material(
          color: chipBg,
          borderRadius: chipRadius,
          child: InkWell(
            borderRadius: chipRadius,
            onTap: () => c.dispatch(KeyAction.input('select_candidate', {'index': index})),
            onLongPress: choosing ? null : () => c.openCandidateActions(index),
            child: Container(
              alignment: Alignment.center,
              constraints: BoxConstraints(minWidth: c.expanded ? 0 : 42),
              padding: EdgeInsets.symmetric(horizontal: c.expanded ? 6 : 11),
              decoration: BoxDecoration(
                borderRadius: chipRadius,
                border: behavior.showCandidateBorder
                    ? Border.all(color: p.keyShadow.withValues(alpha: 0.45), width: 0.8)
                    : null,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: annotation != null && annotation.isNotEmpty
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            displayText, semanticsLabel: candidate.text,
                            style: TextStyle(
                              fontSize: behavior.candidateFontSizeSp * 0.9,
                              fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
                              color: p.keyText,
                              height: 1.05,
                            ),
                          ),
                          Text(
                            annotation,
                            style: TextStyle(
                              fontSize: 10,
                              color: p.hintText,
                              height: 1.0,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        displayText, semanticsLabel: candidate.text,
                        style: TextStyle(
                          fontSize: behavior.candidateFontSizeSp,
                          fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
                          color: p.keyText,
                        ),
                      ),
              ),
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

/// Expanded candidate grid modeled on the 3-column commercial layout:
/// optional left syllable filter + hairline center grid (with inline 手写找字)
/// + right vertical action rail (返回 / ⌫ / ↑ / ↓ / 单/全).
class _ExpandedCandidatePanel extends StatefulWidget {
  final KeyboardController controller;
  final VoidCallback onLoadMore;

  const _ExpandedCandidatePanel({
    required this.controller,
    required this.onLoadMore,
  });

  @override
  State<_ExpandedCandidatePanel> createState() => _ExpandedCandidatePanelState();
}

sealed class _GridSlot {
  const _GridSlot();
}

final class _CandidateSlot extends _GridSlot {
  final int originalIndex;
  final int span;
  const _CandidateSlot(this.originalIndex, this.span);
}

final class _HandwritingLookupSlot extends _GridSlot {
  final int span;
  const _HandwritingLookupSlot(this.span);
}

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
    final all = c.snapshot.candidates;
    final filtered = <int>[];
    for (var i = 0; i < all.length; i++) {
      final item = all[i];
      if (c.candidateSingleOnly) {
        if (item.kind == 'emoji') continue;
        if (item.text.characters.length != 1) continue;
      }
      filtered.add(i);
    }

    final rows = <List<_GridSlot>>[];
    var current = <_GridSlot>[];
    var used = 0;
    var insertedLookup = false;

    void flushRow() {
      if (current.isNotEmpty) {
        rows.add(current);
        current = <_GridSlot>[];
        used = 0;
      }
    }

    void maybeInsertLookup() {
      if (insertedLookup || rows.length < 5) return;
      insertedLookup = true;
      final span = cols >= 4 ? 2 : 1;
      if (used + span > cols) flushRow();
      current.add(_HandwritingLookupSlot(span));
      used += span;
      if (used >= cols) flushRow();
    }

    for (final origIdx in filtered) {
      maybeInsertLookup();
      final textLen = all[origIdx].text.characters.length;
      final span = (textLen >= 4 && cols >= 4) ? 2 : 1;
      if (used + span > cols) flushRow();
      current.add(_CandidateSlot(origIdx, span));
      used += span;
      if (used >= cols) flushRow();
    }
    if (!insertedLookup) {
      final span = cols >= 4 ? 2 : 1;
      if (used + span > cols) flushRow();
      current.add(_HandwritingLookupSlot(span));
    }
    flushRow();
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final p = c.palette;
    final behavior = c.settings.inputBehavior;
    final syllables = c.snapshot.possibleSyllables;
    final showSyllables = c.kind == KeyboardKind.t9 && syllables.isNotEmpty;
    final cols = showSyllables ? 4 : 5;
    final rows = _buildRows(cols);
    final dividerColor = p.hintText.withValues(alpha: 0.14);
    final target = c.actionCandidate;

    final body = Row(
      key: const Key('expanded_candidate_panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showSyllables)
          _ExpandedSyllableRail(
            key: ValueKey(c.snapshot.t9SyllableSlotKey),
            palette: p,
            dividerColor: dividerColor,
            syllables: syllables,
            onSelect: (i) => c.dispatch(
              KeyAction.input('select_possible_syllable', {'index': i}),
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) {
              final rowH = (box.maxHeight / 6).clamp(36.0, 56.0);
              return NotificationListener<ScrollNotification>(
                onNotification: (event) {
                  if (event is ScrollStartNotification) _requestedMore = false;
                  if (event is ScrollUpdateNotification &&
                      !_requestedMore &&
                      event.metrics.pixels >= event.metrics.maxScrollExtent - 40 &&
                      c.snapshot.hasMoreSingles) {
                    _requestedMore = true;
                    widget.onLoadMore();
                  }
                  return false;
                },
                child: ListView.builder(
                  controller: _gridScroll,
                  padding: EdgeInsets.zero,
                  physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                  itemExtent: rowH,
                  itemCount: rows.length,
                  itemBuilder: (_, rIdx) {
                    final row = rows[rIdx];
                    var usedSpan = 0;
                    for (final slot in row) {
                      usedSpan += switch (slot) {
                        _CandidateSlot(:final span) => span,
                        _HandwritingLookupSlot(:final span) => span,
                      };
                    }
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: dividerColor, width: 0.7)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (sIdx, slot) in row.indexed)
                            Expanded(
                              flex: switch (slot) {
                                _CandidateSlot(:final span) => span,
                                _HandwritingLookupSlot(:final span) => span,
                              },
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: sIdx > 0
                                      ? Border(left: BorderSide(color: dividerColor, width: 0.7))
                                      : null,
                                ),
                                child: switch (slot) {
                                  _CandidateSlot(:final originalIndex) => _buildGridCandidateCell(
                                      originalIndex,
                                      p,
                                      behavior,
                                    ),
                                  _HandwritingLookupSlot() => InkWell(
                                      key: const Key('expanded_hw_lookup_btn'),
                                      onTap: () {
                                        c.editor.performHaptic();
                                        c.openTemporaryHandwriting(clearComposing: true);
                                      },
                                      child: Center(
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 6),
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.draw_outlined,
                                                  size: 16,
                                                  color: p.keyText.withValues(alpha: 0.85),
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  '手写找字',
                                                  style: TextStyle(
                                                    color: p.keyText,
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                },
                              ),
                            ),
                          if (usedSpan < cols) Expanded(flex: cols - usedSpan, child: const SizedBox()),
                        ],
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
        Container(
          width: 68,
          decoration: BoxDecoration(
            color: p.functionKeyBg,
            border: Border(left: BorderSide(color: dividerColor, width: 0.8)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: InkWell(
                  key: const Key('expanded_back_btn'),
                  onTap: () {
                    c.editor.performHaptic();
                    c.expand(false);
                  },
                  child: Center(
                    child: Text(
                      '返回',
                      style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              ),
              Divider(height: 0.7, thickness: 0.7, color: dividerColor),
              Expanded(
                child: Semantics(
                  button: true,
                  label: '删除',
                  child: Listener(
                    key: const Key('expanded_backspace_btn'),
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (_) => _startBackspace(),
                    onPointerUp: (_) => _stopBackspace(),
                    onPointerCancel: (_) => _stopBackspace(),
                    child: Center(
                      child: Icon(Icons.backspace_outlined, size: 20, color: p.keyText),
                    ),
                  ),
                ),
              ),
              Divider(height: 0.7, thickness: 0.7, color: dividerColor),
              Expanded(
                child: InkWell(
                  key: const Key('expanded_page_up_btn'),
                  onTap: () => _scrollPage(-1),
                  child: Center(
                    child: Icon(Icons.arrow_upward_rounded, size: 21, color: p.keyText),
                  ),
                ),
              ),
              Divider(height: 0.7, thickness: 0.7, color: dividerColor),
              Expanded(
                child: InkWell(
                  key: const Key('expanded_page_down_btn'),
                  onTap: () => _scrollPage(1),
                  child: Center(
                    child: Icon(Icons.arrow_downward_rounded, size: 21, color: p.keyText),
                  ),
                ),
              ),
              Divider(height: 0.7, thickness: 0.7, color: dividerColor),
              Expanded(
                child: InkWell(
                  key: const Key('expanded_single_filter_btn'),
                  onTap: () {
                    c.editor.performHaptic();
                    c.toggleCandidateSingleOnly();
                  },
                  child: Center(
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: '单',
                          style: TextStyle(
                            color: c.candidateSingleOnly ? p.accent : p.hintText,
                            fontSize: c.candidateSingleOnly ? 16 : 12.5,
                            fontWeight: c.candidateSingleOnly ? FontWeight.w700 : FontWeight.w400,
                          ),
                        ),
                        TextSpan(
                          text: '/',
                          style: TextStyle(color: p.hintText, fontSize: 12.5),
                        ),
                        TextSpan(
                          text: '全',
                          style: TextStyle(
                            color: c.candidateSingleOnly ? p.hintText : p.keyText,
                            fontSize: c.candidateSingleOnly ? 12.5 : 16,
                            fontWeight: c.candidateSingleOnly ? FontWeight.w400 : FontWeight.w700,
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    if (target == null) return body;
    return Column(
      children: [
        Container(
          height: 44,
          color: p.functionKeyBg,
          child: _CandidateActions(c, target),
        ),
        Expanded(child: body),
      ],
    );
  }

  Widget _buildGridCandidateCell(
    int originalIndex,
    ThemePalette p,
    InputBehaviorSettings behavior,
  ) {
    final item = c.snapshot.candidates[originalIndex];
    final isEmoji = item.kind == 'emoji';
    return InkWell(
      key: ValueKey((c.snapshot.generation, item.id, item.text)),
      onTapDown: (_) => c.freezeCandidateOrder(),
      onTap: () => c.dispatch(KeyAction.input('select_candidate', {'index': originalIndex})),
      onLongPress: () => c.openCandidateActions(originalIndex),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              item.text,
              style: TextStyle(
                fontSize: isEmoji ? 22 : behavior.candidateFontSizeSp,
                fontWeight: originalIndex == 0 ? FontWeight.w600 : FontWeight.w400,
                color: p.keyText,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExpandedSyllableRail extends StatefulWidget {
  final ThemePalette palette;
  final Color dividerColor;
  final List<PossibleSyllable> syllables;
  final ValueChanged<int> onSelect;

  const _ExpandedSyllableRail({
    super.key,
    required this.palette,
    required this.dividerColor,
    required this.syllables,
    required this.onSelect,
  });

  @override
  State<_ExpandedSyllableRail> createState() => _ExpandedSyllableRailState();
}

class _ExpandedSyllableRailState extends State<_ExpandedSyllableRail> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final syllables = widget.syllables;
    return Container(
      width: 60,
      decoration: BoxDecoration(
        color: p.functionKeyBg,
        border: Border(right: BorderSide(color: widget.dividerColor, width: 0.8)),
      ),
      child: RawScrollbar(
        controller: _scrollController,
        thumbVisibility: syllables.length > 6,
        thickness: 2.0,
        radius: const Radius.circular(2),
        thumbColor: p.hintText.withValues(alpha: 0.4),
        child: LayoutBuilder(
          builder: (_, box) => ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.zero,
            physics: const ClampingScrollPhysics(),
            itemExtent: (box.maxHeight / 6).clamp(32.0, 52.0),
            itemCount: syllables.length,
            itemBuilder: (_, i) {
              final syl = syllables[i];
              return InkWell(
                onTap: () => widget.onSelect(i),
                child: ColoredBox(
                  color: syl.selected ? p.keyBg : Colors.transparent,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          syl.syllable,
                          style: TextStyle(
                            color: syl.selected ? p.accent : p.keyText,
                            fontSize: 16,
                            fontWeight: syl.selected ? FontWeight.w700 : FontWeight.w400,
                          ),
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

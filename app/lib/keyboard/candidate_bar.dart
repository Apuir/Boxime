import 'package:flutter/material.dart';

import '../models/layout.dart';
import 'keyboard_controller.dart';

/// Compact left-aligned composing strip floating directly above the candidate bar.
/// Reserves fixed vertical height (transparent when idle) so keys never jump on
/// the first keypress.
class PreeditStrip extends StatelessWidget {
  final KeyboardController controller;
  static const height = 28.0;

  const PreeditStrip(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final preedit = controller.snapshot.preedit;
    if (preedit.isEmpty) return const SizedBox(height: height);
    final p = controller.palette;
    final parts = preedit.split("'");
    return SizedBox(
      height: height,
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Container(
          margin: const EdgeInsets.only(left: 8, bottom: 3, right: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: p.keyBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.keyShadow.withValues(alpha: 0.45), width: 0.8),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.10),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Text.rich(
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
            style: const TextStyle(fontSize: 13.5, height: 1.15, letterSpacing: 0.2),
          ),
        ),
      ),
    );
  }
}

class CandidateBar extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  static const height = 52.0;

  const CandidateBar(this.controller, {super.key, this.showTelemetry = false});

  @override
  State<CandidateBar> createState() => _CandidateBarState();
}

class _CandidateBarState extends State<CandidateBar> {
  bool _requested = false;
  KeyboardController get c => widget.controller;

  bool _scroll(ScrollNotification event) {
    if (event is ScrollStartNotification) _requested = false;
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
    return InkWell(
      onTap: () => c.dispatch(KeyAction.input('select_candidate', {'index': index})),
      child: Container(
        alignment: Alignment.center,
        constraints: const BoxConstraints(minWidth: 44),
        padding: EdgeInsets.symmetric(horizontal: c.expanded ? 5 : 10),
        decoration: index == 0
            ? BoxDecoration(
                color: p.keyBg,
                borderRadius: BorderRadius.circular(p.cornerRadiusDp),
              )
            : null,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            candidate.text,
            style: TextStyle(
              fontSize: 19,
              fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
              color: p.keyText,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = c.snapshot;
    final p = c.palette;
    final count = s.candidates.length;
    const physics = AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics());
    return Column(children: [
      SizedBox(
        height: CandidateBar.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 7),
          child: Row(children: [
            Expanded(
              child: count > 0 && !c.expanded
                  ? NotificationListener<ScrollNotification>(
                      onNotification: _scroll,
                      child: ListView.builder(
                        key: ValueKey(s.rawInput),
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
                        c.expanded
                            ? '$count candidates'
                            : '  Boxime   ·   ${c.english ? "EN" : "拼音"}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.hintText,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
            ),
            if (widget.showTelemetry)
              Text('F0 ${c.fastUs} µs', style: TextStyle(fontSize: 11, color: p.hintText)),
            if (s.stage == 'ai_refined_frame1')
              Container(
                padding: const EdgeInsets.all(4),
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
            if (count > 0)
              IconButton(
                tooltip: c.expanded ? 'Collapse' : 'All candidates',
                onPressed: () => c.expand(!c.expanded),
                color: p.keyText,
                icon: Icon(c.expanded ? Icons.expand_less : Icons.expand_more),
              ),
            if (count == 0)
              IconButton(
                tooltip: c.kind == KeyboardKind.t9 ? 'Qwerty' : 'T9',
                onPressed: () =>
                    c.switchLayout(c.kind == KeyboardKind.t9 ? KeyboardKind.qwerty : KeyboardKind.t9),
                color: p.hintText,
                icon: const Icon(Icons.keyboard_outlined),
              ),
          ]),
        ),
      ),
      if (c.expanded)
        Expanded(
          child: LayoutBuilder(
            builder: (_, bounds) => NotificationListener<ScrollNotification>(
              onNotification: _scroll,
              child: GridView.builder(
                physics: physics,
                padding: EdgeInsets.zero,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 5,
                  mainAxisExtent: bounds.maxHeight / 5,
                ),
                itemCount: count,
                itemBuilder: (_, i) => _candidate(i),
              ),
            ),
          ),
        ),
    ]);
  }
}

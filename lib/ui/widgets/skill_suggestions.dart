import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../skills/skill_store.dart';

/// A mention can follow punctuation or Chinese prose, but not a shell
/// variable escape, another dollar, or an identifier.
final _mention = RegExp(
  r'(?<![a-zA-Z0-9_$\\])\$([a-zA-Z0-9-]*)(?![a-zA-Z0-9_-])',
);

Set<String> mentionedSkills(String text) => _mention
    .allMatches(text)
    .map((m) => m[1]!)
    .where((id) => id.isNotEmpty)
    .toSet();

class SkillSuggestions extends StatefulWidget {
  const SkillSuggestions({
    super.key,
    required this.controller,
    required this.focus,
    required this.root,
    required this.enabled,
    this.onPick,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final String root;

  /// Null only for the welcome composer, before a session exists.
  final List<String>? enabled;
  final ValueChanged<String>? onPick;

  @override
  State<SkillSuggestions> createState() => _SkillSuggestionsState();
}

class _SkillSuggestionsState extends State<SkillSuggestions> {
  final scroll = ScrollController();
  static const height = 50.0;
  List<SkillMetadata>? catalog;
  List<SkillMetadata> matches = [];
  RegExpMatch? token;
  int index = 0;
  int request = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_update);
    widget.focus.addListener(_update);
    widget.focus.onKeyEvent = _key;
    _update();
  }

  @override
  void didUpdateWidget(SkillSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.root != widget.root ||
        !listEquals(oldWidget.enabled, widget.enabled)) {
      _close();
      _update();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_update);
    widget.focus.removeListener(_update);
    widget.focus.onKeyEvent = null;
    scroll.dispose();
    super.dispose();
  }

  void _close() {
    request++;
    catalog = null;
    token = null;
    matches = [];
  }

  Future<void> _load(int generation) async {
    try {
      final data = await SkillStore(widget.root).scan(widget.enabled);
      if (!mounted || request != generation) return;
      catalog = data.entries.values.toList();
      _update();
    } catch (e) {
      if (mounted && generation == request) setState(_close);
    }
  }

  void _update() {
    final value = widget.controller.value;
    final pos = value.selection.extentOffset;
    RegExpMatch? current;
    if (widget.focus.hasFocus &&
        pos > 0 &&
        value.selection.isCollapsed &&
        value.composing.isCollapsed &&
        value.text.contains(r'$')) {
      for (final hit in _mention.allMatches(value.text)) {
        if (hit.start < pos && pos <= hit.end) {
          current = hit;
          break;
        }
      }
    }
    if (current == null) {
      if (token != null) setState(_close);
      return;
    }
    if (token == null) _load(++request);
    token = current;
    final prefix = value.text.substring(current.start + 1, pos).toLowerCase();
    setState(() {
      index = 0;
      matches = catalog?.where((s) => s.name.startsWith(prefix)).toList() ?? [];
    });
    if (scroll.hasClients && scroll.offset != 0) scroll.jumpTo(0);
  }

  void _pick(String name) {
    final hit = token;
    if (hit == null) return;
    final text = widget.controller.text;
    final space =
        hit.end == text.length || !RegExp(r'\s').hasMatch(text[hit.end]);
    final replacement = '\$$name${space ? " " : ""}';
    widget.controller.value = TextEditingValue(
      text: text.replaceRange(hit.start, hit.end, replacement),
      selection: TextSelection.collapsed(
        offset: hit.start + replacement.length + (space ? 0 : 1),
      ),
    );
    widget.onPick?.call(name);
    widget.focus.requestFocus();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (matches.isEmpty ||
        event is KeyUpEvent ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        setState(_close);
      case LogicalKeyboardKey.tab:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        _pick(matches[index].name);
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
        setState(
          () => index =
              (index +
                  (event.logicalKey == LogicalKeyboardKey.arrowUp ? -1 : 1)) %
              matches.length,
        );
        if (scroll.hasClients) {
          final low = (index + 1) * height - scroll.position.viewportDimension;
          scroll.jumpTo(
            scroll.offset.clamp(
              low.clamp(0.0, double.infinity),
              index * height,
            ),
          );
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (matches.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final available =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    return TextFieldTapRegion(
      child: Material(
        color: scheme.surfaceContainerLow,
        child: SizedBox(
          height: height * matches.length.clamp(1, available < 480 ? 1 : 3),
          child: ListView.builder(
            controller: scroll,
            padding: EdgeInsets.zero,
            itemExtent: height,
            itemCount: matches.length,
            itemBuilder: (_, i) {
              final skill = matches[i];
              return InkWell(
                onTap: () => _pick(skill.name),
                child: Ink(
                  color: i == index ? scheme.secondaryContainer : null,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '\$${skill.name}',
                              style: Theme.of(context).textTheme.labelLarge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              skill.description,
                              style: Theme.of(context).textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (widget.enabled == null) const Text('选中并启用'),
                    ],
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

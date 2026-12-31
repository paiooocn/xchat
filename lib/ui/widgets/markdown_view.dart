import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../theme/app_fonts.dart';
import 'math_support.dart';

// Code palette shared by inline `code` spans and fenced code blocks so they
// stay visually consistent in both brightness modes.
const _codeMono = TextStyle(
  fontFamily: AppFonts.mono,
  fontFamilyFallback: AppFonts.monoFallback,
);
const _codeBgDark = Color(0xCC3A3F4B);
const _codeBgLight = Color(0xCCeff1f3);
const _codeFgDark = Color(0xFFE6E6E6);
const _codeFgLight = Color(0xFF24292F);

/// Renders assistant/user markdown as a non-scrolling column.
Widget markdownView(String data, {Color? codeBackground, bool codeToolbar = false}) {
  if (data.trim().isEmpty) return const SizedBox.shrink();
  return Builder(
    builder: (context) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      // Fenced code blocks: reuse markdown_widget's dark preset (dark syntax
      // theme) in dark mode, otherwise the default light preset. Only the
      // bundled monospace font and the background are overridden.
      final preConfig = (dark ? PreConfig.darkConfig : const PreConfig()).copy(
        textStyle: _codeMono,
        decoration: BoxDecoration(
          color: dark ? _codeBgDark : _codeBgLight,
          borderRadius: BorderRadius.circular(6),
        ),
      );
      return MarkdownBlock(
        data: data,
        selectable: true,
        config: MarkdownConfig(
          configs: [
            const PConfig(textStyle: TextStyle(fontSize: 16, height: 1.7)),
            preConfig,
            // Inline `code` spans. markdown_widget's default background is a
            // light grey, which leaves dark-mode text (light) invisible.
            CodeConfig(
              style: _codeMono.copyWith(
                backgroundColor: dark ? _codeBgDark : _codeBgLight,
                color: dark ? _codeFgDark : _codeFgLight,
              ),
            ),
            // Block quotes (`>`). The default text color is a dark grey that is
            // unreadable on the dark surface (and vanishes under the selection
            // highlight), so use the light-on-dark palette in dark mode.
            dark ? BlockquoteConfig.darkConfig : const BlockquoteConfig(),
            // Tables: markdown_widget defaults to `IntrinsicColumnWidth`, which
            // forces `RenderTable` through a dry-layout pass. flutter_math_fork
            // builds accents/roots/`\left…\right` with `LayoutBuilder`, and
            // those do not support dry layout — a single `\hat`/`\sqrt` in a
            // cell would then throw during layout. Proportional columns size the
            // table to the bubble without any intrinsic measurement.
            const TableConfig(defaultColumnWidth: FlexColumnWidth()),
          ],
        ),
        generator: MarkdownGenerator(
          // Keeps the line breaks when the user copies a selection (see
          // [_selectableBlock]).
          richTextBuilder: _selectableBlock,
          // `$…$` / `$$…$$` / `\(…\)` formulas, rendered as real math.
          inlineSyntaxList: mathInlineSyntaxes,
          blockSyntaxList: mathBlockSyntaxes,
          generators: [
            ...mathSpanGenerators,
            // Replace the built-in `pre` node: markdown_widget's CodeBlockNode
            // dereferences `attributes['class']!` for every fence without a
            // language, logging "get language error:Null check operator used on a
            // null value". This node reads the language defensively instead.
            SpanNodeGeneratorWithTag(
              tag: MarkdownTag.pre.name,
              generator: (e, config, visitor) =>
                  _SafeCodeBlockNode(e, config.pre, visitor, codeBackground, codeToolbar),
            ),
            // Render `>` block quotes in italic. BlockquoteConfig has no font
            // style knob, so subclass the node and tweak its inherited style.
            SpanNodeGeneratorWithTag(
              tag: MarkdownTag.blockquote.name,
              generator: (e, config, visitor) =>
                  _ItalicBlockquoteNode(config.blockquote, visitor),
            ),
          ],
        ),
      );
    },
  );
}

/// Builds the widget for a single rendered text run.
///
/// `SelectionArea` concatenates the plain text of neighbouring paragraphs with
/// no separator, so copying a multi-paragraph message used to paste everything
/// onto one line. An invisible, zero-height paragraph holding a newline is put
/// right after the text: the newline joins the clipboard content, while its
/// height leaves the layout untouched.
Widget _selectableBlock(InlineSpan span) {
  final text = Text.rich(span);
  // Container blocks (lists, tables, code fences, rules) are widget spans whose
  // text lives in nested paragraphs; a break here would only append an empty
  // line after the block.
  if (span is WidgetSpan) return text;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [text, const _LineBreak()],
  );
}

/// A zero-height paragraph containing a single newline. See [_selectableBlock].
class _LineBreak extends StatelessWidget {
  const _LineBreak();

  @override
  Widget build(BuildContext context) => const SizedBox(height: 0, child: Text('\n'));
}

/// Like [BlockquoteNode], but forces italic text for `>` block quotes.
class _ItalicBlockquoteNode extends BlockquoteNode {
  _ItalicBlockquoteNode(super.config, super.visitor);

  @override
  TextStyle? get style {
    final base = super.style;
    return base == null
        ? const TextStyle(fontStyle: FontStyle.italic)
        : base.copyWith(fontStyle: FontStyle.italic);
  }
}

class _SafeCodeBlockNode extends ElementNode {
  _SafeCodeBlockNode(this.element, this.preConfig, this.visitor, this.background, this.toolbar);
  final bool toolbar;

  final dynamic element;
  final PreConfig preConfig;
  final WidgetVisitor visitor;
  final Color? background;

  @override
  InlineSpan build() {
    final content = element.textContent as String;
    final language = _languageOf(element);
    final lines = content
        .trim()
        .split(visitor.splitRegExp ?? WidgetVisitor.defaultSplitRegExp);
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    final decoration = preConfig.decoration;
    final baseColor =
        background ?? (decoration is BoxDecoration ? decoration.color : null);
    final widget = Container(
      width: double.infinity,
      margin: preConfig.margin,
      padding: preConfig.padding,
      decoration: BoxDecoration(
        color: baseColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        // The fence is one text run joined by real newlines rather than one
        // widget per line: a copy/selection carries the line breaks along,
        // which separate widgets would lose.
        //
        // It deliberately does NOT go through `visitor.richTextBuilder`: that
        // builder appends a hidden zero-height "\n" paragraph, and inside this
        // widget span it would sit in the placeholder subtree, where its
        // degenerate bounding box breaks the order `SelectionArea` uses to
        // link selectables — every paragraph after the fence would stop being
        // selectable. The newline that separates the fence from the next block
        // already comes from the break this block gets at the top level.
        child: Text.rich(
          TextSpan(
            children: [
              for (var i = 0; i < lines.length; i++) ...[
                if (i > 0) TextSpan(text: '\n', style: style),
                ...highLightSpans(
                  lines[i],
                  language: language,
                  theme: preConfig.theme,
                  textStyle: style,
                  styleNotMatched: preConfig.styleNotMatched,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (!toolbar) return WidgetSpan(child: widget);
    return WidgetSpan(
      child: Container(
        margin:const EdgeInsets.symmetric(vertical:8),
        decoration:BoxDecoration(color:baseColor,borderRadius:BorderRadius.circular(16)),
        padding:const EdgeInsets.fromLTRB(10,4,10,10),
        child:Column(mainAxisSize:MainAxisSize.min,children:[
          SelectionContainer.disabled(child:Row(children:[
            const SizedBox(width:6),const Icon(Icons.code,size:17), const SizedBox(width:8),
            Expanded(child:Text(language=='plaintext'?'纯文本':language,style:const TextStyle(fontSize:13,fontWeight:FontWeight.w500))),
            IconButton(tooltip:'复制代码',icon:const Icon(Icons.copy_outlined,size:16),
              onPressed:()=>Clipboard.setData(ClipboardData(text:content))),
          ])),widget,
        ]),
      ),
    );
  }

  /// Extracts the fence language (e.g. `language-dart` -> `dart`), falling back
  /// to plaintext, without throwing when the info string is absent.
  String _languageOf(dynamic element) {
    try {
      final children = element.children as List?;
      final first = (children != null && children.isNotEmpty) ? children.first : null;
      final attrs = first?.attributes as Map?;
      final cls = attrs?['class'] as String?;
      if (cls == null || cls.isEmpty) return 'plaintext';
      return cls.contains('-') ? cls.split('-').last : cls;
    } catch (_) {
      return 'plaintext';
    }
  }

  @override
  TextStyle get style {
    // Drop the inherited color: it would otherwise override the syntax theme
    // (and, in dark mode, paint the app's light body color on the light code
    // background). Plain code text then inherits the ambient text color, which
    // already matches the background brightness.
    final merged = preConfig.textStyle.merge(parentStyle);
    return TextStyle(
      inherit: merged.inherit,
      fontFamily: merged.fontFamily,
      fontFamilyFallback: merged.fontFamilyFallback,
      fontSize: merged.fontSize,
      fontWeight: merged.fontWeight,
      fontStyle: merged.fontStyle,
      letterSpacing: merged.letterSpacing,
      wordSpacing: merged.wordSpacing,
      height: merged.height,
      decoration: merged.decoration,
    );
  }
}

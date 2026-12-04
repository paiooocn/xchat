import 'package:flutter/material.dart';

/// 侧栏（会话 / 笔记 Tab）的标签筛选 chip。
///
/// 选中态**不显示对钩**，改为**蓝色填充 + 白字**（写法与模板页的 AI 专长 badge
/// 一致：`showCheckmark: false` + 显式 `selectedColor`），两处 Tab 共用同一个组件，
/// 免得两边样式漂移。
class TagFilterChip extends StatelessWidget {
  const TagFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;

  /// 选中时的填充色（Material Blue 700，深浅色都用同一个蓝）。
  static const Color selectedColor = Color(0xFF1976D2);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FilterChip(
      label: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          // 选中态白字压在蓝底上；未选中沿用 chipTheme 的 onSurfaceVariant。
          color: selected ? Colors.white : null,
        ),
      ),
      selected: selected,
      showCheckmark: false,
      selectedColor: selectedColor,
      // 选中时描边跟着变蓝，否则蓝底外面还套一圈灰边显得脏。
      side: selected ? const BorderSide(color: selectedColor) : null,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: onSelected,
    );
  }
}

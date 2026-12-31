import 'agent_workspace.dart';

/// Timing of a logical working cycle, not model latency or report delivery.
/// UTC instants are stored in the task and copied to each completion report.
class AgentTaskTiming {
  static DateTime? _instant(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  static String _local(DateTime? instant) {
    if (instant == null) return '未知（历史记录缺失）';
    final local = instant.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final offset = local.timeZoneOffset;
    final minutes = offset.inMinutes.abs();
    final zone =
        'UTC${offset.isNegative ? '-' : '+'}${two(minutes ~/ 60)}:${two(minutes % 60)}';
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)} ($zone)';
  }

  static String _span(DateTime? start, DateTime? end) {
    if (start == null || end == null) return '未知（历史记录缺失）';
    final duration = end.difference(start);
    if (duration.isNegative) return '未知（系统时间异常）';
    if (duration.inSeconds == 0) return '不到 1 秒';
    return [
      if (duration.inDays > 0) '${duration.inDays} 天',
      if (duration.inHours % 24 > 0) '${duration.inHours % 24} 小时',
      if (duration.inMinutes % 60 > 0) '${duration.inMinutes % 60} 分钟',
      '${duration.inSeconds % 60} 秒',
    ].join(' ');
  }

  static String reportText(AgentJson timing) {
    final start = _instant(timing['startedAt']);
    final end = _instant(timing['endedAt']);
    return '**任务计时（系统记录）**\n\n'
        '- 开始时间：${_local(start)}\n'
        '- 结束时间：${_local(end)}\n'
        '- 总耗时：${_span(start, end)}'
        '（不含首次排队，含开始后的等待、暂停及重试）';
  }
}

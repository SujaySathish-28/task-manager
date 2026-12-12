import 'package:intl/intl.dart';

const List<String> _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String formatDate(DateTime value) {
  return '${_months[value.month - 1]} ${value.day}, ${value.year}';
}

String formatTime(DateTime value) {
  return DateFormat.jm().format(value);
}

String formatLongDate(DateTime value) {
  return DateFormat('EEEE, MMM d').format(value);
}

String formatDateTime(DateTime? value) {
  if (value == null) return 'No due date';
  return '${formatDate(value)} at ${formatTime(value)}';
}

String formatShortDue(DateTime? value) {
  if (value == null) return 'No due date';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final date = DateTime(value.year, value.month, value.day);
  final difference = date.difference(today).inDays;
  final prefix = switch (difference) {
    0 => 'Today',
    1 => 'Tomorrow',
    -1 => 'Yesterday',
    _ => formatDate(value),
  };
  return '$prefix, ${formatTime(value)}';
}

String greetingFor(DateTime now) {
  if (now.hour < 12) return 'Good morning';
  if (now.hour < 17) return 'Good afternoon';
  return 'Good evening';
}

String _firstLetter(String value) {
  return value.isEmpty ? '' : value.substring(0, 1).toUpperCase();
}

String initialsFor(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return _firstLetter(parts.first);
  return '${_firstLetter(parts.first)}${_firstLetter(parts.last)}';
}

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/notifications/notification_service.dart';

void main() {
  group('NotificationService id helpers', () {
    test('reminder ids are stable and stay in the reminder range', () {
      final first = NotificationService.reminderNotificationId('reminder-1');
      final second = NotificationService.reminderNotificationId('reminder-1');
      final other = NotificationService.reminderNotificationId('reminder-2');

      expect(first, second);
      expect(first, isNot(other));
      expect(first, inInclusiveRange(100000000, 349999999));
      expect(other, inInclusiveRange(100000000, 349999999));
    });

    test('task ids are stable and never overlap reminder ids', () {
      final task = NotificationService.taskNotificationId('task-1');
      final reminder = NotificationService.reminderNotificationId('task-1');

      expect(task, NotificationService.taskNotificationId('task-1'));
      expect(task, inInclusiveRange(400000000, 649999999));
      expect(task, isNot(reminder));
    });
  });
}

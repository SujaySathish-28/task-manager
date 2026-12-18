import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/models/alarm_item.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/section_card.dart';
import '../data/alarm_repository.dart';
import 'alarm_controller.dart';

class AlarmsScreen extends StatelessWidget {
  const AlarmsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AlarmController>();
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent, title: const Text('Alarms'), actions: [IconButton(onPressed: () => _openEditor(context), icon: const Icon(Icons.add_alarm_rounded))]),
      floatingActionButton: FloatingActionButton(onPressed: () => _openEditor(context), child: const Icon(Icons.add)),
      body: AppBackdrop(child: controller.items.isEmpty
          ? const EmptyState(icon: Icons.alarm_off_rounded, title: 'No alarms', message: 'Schedule an alarm for important moments.')
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
              itemCount: controller.items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final alarm = controller.items[index];
                final time = TimeOfDay(hour: alarm.hour, minute: alarm.minute).format(context);
                return SectionCard(child: Row(children: [
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(time, style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 4),
                    Text(alarm.label.isEmpty ? 'Alarm' : alarm.label),
                    Text(_repeatLabel(alarm), style: Theme.of(context).textTheme.bodySmall),
                  ])),
                  Switch.adaptive(value: alarm.enabled, onChanged: (v) => controller.toggle(alarm, v)),
                  PopupMenuButton<String>(onSelected: (value) async {
                    if (value == 'edit') await _openEditor(context, alarm: alarm);
                    if (value == 'delete') await controller.delete(alarm.id);
                  }, itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Edit')), PopupMenuItem(value: 'delete', child: Text('Delete'))]),
                ]));
              },
            )),
    );
  }

  static String _repeatLabel(AlarmItem alarm) {
    switch (alarm.repeat) {
      case AlarmRepeat.once: return 'Once';
      case AlarmRepeat.daily: return 'Daily';
      case AlarmRepeat.weekdays: return 'Weekdays';
      case AlarmRepeat.weekly: return 'Weekly';
    }
  }

  Future<void> _openEditor(BuildContext context, {AlarmItem? alarm}) async {
    await showModalBottomSheet<void>(context: context, isScrollControlled: true, useSafeArea: true, shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))), builder: (_) => _AlarmEditor(alarm: alarm));
  }
}

class _AlarmEditor extends StatefulWidget {
  const _AlarmEditor({this.alarm});
  final AlarmItem? alarm;
  @override
  State<_AlarmEditor> createState() => _AlarmEditorState();
}

class _AlarmEditorState extends State<_AlarmEditor> {
  late TimeOfDay _time;
  late TextEditingController _label;
  late AlarmRepeat _repeat;
  late int _weekday;

  @override
  void initState() {
    super.initState();
    _time = TimeOfDay(hour: widget.alarm?.hour ?? 7, minute: widget.alarm?.minute ?? 0);
    _label = TextEditingController(text: widget.alarm?.label ?? '');
    _repeat = widget.alarm?.repeat ?? AlarmRepeat.once;
    _weekday = widget.alarm?.weekday ?? DateTime.now().weekday;
  }
  @override
  void dispose() { _label.dispose(); super.dispose(); }

  static const _weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.alarm == null ? 'New alarm' : 'Edit alarm', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        ListTile(contentPadding: EdgeInsets.zero, title: const Text('Time'), subtitle: Text(_time.format(context)), trailing: const Icon(Icons.schedule), onTap: () async {
          final picked = await showTimePicker(context: context, initialTime: _time);
          if (picked != null) setState(() => _time = picked);
        }),
        TextField(controller: _label, decoration: const InputDecoration(labelText: 'Label', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        DropdownButtonFormField<AlarmRepeat>(initialValue: _repeat, decoration: const InputDecoration(labelText: 'Repeat', border: OutlineInputBorder()), items: const [
          DropdownMenuItem(value: AlarmRepeat.once, child: Text('Once')),
          DropdownMenuItem(value: AlarmRepeat.daily, child: Text('Daily')),
          DropdownMenuItem(value: AlarmRepeat.weekdays, child: Text('Weekdays (Mon-Fri)')),
          DropdownMenuItem(value: AlarmRepeat.weekly, child: Text('Weekly')),
        ], onChanged: (v) => setState(() => _repeat = v ?? AlarmRepeat.once)),
        if (_repeat == AlarmRepeat.weekly) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(initialValue: _weekday, decoration: const InputDecoration(labelText: 'Day of week', border: OutlineInputBorder()), items: [
            for (var day = DateTime.monday; day <= DateTime.sunday; day++)
              DropdownMenuItem(value: day, child: Text(_weekdayNames[day - 1])),
          ], onChanged: (v) => setState(() => _weekday = v ?? _weekday)),
        ],
        const SizedBox(height: 16),
        FilledButton(onPressed: () async {
          final controller = context.read<AlarmController>();
          final alarm = widget.alarm?.copyWith(label: _label.text.trim(), hour: _time.hour, minute: _time.minute, repeat: _repeat, weekday: _weekday, enabled: true)
              ?? LocalAlarmRepository.create(label: _label.text.trim(), hour: _time.hour, minute: _time.minute, repeat: _repeat, weekday: _weekday);
          await controller.save(alarm);
          if (!context.mounted) return;
          final error = controller.error;
          if (error != null) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
            return;
          }
          Navigator.of(context).pop();
        }, child: const Text('Save alarm')),
      ])),
    );
  }
}

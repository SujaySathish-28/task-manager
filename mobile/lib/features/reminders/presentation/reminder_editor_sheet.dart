import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/models/reminder_item.dart';
import '../../../core/utils/date_formatters.dart';
import '../../tasks/presentation/task_controller.dart';
import 'reminder_controller.dart';

Future<void> showReminderEditor(BuildContext context, {ReminderItem? reminder}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (_) => _ReminderEditor(reminder: reminder),
  );
}

class _ReminderEditor extends StatefulWidget {
  const _ReminderEditor({this.reminder});
  final ReminderItem? reminder;
  @override
  State<_ReminderEditor> createState() => _ReminderEditorState();
}

class _ReminderEditorState extends State<_ReminderEditor> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _notes;
  late DateTime _when;
  String _recurrence = 'none';
  String? _taskId;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final r = widget.reminder;
    _title = TextEditingController(text: r?.title ?? '');
    _notes = TextEditingController(text: r?.notes ?? '');
    _when = r?.remindAt ?? DateTime.now().add(const Duration(hours: 1));
    _recurrence = r?.recurrenceType ?? 'none';
    _taskId = r?.taskId;
  }

  @override
  void dispose() { _title.dispose(); _notes.dispose(); super.dispose(); }

  Future<void> _pick() async {
    final date = await showDatePicker(context: context, initialDate: _when, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime(2100));
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_when));
    if (time == null || !mounted) return;
    setState(() => _when = DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final controller = context.read<ReminderController>();
    final ok = widget.reminder == null
        ? await controller.create(ReminderDraft(title: _title.text, notes: _notes.text, remindAt: _when, taskId: _taskId, recurrenceType: _recurrence))
        : await controller.update(widget.reminder!.id, ReminderDraft(title: _title.text, notes: _notes.text, remindAt: _when, taskId: _taskId, recurrenceType: _recurrence).toJson());
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Navigator.of(context).pop();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(controller.error ?? 'Could not save reminder.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = context.watch<TaskController>().tasks;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, bottom + 20),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(widget.reminder == null ? 'New reminder' : 'Edit reminder', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          TextFormField(controller: _title, decoration: const InputDecoration(labelText: 'Title', border: OutlineInputBorder()), validator: (v) => (v == null || v.trim().isEmpty) ? 'Title is required' : null),
          const SizedBox(height: 12),
          TextFormField(controller: _notes, decoration: const InputDecoration(labelText: 'Notes (optional)', border: OutlineInputBorder()), maxLines: 2),
          const SizedBox(height: 12),
          ListTile(contentPadding: EdgeInsets.zero, title: const Text('Remind at'), subtitle: Text(formatDateTime(_when)), trailing: const Icon(Icons.schedule), onTap: _pick),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(initialValue: _recurrence, decoration: const InputDecoration(labelText: 'Repeat', border: OutlineInputBorder()), items: const [
            DropdownMenuItem(value: 'none', child: Text('Once')),
            DropdownMenuItem(value: 'daily', child: Text('Daily')),
            DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
            DropdownMenuItem(value: 'monthly', child: Text('Monthly')),
          ], onChanged: (v) => setState(() => _recurrence = v ?? 'none')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(initialValue: tasks.any((t) => t.id == _taskId) ? _taskId : null, decoration: const InputDecoration(labelText: 'Linked task (optional)', border: OutlineInputBorder()), items: [
            const DropdownMenuItem<String?>(value: null, child: Text('No linked task')),
            ...tasks.map((t) => DropdownMenuItem<String?>(value: t.id, child: Text(t.title, overflow: TextOverflow.ellipsis))),
          ], onChanged: (v) => setState(() => _taskId = v)),
          const SizedBox(height: 18),
          FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save reminder')),
        ])),
      ),
    );
  }
}

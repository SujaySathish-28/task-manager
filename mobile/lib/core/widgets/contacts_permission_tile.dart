import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import 'section_card.dart';

/// Lets the user grant or review Contacts access used for contact lookup/calls.
class ContactsPermissionTile extends StatefulWidget {
  const ContactsPermissionTile({
    super.key,
    this.description =
        'Only used when you ask the assistant to find or call a contact. '
        'Contacts stay on the device.',
  });

  final String description;

  @override
  State<ContactsPermissionTile> createState() => _ContactsPermissionTileState();
}

class _ContactsPermissionTileState extends State<ContactsPermissionTile> {
  PermissionStatus? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final status = await Permission.contacts.status;
      if (!mounted) return;
      setState(() => _status = status);
    } catch (_) {
      if (!mounted) return;
      setState(() => _status = PermissionStatus.denied);
    }
  }

  Future<void> _request() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final status = await Permission.contacts.request();
      if (status.isPermanentlyDenied) {
        await openAppSettings();
      }
      if (!mounted) return;
      setState(() => _status = status);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not update contacts permission.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSettings() async {
    await openAppSettings();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = _status;
    final granted = status?.isGranted ?? false;
    final blocked = status?.isPermanentlyDenied ?? false;
    final statusLabel = granted
        ? 'Allowed'
        : blocked
        ? 'Blocked in system settings'
        : 'Not allowed yet';
    return SectionCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 12, 16),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: granted
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(15),
            ),
            child: Icon(
              granted ? Icons.contacts_rounded : Icons.contact_page_outlined,
              color: granted ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Contacts access',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  statusLabel,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: granted ? scheme.primary : scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  widget.description,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            TextButton(
              onPressed: granted || blocked ? _openSettings : _request,
              child: Text(granted || blocked ? 'Settings' : 'Allow'),
            ),
        ],
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../state/chat_controller.dart';
import '../theme.dart';

/// Returns true when the report was sent.
Future<bool?> showReportSheet(BuildContext context, {required ChatController chat, required Peer peer, required String roomId}) =>
    showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ReportSheet(chat: chat, peer: peer, roomId: roomId),
    );

class ReportSheet extends StatefulWidget {
  final ChatController chat;
  final Peer peer;
  final String roomId;
  const ReportSheet({super.key, required this.chat, required this.peer, required this.roomId});
  @override
  State<ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<ReportSheet> {
  String? _reason;
  bool _block = true;
  bool _busy = false;
  String? _error;
  final _details = TextEditingController();

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_reason == null) return setState(() => _error = 'Pick a reason.');
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    try {
      await context.read<AppState>().api.report(
            roomId: widget.roomId,
            userId: widget.peer.id,
            reason: _reason!,
            details: _details.text.trim().isEmpty ? null : _details.text.trim(),
            lastMessages: widget.chat.lastForReport(),
            alsoBlock: _block,
          );
      nav.pop(true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(24, 16, 24, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Report ${widget.peer.nickname}', style: t.titleLarge),
            const SizedBox(height: 4),
            Text('The last 20 messages are sent with your report, only for review.', style: t.bodyMedium),
            const SizedBox(height: 12),
            RadioGroup<String>(
              groupValue: _reason,
              onChanged: (v) => setState(() => _reason = v),
              child: Column(children: [
                for (final r in ReportReason.all)
                  RadioListTile<String>(
                    key: Key('reason_${r.code}'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: r.code,
                    title: Text(r.label),
                  ),
              ]),
            ),
            TextField(
              controller: _details,
              maxLength: 500,
              maxLines: 2,
              decoration: const InputDecoration(hintText: 'Anything else? (optional)'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _block,
              onChanged: (v) => setState(() => _block = v ?? true),
              title: const Text('Also block them'),
            ),
            if (_error != null) Text(_error!, style: TextStyle(color: c.danger)),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('send_report'),
              style: FilledButton.styleFrom(backgroundColor: c.danger),
              onPressed: _busy ? null : _send,
              child: const Text('Send report'),
            ),
          ]),
        ),
      ),
    );
  }
}

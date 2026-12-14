import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../src/product.dart';
import '../../src/tickets/ticket_sender.dart';

/// spec 047: "Send feedback" — a problem, a feature idea or a note for the
/// developer, sent as a ticket the owner sees in the owner console.
Future<void> showFeedbackDialog(
  BuildContext context, {
  required TicketSender sender,
  TicketKind kind = TicketKind.problem,
}) => showDialog<void>(
  context: context,
  builder: (context) => FeedbackDialog(sender: sender, initialKind: kind),
);

class FeedbackDialog extends StatefulWidget {
  const FeedbackDialog({
    super.key,
    required this.sender,
    this.initialKind = TicketKind.problem,
  });

  final TicketSender sender;
  final TicketKind initialKind;

  @override
  State<FeedbackDialog> createState() => _FeedbackDialogState();
}

class _FeedbackDialogState extends State<FeedbackDialog> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  late TicketKind _kind = widget.initialKind;
  bool _sending = false;
  String? _titleError;
  String? _bodyError;
  String? _failed;
  int? _sentId;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  String get _bodyHint => switch (_kind) {
    TicketKind.problem =>
      'What did you do, what did you expect, and what happened instead?',
    TicketKind.idea => 'What should it do, and how would it help you?',
    TicketKind.note => 'Write anything you want the developer to read.',
  };

  Future<void> _send() async {
    final title = _title.text.trim();
    final body = _body.text.trim();
    setState(() {
      _titleError = title.length < 3
          ? 'Write a short title (3 characters or more).'
          : null;
      _bodyError = body.length < 10
          ? 'Write the details (10 characters or more).'
          : null;
      _failed = null;
    });
    if (_titleError != null || _bodyError != null) return;
    setState(() => _sending = true);
    final result = await widget.sender.send(
      kind: _kind,
      title: title,
      body: body,
    );
    if (!mounted) return;
    setState(() {
      _sending = false;
      switch (result) {
        case TicketSent(:final id):
          _sentId = id;
        case TicketNotSent(:final reason):
          _failed = reason;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    if (_sentId case final id?) {
      return AlertDialog(
        key: const ValueKey('feedback-sent'),
        title: Row(
          children: [
            Icon(Icons.check_circle_outline, color: c.success),
            const SizedBox(width: XSpace.s2),
            Expanded(child: Text('Thank you. Ticket #$id was sent.')),
          ],
        ),
        content: const Text(
          'We read every ticket. If we need more details, we answer at your '
          'account email.',
        ),
        actions: [
          XButton(label: 'Close', onPressed: () => Navigator.of(context).pop()),
        ],
      );
    }
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.feedback_outlined),
          SizedBox(width: XSpace.s2),
          Expanded(child: Text('Send feedback')),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, minWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Help us make $productName better. Every ticket is read by '
                'the person who builds the app.',
              ),
              const SizedBox(height: XSpace.s3),
              RadioGroup<TicketKind>(
                groupValue: _kind,
                onChanged: (v) {
                  if (!_sending) setState(() => _kind = v ?? _kind);
                },
                child: Column(
                  children: [
                    for (final k in TicketKind.values)
                      RadioListTile<TicketKind>(
                        key: ValueKey('feedback-kind-${k.name}'),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: k,
                        enabled: !_sending,
                        title: Text(k.label),
                        subtitle: Text(k.hint),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: XSpace.s2),
              TextField(
                key: const ValueKey('feedback-title'),
                controller: _title,
                enabled: !_sending,
                maxLength: TicketSender.maxTitle,
                decoration: InputDecoration(
                  labelText: 'Title',
                  counterText: '',
                  errorText: _titleError,
                ),
              ),
              const SizedBox(height: XSpace.s2),
              TextField(
                key: const ValueKey('feedback-body'),
                controller: _body,
                enabled: !_sending,
                minLines: 4,
                maxLines: 8,
                maxLength: TicketSender.maxBody,
                decoration: InputDecoration(
                  labelText: 'Details',
                  hintText: _bodyHint,
                  counterText: '',
                  errorText: _bodyError,
                ),
              ),
              const SizedBox(height: XSpace.s2),
              const XNote(
                'The ticket has what you write, the app version, your OS and '
                'your account email (so we can answer). Nothing from your '
                'projects, keys or Apple account is sent.',
                icon: Icons.privacy_tip_outlined,
              ),
              if (_failed case final reason?) ...[
                const SizedBox(height: XSpace.s2),
                Text(
                  reason,
                  key: const ValueKey('feedback-error'),
                  style: XType.body.copyWith(color: c.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        XButton(
          label: 'Cancel',
          variant: XButtonVariant.text,
          onPressed: _sending ? null : () => Navigator.of(context).pop(),
        ),
        XButton(
          label: 'Send ticket',
          icon: Icons.send_outlined,
          loading: _sending,
          loadingLabel: 'Sending…',
          onPressed: _sending ? null : _send,
        ),
      ],
    );
  }
}

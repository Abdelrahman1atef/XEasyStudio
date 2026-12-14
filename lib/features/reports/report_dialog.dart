import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../src/product.dart';
import '../../src/reports/error_report.dart';
import '../../src/reports/error_reporter.dart';

/// "Send a report?" (owner request 2026-11-11): shown when the app hits a bug
/// or a build or setup fails, while the user's choice is "Ask each time".
/// Returns how the send ended, or null when the user said Don't send.
Future<SendResult?> showReportDialog(
  BuildContext context, {
  required ErrorReporter reporter,
  required ErrorReport report,
}) => showDialog<SendResult?>(
  context: context,
  barrierDismissible: false,
  builder: (context) => ReportDialog(reporter: reporter, report: report),
);

/// What the user is asked, with the note box, "Show what is sent" and
/// "Always send without asking".
class ReportDialog extends StatefulWidget {
  const ReportDialog({super.key, required this.reporter, required this.report});

  final ErrorReporter reporter;
  final ErrorReport report;

  @override
  State<ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<ReportDialog> {
  final _note = TextEditingController();
  bool _always = false;
  bool _showSent = false;
  bool _sending = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  String get _heading => switch (widget.report.kind) {
    ReportKind.crash => '$productName ran into a problem',
    ReportKind.build => 'The build failed',
    ReportKind.setup => 'Setup failed',
  };

  String get _why => switch (widget.report.kind) {
    ReportKind.crash =>
      'Something went wrong inside the app. Send a report so we can fix it.',
    ReportKind.build =>
      'Send this error so we can see why it failed, for example a native '
          'plugin that does not build yet, and fix it.',
    ReportKind.setup =>
      'Send this error so we can see why the installation failed and fix it.',
  };

  Future<void> _send() async {
    setState(() => _sending = true);
    final result = await widget.reporter.send(
      widget.report,
      note: _note.text,
      always: _always,
    );
    if (mounted) Navigator.of(context).pop(result);
  }

  void _dontSend() {
    widget.reporter.dismiss(widget.report);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final report = widget.report;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            report.kind == ReportKind.crash
                ? Icons.bug_report_outlined
                : Icons.error_outline,
            color: c.error,
          ),
          const SizedBox(width: XSpace.s2),
          Expanded(child: Text(_heading)),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_why),
              const SizedBox(height: XSpace.s3),
              Container(
                padding: const EdgeInsets.all(XSpace.s3),
                decoration: BoxDecoration(
                  color: c.error.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(XRadius.md),
                  border: Border.all(color: c.error.withValues(alpha: 0.3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      report.title,
                      style: XType.body.copyWith(
                        color: c.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (report.message != null &&
                        report.message != report.title) ...[
                      const SizedBox(height: XSpace.s1),
                      Text(
                        report.message!.split('\n').first,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: XType.mono.copyWith(
                          color: c.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: XSpace.s3),
              TextField(
                key: const ValueKey('report-note'),
                controller: _note,
                minLines: 2,
                maxLines: 4,
                maxLength: 2000,
                enabled: !_sending,
                decoration: const InputDecoration(
                  labelText: 'What were you doing? (optional)',
                  counterText: '',
                ),
              ),
              const SizedBox(height: XSpace.s2),
              XNote(
                'The report has the error, the failed step, the last lines of '
                'the output, the names and versions of the project\'s native '
                'plugins, the app and engine versions and your OS, and your '
                'account email if you are signed in. Keys, passwords, emails '
                'in the output, your user folder and PC name are masked. It '
                'never has your code, project files, Apple credentials or '
                'licence key.',
                icon: Icons.privacy_tip_outlined,
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () => setState(() => _showSent = !_showSent),
                  icon: Icon(
                    _showSent ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  label: Text(
                    _showSent ? 'Hide what is sent' : 'Show what is sent',
                  ),
                ),
              ),
              if (_showSent)
                Container(
                  key: const ValueKey('report-preview'),
                  constraints: const BoxConstraints(maxHeight: 260),
                  padding: const EdgeInsets.all(XSpace.s2),
                  decoration: BoxDecoration(
                    color: c.console,
                    borderRadius: BorderRadius.circular(XRadius.md),
                    border: Border.all(color: c.border),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      report.withNote(_note.text).preview,
                      style: XType.mono.copyWith(
                        color: c.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              CheckboxListTile(
                key: const ValueKey('report-always'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _always,
                onChanged: _sending
                    ? null
                    : (v) => setState(() => _always = v ?? false),
                title: const Text('Always send reports without asking'),
                subtitle: const Text('You can change this in Settings.'),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
          ),
        ),
      ),
      actions: [
        XButton(
          label: "Don't send",
          variant: XButtonVariant.text,
          onPressed: _sending ? null : _dontSend,
        ),
        XButton(
          label: 'Send report',
          icon: Icons.send_outlined,
          loading: _sending,
          loadingLabel: 'Sending…',
          onPressed: _sending ? null : _send,
        ),
      ],
    );
  }
}

/// The line shown after a send, for a snackbar.
String sendResultText(SendResult result) => switch (result) {
  SendResult.sent => 'Report sent. Thank you.',
  SendResult.refused => 'The report could not be accepted.',
  SendResult.failed =>
    'No connection. The report will be sent the next time $productName starts.',
};

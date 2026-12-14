import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import '../design_system/theme/x_theme.dart';
import '../features/common/brand_splash.dart';
import '../features/workbench/ide_shell.dart';
import '../features/reports/report_dialog.dart';
import '../src/product.dart';
import '../src/state/settings.dart';
import '../src/workbench/ide_settings.dart';
import 'services.dart';
import '../features/account/online_gate.dart';
import '../features/account/sign_in_gate.dart';
import 'shell.dart';

/// The XCross Studio application (feature 013 design system).
class StudioApp extends StatefulWidget {
  const StudioApp({
    super.key,
    required this.services,
    this.startupChecks = true,
    this.splash = false,
  });

  final StudioServices services;

  /// Run the doctor, version and device listing on start (off in tests).
  final bool startupChecks;

  /// Show the brand intro at launch (spec 046; main.dart turns it on). It
  /// covers the app, which starts up underneath without waiting for it.
  final bool splash;

  @override
  State<StudioApp> createState() => _StudioAppState();
}

class _StudioAppState extends State<StudioApp> {

  // Closing the window ends every job first: a background `devices --watch`
  // would otherwise keep running, and keep the app's CLI file locked.
  late final AppLifecycleListener _lifecycle;

  // Error reports: the "Send a report?" window and the short notices can show
  // over any screen, the sign-in screen included.
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  bool _reportOpen = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onExitRequested: _stopJobs);
    services.reports.addListener(_reportsChanged);
  }

  @override
  void didUpdateWidget(StudioApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.services != widget.services) {
      oldWidget.services.reports.removeListener(_reportsChanged);
      services.reports.addListener(_reportsChanged);
    }
  }

  void _reportsChanged() {
    final notice = services.reports.takeNotice();
    if (notice != null) _say(notice);
    if (_reportOpen || services.reports.pending == null) return;
    // After this frame: a report can arrive while a frame is being built.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _askNext())
      ..scheduleFrame();
  }

  Future<void> _askNext() async {
    final reporter = services.reports;
    final report = reporter.pending;
    final context = _navigator.currentContext;
    if (_reportOpen || report == null || context == null || !mounted) return;
    _reportOpen = true;
    try {
      final result = await showReportDialog(
        context,
        reporter: reporter,
        report: report,
      );
      if (result != null) _say(sendResultText(result));
    } finally {
      _reportOpen = false;
    }
    // A report that was waiting behind this one.
    if (reporter.pending != null && mounted) unawaited(_askNext());
  }

  void _say(String text) =>
      _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));

  Future<AppExitResponse> _stopJobs() async {
    // Feature 048: put the iPhone's USB mode back before the app's helpers end
    // (a killed helper leaves the iPhone in capture mode until it is replugged).
    await widget.services.deviceScreen.shutdown().timeout(
      const Duration(seconds: 10),
      onTimeout: () {},
    );
    await Future.wait([
      widget.services.jobs.stopAll(),
      // spec 044: the analysis server, terminals and IDE tasks.
      widget.services.ide.runExitHooks(),
    ]).timeout(const Duration(seconds: 3), onTimeout: () => <void>[]);
    return AppExitResponse.exit;
  }

  /// spec 044: the IDE workbench or the classic page layout.
  Widget _shell() => services.ide.settings.effectiveLayout == WindowLayout.ide
      ? IdeShell(startupChecks: startupChecks)
      : StudioShell(startupChecks: startupChecks);

  @override
  void dispose() {
    services.reports.removeListener(_reportsChanged);
    _lifecycle.dispose();
    super.dispose();
  }

  StudioServices get services => widget.services;

  bool get startupChecks => widget.startupChecks;

  @override
  Widget build(BuildContext context) => Services(
    services: services,
    child: ListenableBuilder(
      listenable: Listenable.merge([
        services.settings,
        services.ide.settings.layoutListenable,
      ]),
      builder: (context, _) => MaterialApp(
        navigatorKey: _navigator,
        scaffoldMessengerKey: _messenger,
        title: productName,
        debugShowCheckedModeBanner: false,
        theme: xLightTheme(),
        darkTheme: xDarkTheme(),
        builder: (context, child) =>
            widget.splash ? BrandSplash(child: child!) : child!,
        themeMode: switch (services.settings.theme) {
          ThemePreference.dark => ThemeMode.dark,
          ThemePreference.light => ThemeMode.light,
          ThemePreference.system => ThemeMode.system,
        },
        home: services.account == null
            ? _shell()
            : ListenableBuilder(
                listenable: services.account!,
                builder: (context, _) => ListenableBuilder(
                  listenable: services.licence,
                  builder: (context, _) =>
                      services.account!.signedIn || services.licence.hasKey
                      ? OnlineGate(licence: services.licence, child: _shell())
                      : SignInGate(
                          account: services.account!,
                          licence: services.licence,
                          campaign: services.publicCampaign,                        ),
                ),
              ),
      ),
    ),
  );
}

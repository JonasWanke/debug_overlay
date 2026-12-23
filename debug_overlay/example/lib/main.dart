// ignore_for_file: avoid_redundant_argument_values

import 'dart:math';

import 'package:black_hole_flutter/black_hole_flutter.dart';
import 'package:collection/collection.dart';
import 'package:debug_overlay/debug_overlay.dart';
import 'package:debug_overlay_device_info_plus/debug_overlay_device_info_plus.dart';
import 'package:debug_overlay_dio/debug_overlay_dio.dart';
import 'package:debug_overlay_file_browser/debug_overlay_file_browser.dart';
import 'package:debug_overlay_http/debug_overlay_http.dart';
import 'package:debug_overlay_package_info_plus/debug_overlay_package_info_plus.dart';
import 'package:debug_overlay_shared_preferences/debug_overlay_shared_preferences.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

final logs = LogCollection(
  // Default values:
  maximumSize: 500,
  onlyStoreLogsInDebugMode: true,
);
final networkRequests = NetworkRequestCollection();
final httpClient = DebugHttpClient(networkRequests);
final dioClient = Dio()..interceptors.add(DebugDioInterceptor(networkRequests));
final mediaOverrideState = ValueNotifier(MediaOverrideState());

final supportedLocales = kMaterialSupportedLanguages
    .sorted()
    .map(Locale.new)
    .toList();

void main() {
  if (kDebugMode) {
    DebugOverlay.prependTool(
      MediaOverrideDebugTool(
        mediaOverrideState,
        // To support overriding locales, this value must be set and should
        // contain the same locales as passed to [MaterialApp.supportedLocales],
        // [CupertinoApp.supportedLocales] or [WidgetsApp.supportedLocales].
        supportedLocales: supportedLocales,
      ),
    );
    DebugOverlay.appendTool(
      LogsDebugTool(
        logs,
        history: _logHistory,
        onExport: (context) => _fakeExport(context, 'current session'),
      ),
    );
    DebugOverlay.appendTool(NetworkDebugTool(networkRequests));
    DebugOverlay.appendTool(SharedPreferencesDebugTool());
    DebugOverlay.appendTool(FileBrowserDebugTool());
    DebugOverlay.appendTool(PackageInfoDebugTool());
    DebugOverlay.appendTool(DeviceInfoDebugTool());
  }

  runApp(const MyApp());
}

/// Fake past sessions; a real app would read them from, e.g., log files.
final _logHistory = LogHistory(
  loadSessions: () async {
    // Simulate reading from disk to show the loading indicator.
    await Future<void>.delayed(const Duration(milliseconds: 500));

    final now = DateTime.now();
    return [
      _fakeSession(now.subtract(const Duration(hours: 2)), logCount: 20),
      _fakeSession(now.subtract(const Duration(days: 1)), logCount: 2000),
      _fakeSession(now.subtract(const Duration(days: 2)), logCount: 0),
      LogSession(
        title: 'Corrupted session',
        subtitle: 'Fails to load',
        loadLogs: () async => throw const FormatException('Invalid JSON'),
        onExport: (context) async =>
            throw const FormatException('Invalid JSON'),
      ),
    ];
  },
  onExportAll: (context) => _fakeExport(context, 'all sessions'),
);

/// A real app would, e.g., share the log files.
Future<void> _fakeExport(BuildContext context, String name) async {
  final messenger = ScaffoldMessenger.of(context);
  await Future<void>.delayed(const Duration(seconds: 1));
  messenger.showSnackBar(SnackBar(content: Text('Exported $name')));
}

LogSession _fakeSession(DateTime start, {required int logCount}) {
  return LogSession(
    title: start.toString().split('.').first,
    subtitle: '$logCount logs',
    onExport: (context) => _fakeExport(context, 'session from $start'),
    loadLogs: () async {
      await Future<void>.delayed(const Duration(milliseconds: 500));

      return List.generate(logCount, (index) {
        final isError = index % 10 == 9;
        return Log(
          level: isError
              ? .error
              : const <DiagnosticLevel>[.debug, .info, .warning][index % 3],
          timestamp: start.add(Duration(seconds: index)),
          message: 'Past log entry #${index + 1}',
          error: isError ? {'code': index, 'reason': 'Fake error'} : null,
        );
      });
    },
  );
}

class const MyApp({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // To use the [MediaOverrideDebugTool], wrap your app in a
    // [ValueListenableBuilder] to access the overridden values:
    return ValueListenableBuilder(
      valueListenable: mediaOverrideState,
      builder: (context, overrideState, child) => MaterialApp(
        title: '🐛 debug_overlay example',

        // You can access overridden values via [overrideState]:
        themeMode: overrideState.themeMode,
        locale: overrideState.locale,

        // This creates the actual [DebugOverlay] (only in debug mode; not in
        // profile oder release mode).
        builder: DebugOverlay.builder(),

        // And the usual customization:
        supportedLocales: supportedLocales,
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const HomePage(),
      ),
    );
  }
}

class const HomePage({super.key}) extends StatelessWidget {
  static final _random = Random();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('🐛 debug_overlay example')),
      body: SizedBox.expand(
        child: Column(
          mainAxisAlignment: .center,
          children: [
            Text('Brightness: ${context.theme.brightness}'),
            const SizedBox(height: 4),
            Text('Locale: ${context.locale}'),
            const SizedBox(height: 16),
            TextButton(onPressed: _createLog, child: const Text('Add log')),
            TextButton(
              onPressed: _requestWithHttp,
              child: const Text('Request via http'),
            ),
            TextButton(
              onPressed: _requestWithDio,
              child: const Text('Request via dio'),
            ),
            const SizedBox(height: 16),
            const ElevatedButton(
              onPressed: DebugOverlay.expand,
              child: Text('Expand Debug Overlay'),
            ),
          ],
        ),
      ),
    );
  }

  /// Creates a single log randomly and appends it to [logs].
  void _createLog() {
    // The last value is `off`, which should only be used for filtering.
    final level = DiagnosticLevel
        .values[_random.nextInt(DiagnosticLevel.values.length - 1)];
    final hasError = _random.nextDouble() >= 0.8;
    final log = Log(
      level: level,
      message: 'Log entry #${logs.logs.length + 1}',
      error: hasError ? ArgumentError.value('bar', 'foo') : null,
      stackTrace: hasError ? StackTrace.current : null,
    );

    // If you use a custom logging solution, you have to also append logs to
    // `debug_overlay`'s LogCollection.
    logs.add(log);
  }

  Future<void> _requestWithHttp() async {
    try {
      await httpClient.get(Uri.https('example.com'));
    } on Object {
      // Errors are shown in the network tool.
    }
  }

  Future<void> _requestWithDio() async {
    try {
      await dioClient.get<Object?>('https://example.com');
    } on Object {
      // Errors are shown in the network tool.
    }
  }
}

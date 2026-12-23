import 'dart:async';

import 'package:debug_overlay/debug_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pumpTool(WidgetTester tester, DebugTool tool) {
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: tool,
            builder: (context, _) =>
                CustomScrollView(slivers: [tool.buildSliver(context)]),
          ),
        ),
      ),
    );
  }

  void press(WidgetTester tester, DebugTool tool, String label) {
    final context = tester.element(find.byType(CustomScrollView));
    tool
        .buildActions(context)
        .whereType<DebugToolButton>()
        .singleWhere((it) => it.label == label)
        .onPressed!();
  }

  Future<void> openMenu(WidgetTester tester, String selected) async {
    await tester.tap(find.text(selected));
    // The loading indicator never settles.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  group('LogsDebugTool history', () {
    testWidgets('switches to a past session and back', (tester) async {
      final tool = LogsDebugTool(
        LogCollection()..add(Log(message: 'Current log')),
        history: LogHistory(
          loadSessions: () async => [
            LogSession(
              title: 'Yesterday',
              loadLogs: () async => [Log(message: 'Old log')],
            ),
          ],
        ),
      );
      await pumpTool(tester, tool);

      await openMenu(tester, 'Current session');
      await tester.tap(find.text('Yesterday'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Old log'), findsOneWidget);
      expect(find.textContaining('Current log'), findsNothing);

      await openMenu(tester, 'Yesterday');
      await tester.tap(find.text('Current session'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Current log'), findsOneWidget);
    });

    testWidgets('shows loading errors', (tester) async {
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(
          loadSessions: () async => throw StateError('Broken'),
        ),
      );
      await pumpTool(tester, tool);

      await openMenu(tester, 'Current session');

      expect(find.textContaining('Broken'), findsOneWidget);
    });

    testWidgets('shows the previous sessions while reloading', (tester) async {
      final reload = Completer<List<LogSession>>();
      var loadCount = 0;
      LogSession session(String title) =>
          LogSession(title: title, loadLogs: () async => []);
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(
          loadSessions: () async =>
              loadCount++ == 0 ? [session('First')] : reload.future,
        ),
      );
      await pumpTool(tester, tool);

      await openMenu(tester, 'Current session');
      // Close the menu again.
      await tester.tap(find.text('Current session').first);
      await tester.pump();
      expect(find.text('First'), findsNothing);
      await openMenu(tester, 'Current session');

      expect(find.text('First'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      reload.complete([session('Second')]);
      await tester.pumpAndSettle();

      expect(find.text('First'), findsNothing);
      expect(find.text('Second'), findsOneWidget);
    });

    testWidgets('keeps loading a session when the menu reopens', (
      tester,
    ) async {
      final completer = Completer<List<Log>>();
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(
          loadSessions: () async => [
            LogSession(title: 'Slow', loadLogs: () => completer.future),
          ],
        ),
      );
      await pumpTool(tester, tool);

      await openMenu(tester, 'Current session');
      await tester.tap(find.text('Slow'));
      await tester.pump();
      // The menu item's callback only runs after the frame.
      await tester.pump();
      await openMenu(tester, 'Slow');
      completer.complete([Log(message: 'Old log')]);
      await tester.pumpAndSettle();

      expect(find.textContaining('Old log'), findsOneWidget);
    });

    testWidgets('exports the selected session and all sessions', (
      tester,
    ) async {
      final exported = <String>[];
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(
          loadSessions: () async => [
            LogSession(
              title: 'Yesterday',
              loadLogs: () async => [],
              onExport: (context) async => exported.add('session'),
            ),
          ],
          onExportAll: (context) async {
            expect(context.mounted, isTrue);
            exported.add('all');
          },
        ),
      );
      await pumpTool(tester, tool);
      expect(find.byTooltip('Export session'), findsNothing);

      await openMenu(tester, 'Current session');
      await tester.tap(find.text('Export all'));
      await tester.pumpAndSettle();

      await openMenu(tester, 'Current session');
      await tester.tap(find.text('Yesterday'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Export session'));
      await tester.pumpAndSettle();

      expect(exported, ['all', 'session']);
    });

    testWidgets('shows export errors', (tester) async {
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(
          loadSessions: () async => [],
          onExportAll: (context) async => throw StateError('Broken'),
        ),
      );
      await pumpTool(tester, tool);

      await openMenu(tester, 'Current session');
      await tester.tap(find.text('Export all'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Export failed'), findsOneWidget);
    });
  });

  group('LogsDebugTool.onExport', () {
    testWidgets('is a header action without a history', (tester) async {
      var exportCount = 0;
      final tool = LogsDebugTool(
        LogCollection(),
        onExport: (context) async => exportCount++,
      );
      await pumpTool(tester, tool);

      press(tester, tool, 'Export session');
      await tester.pumpAndSettle();

      expect(exportCount, 1);
    });

    testWidgets('is next to the session picker with a history', (tester) async {
      var exportCount = 0;
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(loadSessions: () async => []),
        onExport: (context) async => exportCount++,
      );
      await pumpTool(tester, tool);

      await tester.tap(find.byTooltip('Export session'));
      await tester.pumpAndSettle();

      expect(exportCount, 1);
    });

    testWidgets('does not move the picker while exporting', (tester) async {
      final completer = Completer<void>();
      final tool = LogsDebugTool(
        LogCollection(),
        history: LogHistory(
          loadSessions: () async => [],
          onExportAll: (context) => completer.future,
        ),
      );
      await pumpTool(tester, tool);
      Rect arrow() => tester.getRect(find.byIcon(Icons.arrow_drop_down));
      final before = arrow();

      await openMenu(tester, 'Current session');
      await tester.tap(find.text('Export all'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(arrow(), before);

      completer.complete();
      await tester.pumpAndSettle();
    });
  });
}

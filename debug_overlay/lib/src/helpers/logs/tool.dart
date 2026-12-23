import 'dart:async';
import 'dart:convert';

import 'package:black_hole_flutter/black_hole_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:implicitly_animated_list/implicitly_animated_list.dart';
import 'package:json_view/json_view.dart';
import 'package:material_ui/material_ui.dart';

import '../../debug_tool.dart';
import '../../debug_tool_action.dart';
import '../../utils/level_selector.dart';
import 'data.dart';
import 'history.dart';

/// A [DebugTool] that lists the logs of a [LogCollection].
class LogsDebugTool(
  final LogCollection logs, {

  /// The logs of earlier sessions; if `null`, only [logs] are shown.
  final LogHistory? history,

  /// Exports the logs of the current session; if `null`, this isn't offered.
  ///
  /// Past sessions are exported via [LogSession.onExport] instead.
  final LogExportCallback? onExport,

  /// The minimum level of the logs that are shown initially.
  DiagnosticLevel initialMinLevel = .debug,
}) extends DebugTool {
  this
    : _minLevel = initialMinLevel, super(icon: Icons.list_alt, title: 'Logs');

  DiagnosticLevel _minLevel;

  var _isOldestFirst = true;

  /// The past sessions shown in the menu, loaded when it's opened.
  var _sessions = const AsyncSnapshot<List<LogSession>>.waiting();

  /// The selected past session and its logs; `null` for the current session.
  (LogSession, AsyncSnapshot<List<Log>>)? _session;

  // These identify the latest loads so that outdated results are ignored.
  var _sessionsLoadId = 0;
  var _sessionLoadId = 0;

  var _isExporting = false;

  @override
  bool get isSearchable => true;

  @override
  List<DebugToolAction> buildActions(BuildContext context) {
    // `null` while the selected past session isn't loaded.
    final shownLogs = switch (_session) {
      (_, final snapshot) => snapshot.data,
      null => logs.logs,
    };

    // The most important actions come first.
    return [
      diagnosticLevelChoice(
        value: _minLevel,
        onSelected: (level) {
          _minLevel = level;
          notifyListeners();
        },
      ),
      DebugToolButton(
        icon: _isOldestFirst ? Icons.arrow_downward : Icons.arrow_upward,
        label: _isOldestFirst ? 'Show oldest first' : 'Show newest first',
        onPressed: () {
          _isOldestFirst = !_isOldestFirst;
          notifyListeners();
        },
      ),
      DebugToolButton(
        icon: Icons.copy_outlined,
        label: 'Copy logs',
        onPressed: shownLogs == null
            ? null
            : () => _copyLogsToClipboard(context, shownLogs),
      ),
      // With a history, this button is next to the session picker.
      if (onExport case final export? when history == null)
        DebugToolButton(
          icon: Icons.file_upload_outlined,
          label: 'Export session',
          onPressed: _isExporting ? null : () => _export(context, export),
        ),
      if (_session == null)
        DebugToolButton(
          icon: Icons.delete_outlined,
          label: 'Clear logs',
          onPressed: logs.clear,
        ),
    ];
  }

  @override
  Widget buildSliver(BuildContext context) {
    final history = this.history;
    if (history == null) return _buildCurrentSession();

    return SliverMainAxisGroup(
      slivers: [
        PinnedHeaderSliver(
          child: _SessionSelector(
            selected: _session?.$1,
            sessions: _sessions,
            onOpen: () => unawaited(_loadSessions(history)),
            onSelected: _selectSession,
            isExporting: _isExporting,
            selectedExport: switch (_session) {
              (final session, _) => session.onExport,
              null => onExport,
            },
            onExport: _export,
            onExportAll: history.onExportAll,
          ),
        ),
        if (_session case (_, final snapshot))
          _buildPastSession(snapshot)
        else
          _buildCurrentSession(),
      ],
    );
  }

  Widget _buildCurrentSession() {
    return ValueListenableBuilder(
      valueListenable: logs.listenable,
      builder: (context, logs, _) => _buildLogs(
        logs,
        (logs) => SliverImplicitlyAnimatedList(
          itemData: logs,
          itemBuilder: (context, data) => _LogEntryWidget(data),
        ),
      ),
    );
  }

  Widget _buildPastSession(AsyncSnapshot<List<Log>> snapshot) {
    if (snapshot.hasError) {
      return _Message(
        'Loading logs failed: ${snapshot.error}\n${snapshot.stackTrace}',
      );
    }
    final logs = snapshot.data;
    if (logs == null) {
      return const SliverToBoxAdapter(
        child: Center(child: CircularProgressIndicator()),
      );
    }

    // Past sessions don't change, so there's nothing to animate. They can also
    // be a lot larger than the current one.
    return _buildLogs(
      logs,
      (logs) => SliverList.builder(
        itemCount: logs.length,
        itemBuilder: (context, index) => _LogEntryWidget(logs[index]),
      ),
    );
  }

  /// Builds a message if there's nothing to show and calls [buildList] with the
  /// filtered and sorted [logs] otherwise.
  Widget _buildLogs(List<Log> logs, Widget Function(List<Log>) buildList) {
    if (logs.isEmpty) return const _Message('No logs available.');

    final filteredLogs = _filterAndSort(logs);
    if (filteredLogs.isEmpty) return const _Message('No matching logs.');

    return buildList(filteredLogs);
  }

  List<Log> _filterAndSort(List<Log> logs) {
    final filteredLogs = logs
        .where((it) => it.level.index >= _minLevel.index && _matches(it))
        .toList();
    return _isOldestFirst ? filteredLogs : filteredLogs.reversed.toList();
  }

  Future<void> _loadSessions(LogHistory history) async {
    final loadId = ++_sessionsLoadId;
    // Keep showing the previously loaded sessions while reloading them.
    if (!_sessions.hasData) {
      _sessions = const .waiting();
      notifyListeners();
    }

    final snapshot = await _load(history.loadSessions);
    if (loadId != _sessionsLoadId) return;

    _sessions = snapshot;
    notifyListeners();
  }

  /// Shows the logs of [session], or of the current session if it's `null`.
  Future<void> _selectSession(LogSession? session) async {
    // Don't reload the logs that are already shown.
    if (_session case (final selected, final snapshot)
        when snapshot.hasData && _isSameSession(session, selected)) {
      return;
    }

    final loadId = ++_sessionLoadId;
    _session = session == null ? null : (session, const .waiting());
    notifyListeners();
    if (session == null) return;

    final snapshot = await _load(session.loadLogs);
    if (loadId != _sessionLoadId) return;

    _session = (session, snapshot);
    notifyListeners();
  }

  Future<void> _export(BuildContext context, LogExportCallback export) async {
    final messenger = context.scaffoldMessenger;
    _isExporting = true;
    notifyListeners();

    try {
      await export(context);
    } catch (error) {
      if (messenger.mounted) {
        messenger.showSimpleSnackBar('Export failed: $error');
      }
    } finally {
      _isExporting = false;
      notifyListeners();
    }
  }

  Future<AsyncSnapshot<T>> _load<T>(AsyncValueGetter<T> load) async {
    try {
      return .withData(.done, await load());
    } catch (error, stackTrace) {
      return .withError(.done, error, stackTrace);
    }
  }

  bool _matches(Log log) {
    if (searchQuery.isEmpty) return true;

    return matchesSearch([
      log.message,
      if (log.error != null) _stringify(log.error as Object),
      if (log.stackTrace != null) '${log.stackTrace}',
    ]);
  }
}

/// A button showing the displayed session, which opens a menu to switch it.
class const _SessionSelector({
  /// The displayed past session; `null` for the current one.
  required final LogSession? selected,
  required final AsyncSnapshot<List<LogSession>> sessions,
  required final VoidCallback onOpen,
  required final ValueChanged<LogSession?> onSelected,

  /// Whether an export is running, which blocks starting another one.
  required final bool isExporting,

  /// Exports the displayed session.
  required final LogExportCallback? selectedExport,
  required final void Function(BuildContext, LogExportCallback) onExport,
  required final LogExportCallback? onExportAll,
}) extends StatelessWidget {
  static const _currentTitle = 'Current session';

  @override
  Widget build(BuildContext context) {
    return Material(
      // Logs scroll below this, so it has to be opaque.
      color: context.theme.scaffoldBackgroundColor,
      child: Row(
        children: [
          Expanded(
            child: MenuAnchor(
              onOpen: onOpen,
              menuChildren: [
                _buildItem(context, null),
                const Divider(),
                if (sessions.hasError)
                  _buildStatus(
                    Text('Loading sessions failed: ${sessions.error}'),
                  )
                else if (sessions.data case final data?)
                  if (data.isEmpty)
                    _buildStatus(const Text('No past sessions.'))
                  else
                    for (final session in data) _buildItem(context, session)
                else
                  _buildStatus(const CircularProgressIndicator()),
                if (onExportAll case final export?) ...[
                  const Divider(),
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.file_upload_outlined),
                    // Not the item's context, which is removed with the menu.
                    onPressed: isExporting
                        ? null
                        : () => onExport(context, export),
                    child: const Text('Export all'),
                  ),
                ],
              ],
              builder: (context, controller, _) => InkWell(
                onTap: controller.toggle,
                child: Padding(
                  padding: const .symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          switch (selected) {
                            null => _currentTitle,
                            final it => [it.title, ?it.subtitle].join(' · '),
                          },
                          overflow: .ellipsis,
                          style: context.textTheme.titleSmall,
                        ),
                      ),
                      const Icon(Icons.arrow_drop_down),
                    ],
                  ),
                ),
              ),
            ),
          ),
          _buildExportButton(context),
        ],
      ),
    );
  }

  Widget _buildExportButton(BuildContext context) {
    final export = selectedExport;
    // The space is always reserved, so that the picker doesn't move when the
    // button appears.
    return Visibility.maintain(
      visible: isExporting || export != null,
      child: IconButton(
        // The progress indicator has the size of an icon, so that the button
        // keeps its size.
        icon: isExporting
            ? const SizedBox.square(
                dimension: 24,
                child: Padding(
                  padding: .all(4),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : const Icon(Icons.file_upload_outlined),
        tooltip: export == null ? null : 'Export session',
        // Not the button's context, so that all exports get the same one.
        onPressed: isExporting || export == null
            ? null
            : () => onExport(context, export),
      ),
    );
  }

  Widget _buildItem(BuildContext context, LogSession? session) {
    return MenuItemButton(
      trailingIcon: _isSameSession(session, selected)
          ? const Icon(Icons.check)
          : null,
      onPressed: () => onSelected(session),
      child: Column(
        crossAxisAlignment: .start,
        mainAxisSize: .min,
        children: [
          Text(session?.title ?? _currentTitle),
          if (session?.subtitle case final subtitle?)
            Text(subtitle, style: context.textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _buildStatus(Widget child) => Padding(
    padding: const .all(12),
    child: Center(child: child),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty('selected', selected))
      ..add(DiagnosticsProperty('sessions', sessions))
      ..add(ObjectFlagProperty.has('onOpen', onOpen))
      ..add(ObjectFlagProperty.has('onSelected', onSelected))
      ..add(FlagProperty('isExporting', value: isExporting))
      ..add(ObjectFlagProperty.has('selectedExport', selectedExport))
      ..add(ObjectFlagProperty.has('onExport', onExport))
      ..add(ObjectFlagProperty.has('onExportAll', onExportAll));
  }
}

/// Whether both are the same session, where `null` is the current one.
///
/// [LogHistory.loadSessions] may return new instances every time, so we can't
/// compare them directly.
bool _isSameSession(LogSession? a, LogSession? b) =>
    a?.title == b?.title && a?.subtitle == b?.subtitle;

class const _Message(final String text) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Center(
        child: Text(
          text,
          style: context.textTheme.bodySmall!.copyWith(
            color: context.theme.scaffoldBackgroundColor.mediumEmphasisOnColor,
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty('text', text));
  }
}

// ignore: prefer_const_constructors_in_immutables
class _LogEntryWidget(final Log log) extends StatelessWidget {
  this : super(key: ValueKey(log));

  @override
  Widget build(BuildContext context) {
    // We don't show the date to save space.
    final rawTimestamp = log.timestamp.toString();
    final timeStartIndex = rawTimestamp.indexOf(' ') + 1;
    final formattedTimestamp = rawTimestamp.substring(timeStartIndex);

    final color = _getTextColor(context);

    final icon = Icon(diagnosticLevelToIcon(log.level), color: color);

    final textStyle = TextStyle(color: color);
    final title = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: formattedTimestamp,
            style: context.textTheme.bodySmall!.copyWith(
              color: color.withValues(alpha: 0.6),
              fontFeatures: [const FontFeature.tabularFigures()],
            ),
          ),
          TextSpan(text: ' ${log.message}'),
        ],
      ),
      style: textStyle,
    );

    if (log.error == null && log.stackTrace == null) {
      return _LogEntryLine(
        onLongPress: () => _copyLogsToClipboard(context, [log]),
        leading: icon,
        title: title,
      );
    }

    return _ExpansionTile(
      onLongPress: () => _copyLogsToClipboard(context, [log]),
      leading: icon,
      title: title,
      isInitiallyExpanded: log.level.index >= DiagnosticLevel.error.index,
      child: Padding(
        padding: const .symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            if (log.error != null) ...[
              _buildSubtitle(context, '${log._errorLabel}:'),
              _buildError(context),
              const SizedBox(height: 8),
            ],
            if (log.stackTrace != null) ...[
              _buildSubtitle(context, 'Stack Trace:'),
              Text(log.stackTrace!.toString(), style: textStyle),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }

  Color _getTextColor(BuildContext context) {
    final theme = context.theme;
    final brightness = theme.scaffoldBackgroundColor.estimatedBrightness;
    return switch (log.level) {
      .hidden => brightness.disabledOnColor,
      .fine => brightness.disabledOnColor,
      .debug => brightness.mediumEmphasisOnColor,
      .info => brightness.highEmphasisOnColor,
      .warning => Colors.orange,
      .hint => brightness.mediumEmphasisOnColor,
      .summary => brightness.highEmphasisOnColor,
      .error => theme.colorScheme.error,
      .off => Colors.purple,
    };
  }

  Widget _buildSubtitle(BuildContext context, String text) =>
      Text(text, style: Theme.of(context).textTheme.titleSmall);
  Widget _buildError(BuildContext context) {
    if (_errorToJsonListOrMap(log.error) case final json?) {
      return JsonView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        json: json,
      );
    }

    return Text(
      _stringify(log.error as Object),
      style: TextStyle(color: _getTextColor(context)),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty('log', log));
  }
}

Future<void> _copyLogsToClipboard(BuildContext context, List<Log> logs) async {
  await Clipboard.setData(
    ClipboardData(
      text: logs
          .expand(
            (log) => [
              '${log.timestamp}: ${log.message}',
              if (log.error != null)
                '${log._errorLabel}: ${_stringify(log.error as Object)}',
              if (log.stackTrace != null) 'Stack Trace: ${log.stackTrace}',
            ],
          )
          .join('\n'),
    ),
  );
  if (!context.mounted) return;

  context.scaffoldMessenger.showSnackBar(
    const SnackBar(content: Text('Copied!')),
  );
}

extension on Log {
  String get _errorLabel =>
      level.index >= DiagnosticLevel.error.index ? 'Error' : 'Data';
}

dynamic _errorToJsonListOrMap(dynamic error) {
  bool isJson(Object? object) {
    if (object == null || object is bool || object is num || object is String) {
      return true;
    }
    if (object is List) return object.every(isJson);
    if (object is Map) {
      return object.keys.every((it) => it is String) &&
          object.values.every(isJson);
    }

    try {
      (object as dynamic).toJson();
      return true;
    } catch (_) {}
    return false;
  }

  bool isJsonListOrMap(Object? object) {
    if (object is List || object is Map) return isJson(object);

    try {
      return isJsonListOrMap((object as dynamic).toJson());
    } catch (_) {}
    return false;
  }

  if (!isJsonListOrMap(error!)) return null;

  dynamic toJson(Object? object) {
    if (object == null || object is bool || object is num || object is String) {
      return object;
    }
    if (object is List) return object.map(toJson).toList();
    if (object is Map) {
      final entries = <String, dynamic>{};
      for (final entry in object.entries) {
        if (entry.key is! String) return null;
        entries[entry.key as String] = toJson(entry.value);
      }
      return entries;
    }

    try {
      return toJson((object as dynamic).toJson());
    } catch (_) {}
    try {
      return '$object';
    } catch (_) {}
    return describeIdentity(object);
  }

  return toJson(error!);
}

String _stringify(Object object) {
  if (object is String) return object.trim();
  if (object is DiagnosticsNode) return object.toStringDeep();

  try {
    (object as dynamic).toJson();
    // It supports `toJson()`.

    dynamic toEncodable(dynamic object) {
      try {
        // ignore: avoid_dynamic_calls
        return object.toJson();
      } catch (_) {}
      try {
        return '$object';
      } catch (_) {}
      return describeIdentity(object);
    }

    return JsonEncoder.withIndent('  ', toEncodable).convert(object);
  } catch (_) {}

  try {
    return '$object'.trim();
  } catch (_) {}
  return describeIdentity(object);
}

class const _LogEntryLine({
  final VoidCallback? onTap,
  required final VoidCallback onLongPress,
  required final Widget leading,
  required final Widget title,
  final Widget? trailing,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final child = IconTheme.merge(
      data: const IconThemeData(size: 16),
      child: Row(
        crossAxisAlignment: .start,
        children: [
          leading,
          const SizedBox(width: 4),
          Expanded(child: title),
          if (trailing != null) ...[const SizedBox(width: 4), trailing!],
        ],
      ),
    );

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const .symmetric(horizontal: 16, vertical: 4),
        child: child,
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(ObjectFlagProperty.has('onTap', onTap))
      ..add(ObjectFlagProperty.has('onLongPress', onLongPress));
  }
}

// Based on [ExpansionTile]

class const _ExpansionTile({
  required final VoidCallback onLongPress,
  required final Widget leading,
  required final Widget title,
  required final Widget child,
  final bool isInitiallyExpanded = false,
}) extends StatefulWidget {
  @override
  State<_ExpansionTile> createState() => _ExpansionTileState();
  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(ObjectFlagProperty.has('onLongPress', onLongPress))
      ..add(DiagnosticsProperty('isInitiallyExpanded', isInitiallyExpanded));
  }
}

class _ExpansionTileState extends State<_ExpansionTile>
    with SingleTickerProviderStateMixin {
  static const _kExpand = Duration(milliseconds: 200);

  static final _easeOutTween = CurveTween(curve: Curves.easeOut);
  static final _easeInTween = CurveTween(curve: Curves.easeIn);
  static final _halfTween = Tween<double>(begin: 0, end: 0.5);

  final _borderTween = ShapeBorderTween();

  late final _animationController = AnimationController(
    duration: _kExpand,
    vsync: this,
  );
  late final _iconTurns = _animationController.drive(
    _halfTween.chain(_easeInTween),
  );
  late final _heightFactor = _animationController.drive(_easeInTween);
  late final _border = _animationController.drive(
    _borderTween.chain(_easeOutTween),
  );

  var _isExpanded = false;

  @override
  void initState() {
    super.initState();

    _isExpanded =
        PageStorage.maybeOf(context)?.readState(context) as bool? ??
        widget.isInitiallyExpanded;
    if (_isExpanded) _animationController.value = 1.0;
  }

  @override
  void didChangeDependencies() {
    final theme = Theme.of(context);
    _borderTween
      ..begin = const Border(
        top: BorderSide(color: Colors.transparent),
        bottom: BorderSide(color: Colors.transparent),
      )
      ..end = Border(
        top: BorderSide(color: theme.dividerColor),
        bottom: BorderSide(color: theme.dividerColor),
      );
    super.didChangeDependencies();
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  void _toggleExpansion() {
    setState(() {
      _isExpanded = !_isExpanded;
      if (_isExpanded) {
        _animationController.forward();
      } else {
        unawaited(
          _animationController.reverse().then((value) {
            if (!mounted) return;
            setState(() {
              // Rebuild without widget.children.
            });
          }),
        );
      }
      PageStorage.maybeOf(context)?.writeState(context, _isExpanded);
    });
  }

  @override
  Widget build(BuildContext context) {
    final isClosed = !_isExpanded && _animationController.isDismissed;

    final header = _LogEntryLine(
      onTap: _toggleExpansion,
      onLongPress: widget.onLongPress,
      leading: widget.leading,
      title: widget.title,
      trailing: RotationTransition(
        turns: _iconTurns,
        child: const Icon(Icons.expand_more),
      ),
    );

    return AnimatedBuilder(
      animation: _animationController.view,
      child: Offstage(
        offstage: isClosed,
        child: TickerMode(enabled: !isClosed, child: widget.child),
      ),
      builder: (context, child) => DecoratedBox(
        decoration: ShapeDecoration(shape: _border.value!),
        child: Column(
          mainAxisSize: .min,
          children: [
            header,
            ClipRect(
              child: Center(heightFactor: _heightFactor.value, child: child),
            ),
          ],
        ),
      ),
    );
  }
}

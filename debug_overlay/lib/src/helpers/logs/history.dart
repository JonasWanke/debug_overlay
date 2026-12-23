import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'data.dart';

/// The logs of earlier app sessions that a `LogsDebugTool` can display.
///
/// Persisting and reading the logs is up to you.
class const LogHistory({
  /// Returns the past sessions in the order they should be listed, typically
  /// newest first and without the current one.
  ///
  /// Called every time the user opens the history.
  required final AsyncValueGetter<List<LogSession>> loadSessions,

  /// Exports all sessions; if `null`, this isn't offered.
  final LogExportCallback? onExportAll,
});

/// One entry of a [LogHistory].
class const LogSession({
  /// The name shown in the list of sessions, e.g., the start time.
  required final String title,

  /// Additional information shown below [title].
  final String? subtitle,

  /// Returns the logs of this session, ordered from oldest to newest.
  ///
  /// Called every time the user opens the session.
  required final AsyncValueGetter<List<Log>> loadLogs,

  /// Exports this session; if `null`, this isn't offered.
  final LogExportCallback? onExport,
});

/// Exports logs, e.g., by sharing a file.
///
/// The [context] belongs to the session picker or, without a [LogHistory], to
/// the overlay. On iPad, you can use its position as the origin of the share
/// sheet; do so before the first `await`, as the widget may be gone afterwards.
///
/// Errors are shown to the user.
typedef LogExportCallback = Future<void> Function(BuildContext context);

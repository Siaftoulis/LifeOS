import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'database.dart';

/// The durable outbox, stored in the Drift `sync_queue` table.
///
/// This is the only place that reads or writes `sync_queue`. It knows nothing
/// about HTTP, so any sync code can use it without a circular import.
///
/// Limits: the table keeps at most [maxEntries] rows and at most [maxBytes]
/// bytes of payload. When a new write goes over a limit, the oldest rows are
/// dropped, so a daemon that stays down cannot grow the table without end.
/// Every drop is written to the log with the count, the endpoints and the
/// running totals ([droppedTotal], [rejectedTotal]).
class SyncOutbox {
  SyncOutbox(
    this._db, {
    this.maxEntries = 500,
    this.maxBytes = 2 * 1024 * 1024,
    this.dedupeWindow = const Duration(seconds: 5),
  });

  final AppDatabase _db;
  final int maxEntries;
  final int maxBytes;

  /// How close two identical calls must be to count as one retry of the same
  /// call. A repeat later than this window is kept as a real second command.
  final Duration dedupeWindow;

  /// How many rows this outbox threw away to stay under a limit, since start.
  int droppedTotal = 0;

  /// How many rows the daemon refused with a permanent error, since start.
  int rejectedTotal = 0;

  int _seq = 0;

  /// When true, new writes are still stored but old rows are never
  /// dropped to make room. Used while the login token is refused, so no
  /// command is lost until the next login. Trimming resumes on its own once
  /// a queued write succeeds again.
  bool _holdDrops = false;

  void setHoldDrops(bool hold) {
    _holdDrops = hold;
  }

  bool get holdDrops => _holdDrops;

  /// Inserts one failed write. When the table is full, the oldest rows go.
  ///
  /// A fast repeat of the same call (same endpoint, same body, inside
  /// [dedupeWindow]) is treated as one call and not stored twice, so the daemon
  /// does not run the same command twice. The same call later in time is kept:
  /// it may be a real second command.
  Future<void> enqueue(String endpoint, Map<String, dynamic> body) async {
    final payload = body.isEmpty ? '{}' : jsonText(body);
    if (await _isQuickRepeat(endpoint, payload)) {
      debugPrint(
        'SyncOutbox: $endpoint repeats the same body within '
        '${dedupeWindow.inSeconds}s. Skipped the duplicate row.',
      );
      return;
    }
    await _db.into(_db.syncQueue).insert(
          SyncQueueCompanion.insert(
            id: 'sq-${DateTime.now().microsecondsSinceEpoch}-${_seq++}',
            targetTable: endpoint,
            recordId: '',
            fieldName: 'POST',
            newValue: Value(payload),
            clientUpdatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    if (!_holdDrops) await _trim();
  }

  /// True only when the same call is already queued and was queued recently.
  Future<bool> _isQuickRepeat(String endpoint, String payload) async {
    final since = DateTime.now().subtract(dedupeWindow).millisecondsSinceEpoch;
    final q = _db.select(_db.syncQueue)
      ..where((t) =>
          t.targetTable.equals(endpoint) &
          t.newValue.equals(payload) &
          t.clientUpdatedAt.isBiggerOrEqualValue(since))
      ..limit(1);
    return (await q.get()).isNotEmpty;
  }

  /// Oldest first, so the replay keeps the order of the writes.
  Future<List<SyncQueueData>> pending({int? limit}) {
    final q = _db.select(_db.syncQueue)
      ..orderBy([
        (t) => OrderingTerm(expression: t.clientUpdatedAt),
        (t) => OrderingTerm(expression: t.id),
      ]);
    if (limit != null) q.limit(limit);
    return q.get();
  }

  Future<void> remove(String id) =>
      (_db.delete(_db.syncQueue)..where((t) => t.id.equals(id))).go();

  /// Removes a row that the daemon will never accept, and says so in the log.
  /// Such a write is lost, but it is not retried forever and does not block
  /// the rows behind it.
  Future<void> reject(SyncQueueData row, int status) async {
    await remove(row.id);
    rejectedTotal++;
    debugPrint(
      'SyncOutbox: daemon rejected ${row.targetTable} (${row.id}) with status $status. '
      'Dropped this write: it would fail the same way on every retry. '
      'Total rejected since start: $rejectedTotal.',
    );
  }

  Future<int> count() async {
    final expr = _db.syncQueue.id.count();
    final row = await (_db.selectOnly(_db.syncQueue)..addColumns([expr])).getSingle();
    return row.read(expr) ?? 0;
  }

  /// Total size of the queued payloads, in bytes. Used for the size limit.
  /// CAST to BLOB first: LENGTH on text counts characters, not bytes.
  Future<int> bytes() async {
    final row = await _db
        .customSelect(
          'SELECT COALESCE(SUM(LENGTH(CAST(new_value AS BLOB))), 0) AS b FROM sync_queue',
        )
        .getSingle();
    return row.read<int>('b');
  }

  Future<void> _trim() async {
    var total = await count();
    var size = await bytes();
    if (total <= maxEntries && size <= maxBytes) return;

    // Drop the oldest rows one by one, so one big body does not take the whole
    // queue with it.
    var dropCount = 0;
    while (total > maxEntries || size > maxBytes) {
      final oldest = await pending(limit: 1);
      if (oldest.isEmpty) break;
      final row = oldest.first;
      await remove(row.id);
      dropCount++;
      total--;
      size -= utf8.encode(row.newValue ?? '').length;
      if (size < 0) size = 0;
    }
    droppedTotal += dropCount;

    if (dropCount == 0) return;
    debugPrint(
      'SyncOutbox: queue is full (limit $maxEntries rows, ${_mb(maxBytes)} MB). '
      'Dropped $dropCount old write(s). Total dropped since start: $droppedTotal. '
      'Queue now holds $total row(s), ${_mb(size)} MB. These writes never reached the daemon.',
    );
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(2);

  static String jsonText(Map<String, dynamic> body) {
    try {
      return jsonEncode(body);
    } catch (_) {
      return '{}';
    }
  }
}

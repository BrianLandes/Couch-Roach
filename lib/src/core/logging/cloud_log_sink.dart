import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:injectable/injectable.dart';

import '../config/app_config.dart';
import 'error_log_service.dart';

/// One warning/error bound for the cloud log table (`public.app_logs`).
typedef CloudLogEntry = ({
  DateTime at,
  String level,
  String? source,
  String message,
  String? stack,
});

/// Ships this machine's **warnings and errors** to a hosted table (Supabase), so
/// a problem can be read from anywhere — by Claude through the Supabase tools,
/// or from another machine — instead of only from the log files on this PC. The
/// local log files are unchanged; this is an extra copy, not a replacement.
///
/// Deliberately small and defensive:
/// * **Off unless configured** — no `CLOUD_LOG_URL` / `CLOUD_LOG_KEY`, no
///   network at all.
/// * **Warnings and errors only.** Routine `info` tracing never leaves the PC.
/// * **Batched**: entries buffer and go out as one insert every
///   [flushInterval], or sooner when [batchSize] are waiting.
/// * **Bounded**: at most [maxBuffered] waiting (oldest dropped while offline),
///   and the same source+message is sent at most [maxRepeats] times per launch
///   — a per-frame error must not burn the free tier.
/// * **Never recursive**: a failed upload is written to the *local* log at
///   `info` level only, which this sink never receives, so a broken network
///   can't feed errors back into itself.
@LazySingleton()
class CloudLogSink {
  CloudLogSink(this._config, this._http, this._log);

  final AppConfig _config;
  final http.Client _http;
  final ErrorLogService _log;

  static const flushInterval = Duration(seconds: 15);
  static const batchSize = 50;
  static const maxBuffered = 500;
  static const maxRepeats = 5;
  static const table = 'app_logs';

  /// Identifies this launch, so one session's entries can be read together.
  final String launchId = _newLaunchId();

  /// This machine, so entries from several PCs can be told apart.
  final String machine = _machineName();

  final List<CloudLogEntry> _buffer = [];
  final Map<String, int> _sent = {};
  Timer? _timer;
  Future<void>? _inFlight;

  bool get enabled => _config.hasCloudLog;

  /// Entries waiting to go out (tests / diagnostics).
  int get pending => _buffer.length;

  /// Start the periodic flush. No-op when not configured.
  void start() {
    if (!enabled || _timer != null) return;
    _timer = Timer.periodic(flushInterval, (_) => unawaited(flush()));
  }

  /// Queue one warning/error. Never throws.
  void add(CloudLogEntry entry) {
    if (!enabled) return;
    final key = '${entry.source}|${entry.message}';
    final count = (_sent[key] ?? 0) + 1;
    _sent[key] = count;
    if (count > maxRepeats) return;
    _buffer.add(entry);
    if (_buffer.length > maxBuffered) {
      _buffer.removeRange(0, _buffer.length - maxBuffered);
    }
    if (_buffer.length >= batchSize) unawaited(flush());
  }

  /// Send what's buffered (one batch). A failure puts the batch back for the
  /// next attempt. Concurrent calls share the request already in flight.
  Future<void> flush() => _inFlight ??= _flushOnce().whenComplete(() {
        _inFlight = null;
      });

  Future<void> _flushOnce() async {
    if (!enabled || _buffer.isEmpty) return;
    final batch = _buffer.take(batchSize).toList();
    _buffer.removeRange(0, batch.length);
    try {
      final res = await _http
          .post(
            Uri.parse('${_config.cloudLogUrl}/rest/v1/$table'),
            headers: {
              'apikey': _config.cloudLogKey,
              'Content-Type': 'application/json',
              'Prefer': 'return=minimal',
            },
            body: jsonEncode([
              for (final e in batch)
                cloudLogRow(e, machine: machine, launchId: launchId),
            ]),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException('HTTP ${res.statusCode}: ${res.body}');
      }
    } catch (e) {
      // Put it back (ahead of newer entries), within the cap.
      _buffer.insertAll(0, batch);
      if (_buffer.length > maxBuffered) {
        _buffer.removeRange(0, _buffer.length - maxBuffered);
      }
      _log.info('cloud log upload failed (will retry): $e',
          source: 'CloudLogSink');
    }
  }

  /// Stop the timer and make a last attempt to send what's left.
  Future<void> close() async {
    _timer?.cancel();
    _timer = null;
    await flush();
  }

  static String _newLaunchId() {
    final r = Random();
    final rand = List.generate(4, (_) => r.nextInt(16).toRadixString(16)).join();
    return '${DateTime.now().toUtc().toIso8601String()}-$rand';
  }

  static String _machineName() {
    try {
      return Platform.localHostname;
    } catch (_) {
      return 'unknown';
    }
  }
}

/// The JSON row for one entry — the shape of `public.app_logs`. Messages and
/// stacks are clipped so one huge error can't bloat a batch. Pure + tested.
Map<String, dynamic> cloudLogRow(
  CloudLogEntry e, {
  required String machine,
  required String launchId,
}) =>
    {
      'logged_at': e.at.toUtc().toIso8601String(),
      'level': e.level,
      'source': e.source,
      'message': _clip(e.message, 4000),
      'stack': e.stack == null ? null : _clip(e.stack!, 8000),
      'machine': machine,
      'launch_id': launchId,
      'platform': Platform.operatingSystem,
    };

String _clip(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max)}… [clipped]';

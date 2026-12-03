import 'dart:convert';

import 'package:couch_roach/src/core/logging/cloud_log_sink.dart';
import 'package:couch_roach/src/core/logging/error_log_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/fake_app_config.dart';

void main() {
  late List<http.Request> requests;
  late int status;

  CloudLogSink sinkFor({bool configured = true}) => CloudLogSink(
        FakeAppConfig(hasCloudLog: configured),
        MockClient((req) async {
          requests.add(req);
          return http.Response('', status);
        }),
        ErrorLogService(),
      );

  CloudLogEntry entry(String message, {String level = 'error'}) => (
        at: DateTime.utc(2026, 12, 3, 12),
        level: level,
        source: 'Test.op',
        message: message,
        stack: null,
      );

  setUp(() {
    requests = [];
    status = 201;
  });

  test('flush posts buffered entries as one insert to app_logs', () async {
    final sink = sinkFor()
      ..add(entry('a'))
      ..add(entry('b', level: 'warn'));

    await sink.flush();

    expect(requests, hasLength(1));
    final req = requests.single;
    expect(req.url.toString(), 'https://logs.test/rest/v1/app_logs');
    expect(req.headers['apikey'], 'sb_publishable_test');
    expect(req.headers['Prefer'], 'return=minimal');
    final rows = (jsonDecode(req.body) as List).cast<Map<String, dynamic>>();
    expect(rows.map((r) => r['message']), ['a', 'b']);
    expect(rows.last['level'], 'warn');
    expect(rows.first['source'], 'Test.op');
    expect(rows.first['machine'], sink.machine);
    expect(rows.first['launch_id'], sink.launchId);
    expect(sink.pending, 0);
  });

  test('a failed upload keeps the batch for the next flush', () async {
    status = 503;
    final sink = sinkFor()..add(entry('a'));

    await sink.flush();
    expect(sink.pending, 1);

    status = 201;
    await sink.flush();
    expect(sink.pending, 0);
    expect(requests, hasLength(2));
  });

  test('the same error is sent at most maxRepeats times per launch', () async {
    final sink = sinkFor();
    for (var i = 0; i < 20; i++) {
      sink.add(entry('per-frame error'));
    }
    expect(sink.pending, CloudLogSink.maxRepeats);
  });

  test('the buffer is capped, dropping the oldest', () {
    status = 503;
    final sink = sinkFor();
    for (var i = 0; i < CloudLogSink.maxBuffered + 10; i++) {
      sink.add(entry('distinct $i'));
    }
    expect(sink.pending, lessThanOrEqualTo(CloudLogSink.maxBuffered));
  });

  test('unconfigured: nothing is buffered or sent', () async {
    final sink = sinkFor(configured: false)..add(entry('a'));
    await sink.flush();
    expect(sink.enabled, isFalse);
    expect(sink.pending, 0);
    expect(requests, isEmpty);
  });

  test('cloudLogRow clips huge messages and stacks', () {
    final row = cloudLogRow(
      (
        at: DateTime.utc(2026),
        level: 'error',
        source: null,
        message: 'x' * 10000,
        stack: 'y' * 20000,
      ),
      machine: 'pc',
      launchId: 'l',
    );
    expect((row['message'] as String).length, lessThan(4100));
    expect((row['stack'] as String).length, lessThan(8100));
    expect(row['logged_at'], '2026-01-01T00:00:00.000Z');
  });
}

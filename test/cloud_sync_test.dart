import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/cloud_sync_page.dart';
import 'package:fqapp/services/cloud_sync/cloud_sync_client.dart';
import 'package:fqapp/services/cloud_sync/cloud_sync_models.dart';
import 'package:fqapp/services/cloud_sync/remote_progress_advisor.dart';
import 'package:fqapp/widgets/cloud_sync/sync_progress_prompt.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('RemoteProgressAdvisor thresholds', () {
    test('detects novel chapter and textOffset differences', () {
      expect(
        RemoteProgressAdvisor.isSignificantProgressDiff(
          {
            'kind': 'book',
            'chapterId': 'c1',
            'textOffset': 100,
            'progress': 0.1,
          },
          {
            'kind': 'book',
            'chapterId': 'c2',
            'textOffset': 10,
            'progress': 0.01,
          },
        ),
        isTrue,
      );
      expect(
        RemoteProgressAdvisor.isSignificantProgressDiff(
          {
            'kind': 'book',
            'chapterId': 'c1',
            'textOffset': 100,
            'progress': 0.1,
          },
          {
            'kind': 'book',
            'chapterId': 'c1',
            'textOffset': 200,
            'progress': 0.12,
          },
        ),
        isFalse,
      );
      expect(
        RemoteProgressAdvisor.isSignificantProgressDiff(
          {
            'kind': 'book',
            'chapterId': 'c1',
            'textOffset': 100,
            'progress': 0.1,
          },
          {
            'kind': 'book',
            'chapterId': 'c1',
            'textOffset': 450,
            'progress': 0.12,
          },
        ),
        isTrue,
      );
    });

    test('detects video/audio 15s threshold and manga 1-page threshold', () {
      expect(
        RemoteProgressAdvisor.isSignificantProgressDiff(
          {'kind': 'video', 'episodeId': 'e1', 'position': 30.0},
          {'kind': 'video', 'episodeId': 'e1', 'position': 40.0},
        ),
        isFalse,
      );
      expect(
        RemoteProgressAdvisor.isSignificantProgressDiff(
          {'kind': 'video', 'episodeId': 'e1', 'position': 30.0},
          {'kind': 'video', 'episodeId': 'e1', 'position': 50.0},
        ),
        isTrue,
      );
      expect(
        RemoteProgressAdvisor.isSignificantProgressDiff(
          {'kind': 'manga', 'chapterId': 'm1', 'position': 2.0},
          {'kind': 'manga', 'chapterId': 'm1', 'position': 3.0},
        ),
        isTrue,
      );
    });

    test('formats progress descriptions cleanly', () {
      expect(
        RemoteProgressAdvisor.describeProgress({
          'kind': 'book',
          'ep': '第128章',
          'progress': 0.65,
        }),
        '第128章 · 65%',
      );
      expect(
        RemoteProgressAdvisor.describeProgress({
          'kind': 'video',
          'ep': '第15集',
          'position': 84.0,
        }),
        '第15集 · 01:24',
      );
    });
  });

  group('CloudSyncClient REST protocol', () {
    test('handles status, pull, push, and 401 unauthorized', () async {
      final mockHttp = MockClient((request) async {
        if (request.headers['Authorization'] != 'Bearer valid-token') {
          return http.Response(
            jsonEncode({'ok': false, 'error': 'Unauthorized'}),
            401,
          );
        }
        if (request.url.path == '/api/v1/sync/status') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'latestRevision': 42,
              'serverTime': 1700000000000,
              'counts': {'history': 10, 'shelf': 5},
              'devices': [
                {
                  'deviceId': 'd1',
                  'deviceName': 'iPhone',
                  'platform': 'ios',
                  'lastSyncAt': 1700000000000,
                  'lastRevision': 42,
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/sync/pull') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'latestRevision': 42,
              'nextSince': 42,
              'hasMore': false,
              'records': [],
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/sync/push') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'latestRevision': 43,
              'accepted': 1,
              'skipped': 0,
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final badClient = CloudSyncClient(
        endpoint: 'https://sync.example.com',
        token: 'bad-token',
        httpClient: mockHttp,
      );
      await expectLater(
        badClient.fetchStatus(),
        throwsA(isA<CloudSyncException>()),
      );

      final client = CloudSyncClient(
        endpoint: 'https://sync.example.com/',
        token: 'valid-token',
        httpClient: mockHttp,
      );
      final status = await client.fetchStatus();
      expect(status.latestRevision, 42);
      expect(status.devices.first.deviceName, 'iPhone');

      final pull = await client.pull(since: 10);
      expect(pull.nextSince, 42);

      final push = await client.push(
        deviceId: 'd2',
        deviceName: '客厅电视',
        platform: 'android_tv',
        changes: const [
          CloudSyncChange(
            namespace: 'history',
            entityKey: 'fanqie/video:1',
            payload: {'id': '1', 'kind': 'video', 'position': 120},
            clientTime: 1700000000000,
          ),
        ],
      );
      expect(push.latestRevision, 43);
      expect(push.accepted, 1);
    });
  });

  testWidgets('showSyncProgressPromptDialog lets user jump or keep local', (
    tester,
  ) async {
    bool? choice;
    const conflict = RemoteProgressConflict(
      entityKey: 'fanqie/book:100',
      kind: 'book',
      contentId: '100',
      source: 'fanqie',
      title: '测试书',
      remoteDeviceId: 'dev-a',
      remoteDeviceName: 'iPhone',
      remoteServerTime: 1700000000000,
      localEntry: {'kind': 'book', 'ep': '第10章', 'progress': 0.2},
      remoteEntry: {'kind': 'book', 'ep': '第25章', 'progress': 0.8},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async {
                choice = await showSyncProgressPromptDialog(
                  context,
                  conflict: conflict,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('发现云端最新进度'), findsOneWidget);
    expect(find.textContaining('iPhone'), findsOneWidget);
    expect(find.text('第25章 · 80%'), findsOneWidget);
    expect(find.text('第10章 · 20%'), findsOneWidget);

    await tester.tap(find.text('跳转到云端进度'));
    await tester.pumpAndSettle();
    expect(choice, isTrue);
  });

  testWidgets('CloudSyncPage TV layout navigates down smoothly with D-Pad', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: CloudSyncPage(forceTvLayout: true)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cloudflare 服务器地址'), findsOneWidget);
    expect(find.text('访问密钥 (SYNC_TOKEN)'), findsOneWidget);
    expect(find.text('保存并启用'), findsOneWidget);

    // Move focus downward across rows without getting trapped.
    final beforeFocus = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final afterFirstDown = FocusManager.instance.primaryFocus;
    expect(afterFirstDown, isNotNull);
    expect(afterFirstDown, isNot(equals(beforeFocus)));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final afterSecondDown = FocusManager.instance.primaryFocus;
    expect(afterSecondDown, isNot(equals(afterFirstDown)));
  });

  testWidgets(
    'showSyncProgressPromptDialog TV layout toggles with Up/Down and confirms with Select',
    (tester) async {
      bool? choice;
      const conflict = RemoteProgressConflict(
        entityKey: 'fanqie/video:777',
        kind: 'video',
        contentId: '777',
        source: 'fanqie',
        title: '短剧测试',
        remoteDeviceId: 'dev-iphone',
        remoteDeviceName: 'iPhone',
        remoteServerTime: 1700000000000,
        localEntry: {'kind': 'video', 'ep': '第1集', 'position': 10.0},
        remoteEntry: {'kind': 'video', 'ep': '第8集', 'position': 95.0},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  choice = await showSyncProgressPromptDialog(
                    context,
                    conflict: conflict,
                    forceTvLayout: true,
                  );
                },
                child: const Text('OpenTV'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenTV'));
      await tester.pumpAndSettle();

      // Default focus is on "跳转到云端进度"; ArrowDown moves to "保留本机进度",
      // ArrowUp moves back to "跳转到云端进度", Select confirms jump (true).
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(choice, isTrue);
    },
  );
}

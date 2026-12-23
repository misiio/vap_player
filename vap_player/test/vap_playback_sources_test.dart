import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vap_player/flutter_vap_player.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

import 'vap_player_test.dart' show FakeVapPlayerPlatform, vapcFixture;

void main() {
  late Directory temp;
  late FakeVapPlayerPlatform platform;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('vap_source_test');
    final previous = VapPlayerPlatform.instance;
    VapPlayerPlatform.instance = platform = FakeVapPlayerPlatform();
    addTearDown(() async {
      await Future.wait(
        platform.eventControllers.values.map(
          (controller) => controller.close(),
        ),
      );
      VapPlayerPlatform.instance = previous;
      temp.deleteSync(recursive: true);
    });
  });

  Future<void> isolated(Future<void> Function() body) => IOOverrides.runZoned(
    () => HttpOverrides.runWithHttpOverrides(body, _RealHttpOverrides()),
    getSystemTempDirectory: () => temp,
  );

  Future<void> show(WidgetTester tester, List<Widget> children) =>
      tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(children: children),
        ),
      );

  Widget network(
    Uri uri,
    List<Object> events, {
    Map<String, String>? headers,
    Key? key,
  }) => SizedBox(
    key: key,
    width: 40,
    height: 40,
    child: VapPlayback.network(
      uri,
      headers: headers,
      onReady: events.add,
      onCompleted: () => events.add('complete'),
      onError: events.add,
    ),
  );

  Future<void> assertMedia(
    WidgetTester tester,
    List<Object> events,
    int width,
  ) async {
    final id = platform.eventControllers.keys.last;
    platform.sendEvent(id, const VapStartedEvent());
    platform.sendEvent(id, const VapFrameEvent(1));
    await _until(tester, () => events.isNotEmpty);
    expect(
      events.single,
      isA<VapPlaybackInfo>().having(
        (info) => info.size,
        'authored size',
        Size(width.toDouble(), 2),
      ),
    );
    platform.sendEvent(id, const VapCompletedEvent());
    await _until(tester, () => events.length == 2);
    expect(events.last, 'complete');
  }

  testWidgets('loads and plays a package-qualified asset', (tester) async {
    await isolated(() async {
      final received = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (message) {
        final key = utf8.decode(Uint8List.sublistView(message!));
        received.add(key);
        return SynchronousFuture(ByteData.sublistView(_clip(9)));
      });
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
      final events = <Object>[];
      await show(tester, [
        SizedBox(
          width: 40,
          height: 40,
          child: VapPlayback.asset(
            'fixtures/marker.mp4',
            package: 'example_package',
            onReady: events.add,
            onCompleted: () => events.add('complete'),
            onError: events.add,
          ),
        ),
      ]);
      await _until(
        tester,
        () => platform.calls.contains('play') || events.isNotEmpty,
      );
      expect(
        events.map((event) => (event as VapPlaybackFailure).cause),
        isEmpty,
      );
      expect(received, ['packages/example_package/fixtures/marker.mp4']);
      await assertMedia(tester, events, 9);
      await show(tester, []);
    });
  });

  testWidgets('snapshots headers and isolates cold and warm media variants', (
    tester,
  ) async {
    await isolated(() async {
      final observed = <(String?, String?)>[];
      final userAgents = <List<String>?>[];
      final uri = await _serve(tester, (request) async {
        final marker = request.headers.value('x-marker');
        observed.add((marker, request.headers.value('authorization')));
        userAgents.add(request.headers[HttpHeaders.userAgentHeader]);
        request.response.add(_clip(marker == 'green' ? 7 : 5));
        await request.response.close();
      });
      final red = <Object>[];
      final green = <Object>[];
      final headers = {
        'X-Marker': 'green',
        'x-marker': 'red',
        'Authorization': 'synthetic-secret',
        'User-Agent': 'vap-source-test',
      };
      final redWidget = network(uri, red, headers: headers);
      headers.remove('X-Marker');
      headers['X-Marker'] = 'green';

      await show(tester, [redWidget]);
      await _until(tester, () => platform.calls.contains('play'));
      // Equivalent headers with different spellings and order keep this run.
      await show(tester, [
        network(
          uri,
          red,
          headers: {
            'user-agent': 'vap-source-test',
            'authorization': 'synthetic-secret',
            'x-marker': 'red',
          },
        ),
      ]);
      await assertMedia(tester, red, 5);
      expect(observed, [('red', 'synthetic-secret')]);
      expect(platform.eventControllers, hasLength(1));

      await show(tester, [network(uri, green, headers: headers)]);
      await _until(tester, () => platform.eventControllers.length == 2);
      await _until(
        tester,
        () => platform.calls.where((call) => call == 'play').length == 2,
      );
      await assertMedia(tester, green, 7);
      expect(observed, [
        ('red', 'synthetic-secret'),
        ('green', 'synthetic-secret'),
      ]);

      for (final (marker, width) in [('red', 5), ('green', 7)]) {
        final replay = <Object>[];
        final previousPlays = platform.calls
            .where((call) => call == 'play')
            .length;
        await show(tester, [
          network(
            uri,
            replay,
            key: ValueKey(marker),
            headers: {
              'AUTHORIZATION': 'synthetic-secret',
              'x-marker': marker,
              'USER-AGENT': 'vap-source-test',
            },
          ),
        ]);
        await _until(
          tester,
          () =>
              platform.calls.where((call) => call == 'play').length >
              previousPlays,
        );
        await assertMedia(tester, replay, width);
      }
      expect(observed, hasLength(2));
      expect(userAgents, [
        ['vap-source-test'],
        ['vap-source-test'],
      ]);
      final files = Directory('${temp.path}/vap_player_cache').listSync();
      expect(files, hasLength(2));
      for (final entry in files) {
        expect(
          entry.uri.pathSegments.last,
          isNot(contains('synthetic-secret')),
        );
        expect(entry.uri.pathSegments.last, endsWith('.mp4'));
      }
      await show(tester, []);
    });
  });

  testWidgets('bypasses an old URL-only cache entry', (tester) async {
    await isolated(() async {
      var requests = 0;
      final uri = await _serve(tester, (request) async {
        requests++;
        request.response.add(_clip(7));
        await request.response.close();
      });
      final oldKey = sha1.convert(utf8.encode(uri.toString()));
      final oldFile = File('${temp.path}/vap_player_cache/net_$oldKey.mp4');
      oldFile.parent.createSync(recursive: true);
      oldFile.writeAsBytesSync(_clip(5));

      final events = <Object>[];
      await show(tester, [network(uri, events)]);
      await _until(tester, () => platform.calls.contains('play'));
      await assertMedia(tester, events, 7);
      expect(requests, 1);
      await show(tester, []);
    });
  });

  testWidgets('removed consumer leaves a shared load running', (tester) async {
    await isolated(() async {
      var requests = 0;
      final send = Completer<void>();
      final uri = await _serve(tester, (request) async {
        requests++;
        await send.future;
        request.response.add(_clip(7));
        await request.response.close();
      });
      final removed = <Object>[];
      final survivor = <Object>[];
      final first = network(
        uri,
        removed,
        key: const ValueKey(1),
        headers: {'X-Marker': 'green'},
      );
      final second = network(
        uri,
        survivor,
        key: const ValueKey(2),
        headers: {'x-marker': 'green'},
      );
      await show(tester, [first, second]);
      await _until(tester, () => requests > 0);
      await show(tester, [second]);
      send.complete();
      await _until(tester, () => platform.calls.contains('play'));
      await assertMedia(tester, survivor, 7);
      expect(requests, 1);
      expect(removed, isEmpty);
      expect(platform.eventControllers, hasLength(1));
      await show(tester, []);
    });
  });

  testWidgets('removing the last consumer discards the partial file', (
    tester,
  ) async {
    await isolated(() async {
      var requests = 0;
      Socket? pendingSocket;
      final bytes = _clip(7);
      final uri = await _serve(tester, (request) async {
        requests++;
        if (requests == 1) {
          pendingSocket = await _partialResponse(request.response, bytes);
          return;
        }
        request.response.add(bytes);
        await request.response.close();
      });
      addTearDown(() => pendingSocket?.destroy());
      final removed = <Object>[];
      await show(tester, [network(uri, removed)]);
      await _until(tester, () => pendingSocket != null);
      final cache = Directory('${temp.path}/vap_player_cache');
      expect(cache.listSync(), isNotEmpty);
      expect(platform.calls, isNot(contains('create')));

      await show(tester, []);
      await _until(tester, () => cache.listSync().isEmpty);
      expect(removed, isEmpty);

      final retry = <Object>[];
      await show(tester, [network(uri, retry)]);
      await _until(tester, () => platform.calls.contains('play'));
      await assertMedia(tester, retry, 7);
      expect(requests, 2);
      expect(removed, isEmpty);
      await show(tester, []);
    });
  });

  testWidgets('interrupted body leaves no partial cache hit, then retries', (
    tester,
  ) async {
    await isolated(() async {
      var requests = 0;
      final bytes = _clip(7);
      final uri = await _serve(tester, (request) async {
        requests++;
        if (requests == 1) {
          final socket = await _partialResponse(request.response, bytes);
          socket.destroy();
          return;
        }
        request.response.add(bytes);
        await request.response.close();
      });

      final failed = <Object>[];
      await show(tester, [network(uri, failed)]);
      await _until(tester, () => failed.isNotEmpty);
      expect(
        failed.single,
        isA<VapPlaybackFailure>().having(
          (failure) => failure.kind,
          'kind',
          VapErrorKind.platform,
        ),
      );
      expect(platform.calls, isNot(contains('create')));
      final cache = Directory('${temp.path}/vap_player_cache');
      expect(cache.existsSync() ? cache.listSync() : [], isEmpty);

      final retry = <Object>[];
      await show(tester, [network(uri, retry, key: const ValueKey('retry'))]);
      await _until(tester, () => platform.calls.contains('play'));
      await assertMedia(tester, retry, 7);
      expect(requests, 2);
      await show(tester, []);
    });
  });
}

class _RealHttpOverrides extends HttpOverrides {}

Future<Uri> _serve(
  WidgetTester tester,
  Future<void> Function(HttpRequest) handle,
) async {
  final server = (await tester.runAsync(() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handle);
    return server;
  }))!;
  addTearDown(() => server.close(force: true));
  return Uri.parse('http://127.0.0.1:${server.port}/clip.mp4');
}

Future<Socket> _partialResponse(HttpResponse response, Uint8List bytes) async {
  final socket = await response.detachSocket(writeHeaders: false);
  socket.add(
    ascii.encode(
      'HTTP/1.1 200 OK\r\n'
      'Content-Length: ${bytes.length}\r\n'
      'Connection: close\r\n\r\n',
    ),
  );
  socket.add(bytes.sublist(0, bytes.length ~/ 2));
  await socket.flush();
  return socket;
}

Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 600; attempt++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail('Playback did not reach the expected state');
}

Uint8List _clip(int width) {
  final bytes = vapcFixture(
    jsonEncode({
      'info': {
        'v': 2,
        'f': 6,
        'w': width,
        'h': 2,
        'videoW': width * 2,
        'videoH': 2,
        'fps': 25,
        'isVapx': 0,
        'rgbFrame': [0, 0, width, 2],
        'aFrame': [width, 0, width, 2],
      },
    }),
  );
  return Uint8List.fromList([
    0,
    0,
    0,
    16,
    ...ascii.encode('ftypisom'),
    0,
    0,
    0,
    0,
    ...bytes.skip(12),
  ]);
}

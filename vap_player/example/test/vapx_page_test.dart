import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vap_player_example/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vap_player_platform_interface/vap_player_platform_interface.dart';

void main() {
  testWidgets('VAPX example reloads recipient slots only on replay', (
    tester,
  ) async {
    final previous = VapPlayerPlatform.instance;
    final platform = _VapxPlatform();
    VapPlayerPlatform.instance = platform;
    addTearDown(() => VapPlayerPlatform.instance = previous);
    late StateSetter rebuildParent;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (_, setState) {
            rebuildParent = setState;
            return VapxPage(key: const ValueKey('vapx'));
          },
        ),
      ),
    );
    await _until(tester, () => platform.photos.length == 1);
    expect(platform.starts, 1);
    expect(platform.texts, ['Congrats to No.1 for winning!']);

    for (var i = 0; i < 3; i++) {
      rebuildParent(() {});
      await tester.pump();
    }
    await tester.tap(find.text('Use recipient 2'));
    await tester.pump();
    expect(find.text('Use recipient 1'), findsOneWidget);
    expect(platform.starts, 1);
    expect(platform.texts, hasLength(1));
    expect(platform.photos, hasLength(1));

    await tester.tap(find.text('Replay'));
    await _until(tester, () => platform.photos.length == 2);
    expect(platform.starts, 2);
    expect(platform.texts.last, 'Congrats to No.2 for winning!');
    expect(platform.photos.last, isNot(orderedEquals(platform.photos.first)));

    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => platform.disposed.length == 2);
    expect(platform.delegates, isEmpty);
  });
}

Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail('VAPX example did not reach the expected state');
}

class _VapxPlatform extends VapPlayerPlatform {
  final delegates = <int, VapResourceDelegate>{};
  final disposed = <int>[];
  final texts = <String?>[];
  final photos = <Uint8List>[];
  int _created = 0;
  int starts = 0;

  @override
  Future<int> create(VapCreationOptions options) async => ++_created;

  @override
  void setResourceDelegate(int playerId, VapResourceDelegate? delegate) {
    if (delegate == null) {
      delegates.remove(playerId);
    } else {
      delegates[playerId] = delegate;
    }
  }

  @override
  Future<void> play(int playerId, VapPlayOptions options) async {
    starts++;
    final delegate = delegates[playerId]!;
    texts.add(
      await delegate.resolveText!(
        const VapResource(
          id: '1',
          type: VapResourceType.text,
          tag: '[textUser]',
        ),
      ),
    );
    photos.add(
      (await delegate.resolveImage!(
        const VapResource(id: '2', type: VapResourceType.image, tag: '[sImg1]'),
      ))!,
    );
  }

  @override
  Stream<VapEvent> vapEventsFor(int playerId) => const Stream.empty();

  @override
  Widget buildViewWithOptions(VapViewOptions options) => const SizedBox();

  @override
  Future<void> dispose(int playerId) async => disposed.add(playerId);
}

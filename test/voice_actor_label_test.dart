import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/features/asmr/presentation/voice_actor_label.dart';
import 'package:flutter/material.dart';

import 'package:doujin_audio/features/asmr/application/voice_avatar_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  testWidgets(
    'scrolling only reads cached portraits and resumes visible misses at 150ms',
    (tester) async {
      final service = _ProbeService(png);
      final catalog = VoiceAvatarCatalog(service: service);
      final controller = ScrollController();
      addTearDown(catalog.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 240,
              child: ScrollActivityGate(
                idleDelay: const Duration(milliseconds: 150),
                child: ListView.builder(
                  controller: controller,
                  itemExtent: 40,
                  itemCount: 3000,
                  itemBuilder: (_, i) => VoiceActorLabel(
                    name: 'Actor $i',
                    catalog: catalog,
                    size: 20,
                    child: Text('Actor $i'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(service.network, hasLength(3));
      controller.jumpTo(400);
      await tester.pump();
      service.blocked.complete();
      for (var i = 11; i <= 50; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        controller.jumpTo(i * 40.0);
      }
      await tester.pump();
      expect(service.network, hasLength(3));
      expect(find.byType(Image), findsOneWidget);
      expect(service.reads.where((name) => name == 'Actor 51'), hasLength(1));
      await tester.pump(const Duration(milliseconds: 149));
      expect(service.network, hasLength(3));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(
        service.network.skip(3),
        unorderedEquals([
          'Actor 50',
          'Actor 52',
          'Actor 53',
          'Actor 54',
          'Actor 55',
        ]),
      );
      controller.jumpTo(0);
      await tester.pump();
      controller.jumpTo(2000);
      await tester.pump();
      expect(service.reads.where((name) => name == 'Actor 51'), hasLength(1));
      catalog.searchChanged();
      await tester.pump(const Duration(milliseconds: 100));
      catalog.searchChanged();
      await tester.pump(const Duration(milliseconds: 149));
      expect(service.network, hasLength(8));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
      expect(service.network, hasLength(8));
    },
  );
}

class _ProbeService extends VoiceAvatarService {
  _ProbeService(this.cached);
  final Uint8List cached;
  final blocked = Completer<void>();
  final reads = <String>[];
  final network = <String>[];

  @override
  Future<Uint8List?> lookup(
    String name,
    Iterable<String> aliases, {
    bool Function()? canFetch,
    bool cacheOnly = false,
  }) async {
    if (cacheOnly) {
      reads.add(name);
      return name == 'Actor 51' ? cached : null;
    }
    expect(canFetch!(), isTrue);
    network.add(name);
    await blocked.future;
    return null;
  }
}

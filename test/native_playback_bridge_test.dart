import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(NativePlaybackChannel.name);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'track stop carries explicit args and decodes readonly boundary flag',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, NativePlaybackMethod.setStopAfterCurrentTrack);
            expect(call.arguments, {'sessionId': 'session', 'enabled': true});
            return {
              'ok': true,
              'value': {'sessionId': 'session', 'stopAfterCurrentTrack': true},
            };
          });
      final result = await NativePlaybackBridge.instance
          .setStopAfterCurrentTrack('session', true);
      expect(result.isOk, true);
      expect(result.valueOrNull!.stopAfterCurrentTrack, true);
      expect(
        result.valueOrNull!
            .copyWith(position: Duration.zero)
            .stopAfterCurrentTrack,
        true,
      );
    },
  );

  test(
    'Android play carries the initial mute only for a faded start',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return {
              'ok': true,
              'value': {'sessionId': 'session'},
            };
          });
      final bridge = NativePlaybackBridge.instance;
      await bridge.play(
        'session',
        transportCommandId: 3,
        initialFadeMultiplier: 0,
      );
      await bridge.play('session');
      expect(calls.first.method, NativePlaybackMethod.play);
      expect(calls.first.arguments, {
        'sessionId': 'session',
        'transportCommandId': 3,
        'exclusive': false,
        'initialFadeMultiplier': 0.0,
      });
      expect(
        calls.last.arguments as Map,
        isNot(contains('initialFadeMultiplier')),
      );
    },
  );

  test('temporary preparation carries persistence exclusion', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return <String, Object?>{'ok': true, 'value': null};
        });
    await NativePlaybackBridge.instance.prepareSession(
      sessionId: 'temporary',
      uri: Uri.parse('https://example.com/a.mp3'),
      title: 'Audio',
      isTemporary: true,
    );
    expect((calls.single.arguments as Map)['isTemporary'], isTrue);
  });

  test('progress event decodes independently from legacy snapshots', () {
    final updates = parseNativePlaybackProgressEvent(<String, Object?>{
      'eventType': 'progress',
      'nativeElapsedRealtimeMs': 8000,
      'updates': <Object?>[
        <String, Object?>{
          'sessionId': ' session-1 ',
          'positionMs': 1500,
          'bufferedPositionMs': 3000,
          'durationMs': 5000,
          'nativeElapsedRealtimeMs': 8000,
        },
      ],
    });

    expect(updates, hasLength(1));
    expect(updates.single.sessionId, 'session-1');
    expect(updates.single.position, const Duration(milliseconds: 1500));
    expect(updates.single.bufferedPosition, const Duration(milliseconds: 3000));
    expect(updates.single.duration, const Duration(milliseconds: 5000));
    expect(updates.single.nativeElapsedRealtimeMs, 8000);
  });

  test('unknown native event is not parsed as progress', () {
    expect(
      parseNativePlaybackProgressEvent(<String, Object?>{
        'eventType': 'future-event',
      }),
      isEmpty,
    );
  });

  test('play decodes success payload into a typed snapshot', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, NativePlaybackMethod.play);
          expect(call.arguments, <String, Object?>{
            'sessionId': 'session-1',
            'transportCommandId': 7,
            'exclusive': true,
          });
          return <String, Object?>{
            'ok': true,
            'value': <String, Object?>{
              'sessionId': 'session-1',
              'playing': true,
              'playWhenReady': true,
              'processingState': 'ready',
              'positionMs': 1500,
              'bufferedPositionMs': 3000,
              'durationMs': 5000,
              'volume': 0.75,
              'speed': 1.5,
              'channelSwap': false,
              'transportCommandId': 7,
            },
          };
        });

    final result = await NativePlaybackBridge.instance.play(
      'session-1',
      transportCommandId: 7,
      exclusive: true,
    );

    expect(result.isOk, isTrue);
    expect(result.valueOrNull, isNotNull);
    expect(result.valueOrNull!.sessionId, 'session-1');
    expect(result.valueOrNull!.position, const Duration(milliseconds: 1500));
    expect(result.valueOrNull!.volume, closeTo(0.75, 0.001));
    expect(result.valueOrNull!.speed, closeTo(1.5, 0.001));
    expect(result.valueOrNull!.transportCommandId, 7);
  });

  test('setPlaybackBehavior forwards the audio focus policy', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, NativePlaybackMethod.setPlaybackBehavior);
          expect(call.arguments, <String, Object?>{
            'headphonesOnly': true,
            'privatePlayback': true,
            'pauseOnAudioDeviceDisconnect': true,
            'requestAudioFocus': false,
            'pauseOnTransientAudioFocusLoss': false,
            'resumeAfterTransientAudioFocusGain': true,
            'softTransitionFade': false,
            'resumeOnHeadphoneReconnect': false,
          });
          return <String, Object?>{'ok': true, 'value': null};
        });

    final result = await NativePlaybackBridge.instance.setPlaybackBehavior(
      headphonesOnly: true,
      privatePlayback: true,
      pauseOnAudioDeviceDisconnect: true,
      requestAudioFocus: false,
      pauseOnTransientAudioFocusLoss: false,
      resumeAfterTransientAudioFocusGain: true,
    );

    expect(result.isOk, isTrue);
  });

  test('setSpeed forwards session id and speed to native playback', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, NativePlaybackMethod.setSpeed);
          expect(call.arguments, <String, Object?>{
            'sessionId': 'session-1',
            'speed': 1.25,
          });
          return <String, Object?>{
            'ok': true,
            'value': <String, Object?>{
              'sessionId': 'session-1',
              'playing': false,
              'playWhenReady': false,
              'processingState': 'ready',
              'positionMs': 0,
              'bufferedPositionMs': 0,
              'durationMs': 5000,
              'speed': 1.25,
              'volume': 1.0,
              'channelSwap': false,
            },
          };
        });

    final result = await NativePlaybackBridge.instance.setSpeed(
      'session-1',
      1.25,
    );

    expect(result.isOk, isTrue);
    expect(result.valueOrNull?.speed, closeTo(1.25, 0.001));
  });

  test(
    'temporary speed forwards nullable override without changing snapshot',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return <String, Object?>{
              'ok': true,
              'value': <String, Object?>{
                'sessionId': 'session-1',
                'playing': true,
                'playWhenReady': true,
                'processingState': 'ready',
                'positionMs': 0,
                'bufferedPositionMs': 0,
                'durationMs': 5000,
                'speed': 1.25,
                'volume': 1.0,
                'channelSwap': false,
              },
            };
          });

      final enabled = await NativePlaybackBridge.instance.setTemporarySpeed(
        'session-1',
        2.0,
      );
      final cleared = await NativePlaybackBridge.instance.setTemporarySpeed(
        'session-1',
        null,
      );

      expect(enabled.valueOrNull?.speed, 1.25);
      expect(cleared.isOk, isTrue);
      expect(calls, hasLength(2));
      expect(calls.first.method, NativePlaybackMethod.setTemporarySpeed);
      expect(calls.first.arguments, <String, Object?>{
        'sessionId': 'session-1',
        'speed': 2.0,
      });
      expect(calls.last.arguments, <String, Object?>{
        'sessionId': 'session-1',
        'speed': null,
      });
    },
  );

  test('setAudioEffects forwards the complete effects payload', () async {
    MethodCall? effectsCall;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          effectsCall = call;
          return <String, Object?>{
            'ok': true,
            'value': <String, Object?>{
              'sessionId': 'session-1',
              'playing': false,
              'playWhenReady': false,
              'processingState': 'ready',
              'positionMs': 0,
              'bufferedPositionMs': 0,
              'durationMs': 5000,
              'speed': 1.0,
              'volume': 1.0,
              'channelSwap': true,
              'audioEffects': <String, Object?>{
                'skipSilenceEnabled': true,
                'noiseReductionEnabled': true,
                'eqEnabled': true,
                'eqPresetId': 'voice_clear',
                'eqBandLevels': <Object?>[
                  <String, Object?>{'frequencyHz': 1000, 'gainDb': 2.5},
                ],
              },
              'eqCapabilities': <String, Object?>{
                'supported': true,
                'minGainDb': -12.0,
                'maxGainDb': 12.0,
                'bands': <Object?>[
                  <String, Object?>{'frequencyHz': 1000},
                ],
              },
            },
          };
        });

    final result = await NativePlaybackBridge.instance.setAudioEffects(
      'session-1',
      NativeAudioEffects(
        state: AudioEffectsState(
          skipSilenceEnabled: true,
          noiseReductionEnabled: true,
          eqEnabled: true,
          eqPresetId: 'voice_clear',
          eqBandLevels: <int, double>{1000: 2.5},
          panning: 0.25,
          frontBack: -0.5,
        ),
        channelSwapEnabled: true,
      ),
    );

    expect(effectsCall?.method, NativePlaybackMethod.setAudioEffects);
    expect(effectsCall?.arguments, <String, Object?>{
      'sessionId': 'session-1',
      'effects': <String, Object?>{
        'skipSilenceEnabled': true,
        'noiseReductionEnabled': true,
        'volumeNormalizationEnabled': false,
        'eqEnabled': true,
        'eqPresetId': 'voice_clear',
        'eqBandLevels': <Object?>[
          <String, Object?>{'frequencyHz': 1000, 'gainDb': 2.5},
        ],
        'panning': 0.25,
        'frontBack': -0.5,
        'pitch': 1.0,
        'stereoWidth': 1.0,
        'peakLimiterEnabled': false,
        'autoOrbitEnabled': false,
        'autoOrbitSpeed': 1.0,
        'channelSwapEnabled': true,
      },
    });
    expect(result.isOk, isTrue);
    expect(result.valueOrNull?.channelSwapEnabled, isTrue);
    expect(result.valueOrNull?.audioEffects.skipSilenceEnabled, isTrue);
    expect(result.valueOrNull?.audioEffects.eqBandLevels[1000], 2.5);
    expect(result.valueOrNull?.eqCapabilities.supported, isTrue);
  });

  test('prepareSession forwards audio effects atomically', () async {
    Map<Object?, Object?>? arguments;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, NativePlaybackMethod.prepareSession);
          arguments = call.arguments as Map<Object?, Object?>;
          return <String, Object?>{'ok': false, 'error': 'test'};
        });

    await NativePlaybackBridge.instance.prepareSession(
      sessionId: 'session-1',
      uri: Uri.file('/audio/one.mp3'),
      title: 'one',
      candidateUris: <Uri>[
        Uri.parse('https://api.asmr.one/audio/one.mp3'),
        Uri.parse('https://api.asmr-100.com/audio/one.mp3'),
      ],
      audioEffects: NativeAudioEffects(
        state: AudioEffectsState(
          skipSilenceEnabled: true,
          eqEnabled: true,
          eqBandLevels: <int, double>{1000: 2.5},
        ),
        channelSwapEnabled: true,
      ),
    );

    final effects = arguments!['audioEffects'] as Map<Object?, Object?>;
    expect(effects['skipSilenceEnabled'], isTrue);
    expect(effects['eqEnabled'], isTrue);
    expect(effects['channelSwapEnabled'], isTrue);
    expect((effects['eqBandLevels'] as List<Object?>).single, <String, Object?>{
      'frequencyHz': 1000,
      'gainDb': 2.5,
    });
    expect(arguments!['candidateUris'], <String>[
      'https://api.asmr.one/audio/one.mp3',
      'https://api.asmr-100.com/audio/one.mp3',
    ]);
  });

  test(
    'snapshot decodes bundle payload and failure keeps structured details',
    () async {
      var callCount = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            callCount++;
            if (callCount == 1) {
              expect(call.method, NativePlaybackMethod.snapshot);
              return <String, Object?>{
                'ok': true,
                'value': <String, Object?>{
                  'focusedSessionId': 'focus-1',
                  'sessions': <Object?>[
                    <String, Object?>{
                      'sessionId': 'focus-1',
                      'playing': false,
                      'playWhenReady': false,
                      'processingState': 'idle',
                      'positionMs': 0,
                      'bufferedPositionMs': 0,
                      'volume': 1.0,
                      'channelSwap': false,
                      'retainedUris': <String>[
                        'content://provider/document/audio-1',
                      ],
                    },
                  ],
                },
              };
            }
            return <String, Object?>{
              'ok': false,
              'errorCode': 'service_unavailable',
              'error': 'native unavailable',
              'details': <String, Object?>{'method': 'pause'},
            };
          });

      final snapshot = await NativePlaybackBridge.instance.snapshot();
      final failure = await NativePlaybackBridge.instance.pause('focus-1');

      expect(snapshot.isOk, isTrue);
      expect(snapshot.valueOrNull?.focusedSessionId, 'focus-1');
      expect(snapshot.valueOrNull?.sessions, hasLength(1));
      expect(snapshot.valueOrNull?.sessions.single.speed, 1.0);
      expect(snapshot.valueOrNull?.sessions.single.retainedUris, <String>[
        'content://provider/document/audio-1',
      ]);
      expect(failure.isFailure, isTrue);
      expect(failure.errorOrNull, 'native unavailable');
      expect(failure.errorCodeOrNull, 'service_unavailable');
      expect(failure.errorDetailsOrNull, <String, Object?>{'method': 'pause'});
    },
  );

  test('PlatformException preserves code and details', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(
            code: 'invalid_argument',
            message: 'sessionId is required',
            details: <String, Object?>{'argument': 'sessionId'},
          );
        });

    final failure = await NativePlaybackBridge.instance.pause('session-1');

    expect(failure.errorOrNull, 'sessionId is required');
    expect(failure.errorCodeOrNull, 'invalid_argument');
    expect(failure.errorDetailsOrNull, <String, Object?>{
      'argument': 'sessionId',
    });
  });

  test('a valid event resets the EventChannel reconnect backoff', () async {
    const eventsChannel = EventChannel(NativePlaybackChannel.eventName);
    final eventSinks = <MockStreamHandlerEventSink>[];
    var listenCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          eventsChannel,
          MockStreamHandler.inline(
            onListen: (_, events) {
              listenCount++;
              eventSinks.add(events);
            },
          ),
        );
    final bridge = NativePlaybackBridge.instance;
    await bridge.stopListening();

    try {
      bridge.startListening();
      await Future<void>.delayed(Duration.zero);
      expect(listenCount, 1);

      eventSinks[0].error(code: 'disconnect-1');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(listenCount, 2);

      eventSinks[1].success(<String, Object?>{
        'sessionId': 'session-1',
        'playing': false,
        'playWhenReady': false,
        'processingState': 'ready',
        'positionMs': 0,
        'bufferedPositionMs': 0,
        'volume': 1.0,
        'channelSwap': false,
      });
      await Future<void>.delayed(Duration.zero);
      eventSinks[1].error(code: 'disconnect-2');
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(listenCount, 3);
    } finally {
      await bridge.stopListening();
    }
  });

  test(
    'EventChannel reconnect uses capped exponential delays indefinitely',
    () {
      expect(List<int>.generate(8, nativePlaybackReconnectDelayMs), <int>[
        200,
        400,
        800,
        1600,
        3200,
        5000,
        5000,
        5000,
      ]);
    },
  );

  test(
    'EventChannel listen exception does not poison subsequent startListening calls',
    () async {
      const eventsChannel = EventChannel(NativePlaybackChannel.eventName);
      var attempt = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            eventsChannel,
            MockStreamHandler.inline(
              onListen: (_, events) {
                attempt++;
                if (attempt == 1) {
                  throw PlatformException(code: 'listen_failed');
                }
              },
            ),
          );
      final bridge = NativePlaybackBridge.instance;
      await bridge.stopListening();

      try {
        bridge.startListening();
        await Future<void>.delayed(Duration.zero);
        await bridge.stopListening();

        bridge.startListening();
        await Future<void>.delayed(Duration.zero);
        expect(attempt, 2);
      } finally {
        await bridge.stopListening();
      }
    },
  );

  test(
    'EventChannel disconnect still schedules reconnect when subscription cancel throws',
    () async {
      const eventsChannel = EventChannel(NativePlaybackChannel.eventName);
      final eventSinks = <MockStreamHandlerEventSink>[];
      final firstListen = Completer<void>();
      final reconnected = Completer<void>();
      var listenCount = 0;
      var cancelAttempts = 0;
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(eventsChannel, null),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            eventsChannel,
            MockStreamHandler.inline(
              onListen: (_, events) {
                listenCount++;
                eventSinks.add(events);
                if (listenCount == 1 && !firstListen.isCompleted) {
                  firstListen.complete();
                } else if (listenCount == 2 && !reconnected.isCompleted) {
                  reconnected.complete();
                }
              },
              onCancel: (_) {
                cancelAttempts++;
                if (cancelAttempts == 1) {
                  throw PlatformException(code: 'cancel_failed');
                }
              },
            ),
          );
      final bridge = NativePlaybackBridge.instance;
      await bridge.stopListening();

      try {
        bridge.startListening();
        await firstListen.future.timeout(const Duration(seconds: 2));
        expect(listenCount, 1);

        eventSinks[0].error(code: 'disconnect');
        await reconnected.future.timeout(const Duration(seconds: 2));
        expect(listenCount, 2);
      } finally {
        await bridge.stopListening();
      }
    },
  );

  test('updateArtwork forwards sessionId, path, and nullable artUri', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return <String, Object?>{'ok': true};
        });

    final withArt = await NativePlaybackBridge.instance.updateArtwork(
      'session-1',
      path: '/audio/track.mp3',
      artUri: Uri.file('/cache/cover.webp'),
    );
    final cleared = await NativePlaybackBridge.instance.updateArtwork(
      'session-1',
      path: '/audio/track.mp3',
    );

    expect(withArt.isOk, isTrue);
    expect(cleared.isOk, isTrue);
    expect(calls, hasLength(2));
    expect(calls.first.method, NativePlaybackMethod.updateArtwork);
    expect(calls.first.arguments, <String, Object?>{
      'sessionId': 'session-1',
      'path': '/audio/track.mp3',
      'artUri': Uri.file('/cache/cover.webp').toString(),
    });
    expect(calls.last.arguments, <String, Object?>{
      'sessionId': 'session-1',
      'path': '/audio/track.mp3',
      'artUri': null,
    });
  });
}

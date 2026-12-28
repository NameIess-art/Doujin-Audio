import 'dart:async';

import 'package:media_kit/media_kit.dart';

class FakePlatformPlayer extends PlatformPlayer {
  FakePlatformPlayer() : super(configuration: const PlayerConfiguration());

  int opens = 0, plays = 0, jumps = 0, adds = 0, removes = 0, moves = 0;
  Object? removeError, playlistModeError, pauseError, addError, seekError;
  int playlistModeWrites = 0;
  int? moveErrorAt;
  Completer<void>? removeGate,
      removeStarted,
      pauseGate,
      pauseStarted,
      openGate,
      openStarted,
      playGate,
      playStarted,
      addGate,
      addStarted,
      moveGate,
      moveStarted,
      seekGate,
      seekStarted,
      disposeGate,
      disposeStarted;
  bool disposed = false;
  bool reorderOnShuffle = false;
  List<Media>? _unshuffledMedias;
  final seeks = <Duration>[];
  final actions = <String>[];

  void setBuffering(bool value) {
    state = state.copyWith(buffering: value);
    bufferingController.add(value);
  }

  void emitPlaying(bool value) {
    state = state.copyWith(playing: value);
    playingController.add(value);
  }

  void emitError(String error) => errorController.add(error);

  void emitDuration(Duration duration) {
    state = state.copyWith(duration: duration);
    durationController.add(duration);
  }

  void emitCompleted() {
    state = state.copyWith(playing: false, completed: true);
    completedController.add(true);
  }

  void completeBeforePlayingEvent() {
    state = state.copyWith(completed: true);
    completedController.add(true);
  }

  void loaded() => emitDuration(const Duration(minutes: 5));

  void advance(int index) {
    state = state.copyWith(
      playlist: Playlist(state.playlist.medias, index: index),
    );
    playlistController.add(state.playlist);
  }

  void emitPosition(Duration position) {
    state = state.copyWith(position: position, completed: false);
    positionController.add(position);
  }

  @override
  Future<void> add(Media media) async {
    adds++;
    if (addStarted?.isCompleted == false) addStarted!.complete();
    await addGate?.future;
    final error = addError;
    addError = null;
    if (error != null) throw error;
    state = state.copyWith(
      playlist: Playlist([
        ...state.playlist.medias,
        media,
      ], index: state.playlist.index),
    );
  }

  @override
  Future<void> remove(int index) async {
    removes++;
    if (removeStarted?.isCompleted == false) removeStarted!.complete();
    await removeGate?.future;
    if (removeError != null) throw removeError!;
    final items = [...state.playlist.medias]..removeAt(index);
    state = state.copyWith(
      playlist: Playlist(
        items,
        index: state.playlist.index - (index < state.playlist.index ? 1 : 0),
      ),
    );
  }

  @override
  Future<void> move(int from, int to) async {
    moves++;
    if (moveStarted?.isCompleted == false) moveStarted!.complete();
    await moveGate?.future;
    if (moves == moveErrorAt) throw StateError('move failed');
    final items = [...state.playlist.medias];
    final current = items[state.playlist.index];
    final item = items.removeAt(from);
    items.insert(from < to ? to - 1 : to, item);
    final next = items.indexWhere((media) => identical(media, current));
    state = state.copyWith(playlist: Playlist(items, index: next));
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opens++;
    if (openStarted?.isCompleted == false) openStarted!.complete();
    await openGate?.future;
    state = state.copyWith(
      playlist: playable as Playlist,
      playing: play,
      position: Duration.zero,
      completed: false,
      duration: Duration.zero,
    );
    playlistController.add(state.playlist);
    durationController.add(Duration.zero);
  }

  @override
  Future<void> jump(int index) async {
    jumps++;
    plays++;
    actions.add('play');
    state = state.copyWith(
      playlist: Playlist(state.playlist.medias, index: index),
      playing: true,
      position: Duration.zero,
      completed: false,
    );
    playlistController.add(state.playlist);
    playingController.add(true);
  }

  @override
  Future<void> play() async {
    if (playStarted?.isCompleted == false) playStarted!.complete();
    final gate = playGate;
    if (gate != null) await gate.future;
    plays++;
    actions.add('play');
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> pause() async {
    if (pauseStarted?.isCompleted == false) pauseStarted!.complete();
    await pauseGate?.future;
    if (pauseError != null) throw pauseError!;
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    if (seekStarted?.isCompleted == false) seekStarted!.complete();
    await seekGate?.future;
    if (seekError != null) throw seekError!;
    emitPosition(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    if (volume == 0) actions.add('mute');
    state = state.copyWith(volume: volume);
  }

  @override
  Future<void> setRate(double rate) async => state = state.copyWith(rate: rate);

  @override
  Future<void> setPlaylistMode(PlaylistMode mode) async {
    playlistModeWrites++;
    final error = playlistModeError;
    playlistModeError = null;
    if (error != null) throw error;
    state = state.copyWith(playlistMode: mode);
  }

  @override
  Future<void> setShuffle(bool shuffle) async {
    if (reorderOnShuffle && shuffle != state.shuffle) {
      final items = state.playlist.medias;
      final current = items[state.playlist.index];
      final List<Media> reordered;
      if (shuffle) {
        _unshuffledMedias = [...items];
        reordered = [items.last, ...items.take(items.length - 1)];
      } else {
        reordered = [
          for (final media in _unshuffledMedias ?? items)
            if (items.any((item) => identical(item, media))) media,
          for (final media in items)
            if (!(_unshuffledMedias ?? items).any(
              (item) => identical(item, media),
            ))
              media,
        ];
      }
      state = state.copyWith(
        playlist: Playlist(
          reordered,
          index: reordered.indexWhere((item) => identical(item, current)),
        ),
        shuffle: shuffle,
      );
      playlistController.add(state.playlist);
    } else {
      state = state.copyWith(shuffle: shuffle);
    }
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (disposeStarted?.isCompleted == false) disposeStarted!.complete();
    await disposeGate?.future;
    if (!videoControllerCompleter.isCompleted) {
      videoControllerCompleter.complete();
    }
    await super.dispose();
  }
}

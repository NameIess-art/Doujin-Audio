enum SessionLoopMode {
  single,
  crossRandom,
  folderSequential,
  crossSequential,
  folderRandom,
  folderOnce,
  crossOnce,
  folderRandomOnce,
  crossRandomOnce,
}

enum TimerMode { manual, trigger }

enum ProcessingState {
  idle,
  loading,
  buffering,
  ready,
  completed,
}

class PlayerState {
  const PlayerState(this.playing, this.processingState);

  final bool playing;
  final ProcessingState processingState;

  PlayerState copyWith({
    bool? playing,
    ProcessingState? processingState,
  }) =>
      PlayerState(
        playing ?? this.playing,
        processingState ?? this.processingState,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayerState &&
          runtimeType == other.runtimeType &&
          playing == other.playing &&
          processingState == other.processingState;

  @override
  int get hashCode => Object.hash(playing, processingState);

  @override
  String toString() =>
      'PlayerState(playing: $playing, processingState: $processingState)';
}

extension SessionLoopModeExtension on SessionLoopMode {
  bool get isShuffle =>
      this == SessionLoopMode.crossRandom ||
      this == SessionLoopMode.folderRandom ||
      this == SessionLoopMode.folderRandomOnce ||
      this == SessionLoopMode.crossRandomOnce;

  bool get isOneShot =>
      this == SessionLoopMode.folderOnce ||
      this == SessionLoopMode.crossOnce ||
      this == SessionLoopMode.folderRandomOnce ||
      this == SessionLoopMode.crossRandomOnce;

  bool get isCrossFolder =>
      this == SessionLoopMode.crossRandom ||
      this == SessionLoopMode.crossSequential ||
      this == SessionLoopMode.crossOnce ||
      this == SessionLoopMode.crossRandomOnce;
}

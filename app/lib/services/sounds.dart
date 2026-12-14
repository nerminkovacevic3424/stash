import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import '../data/repo.dart';

/// The little "swoop!" that plays when a video is saved.
///
/// The sound is made from scratch by tool/make_swoop_sound.py, so it is ours
/// to ship. It can be turned off in Settings; the choice lives in the kv table.
class SaveSound {
  SaveSound._();

  static const _key = 'save_sound';
  static const _asset = 'sounds/swoop.mp3';

  /// Off until [load] runs, so tests and other engines stay quiet.
  static final enabled = ValueNotifier<bool>(false);
  static AudioPlayer? _player;

  /// Reads the saved on/off choice. Call once per engine at startup.
  static Future<void> load(Repo repo) async {
    enabled.value = await repo.kv(_key) != 'off';
  }

  static Future<void> setEnabled(Repo repo, bool on) async {
    enabled.value = on;
    await repo.setKv(_key, on ? 'on' : 'off');
    if (on) unawaited(play());
  }

  /// Plays the swoop, unless it is turned off. Never throws: a missing
  /// audio device must not get in the way of saving.
  static Future<void> play() async {
    if (!enabled.value) return;
    try {
      final player = _player ??= AudioPlayer()
        ..setPlayerMode(PlayerMode.lowLatency)
        // Mix with whatever is playing instead of pausing the user's music.
        ..setAudioContext(
          AudioContextConfig(focus: AudioContextConfigFocus.mixWithOthers, respectSilence: true).build(),
        );
      await player.stop();
      await player.play(AssetSource(_asset), volume: 0.8);
    } catch (e) {
      debugPrint('Save sound failed: $e');
    }
  }
}

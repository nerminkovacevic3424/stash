import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../services/calls.dart';
import '../../services/social.dart';
import 'common.dart';

String callClock(Duration d) {
  final s = d.inSeconds;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}

/// Laid over the whole app: the ringing card, the call screen, or a short
/// "Call ended" note. Shows nothing when there is no call.
class CallOverlay extends StatefulWidget {
  const CallOverlay({super.key, required this.calls});
  final CallService calls;

  @override
  State<CallOverlay> createState() => _CallOverlayState();
}

class _CallOverlayState extends State<CallOverlay> {
  Timer? _tick;
  bool _busy = false;

  CallService get calls => widget.calls;

  @override
  void initState() {
    super.initState();
    calls.addListener(_changed);
  }

  @override
  void dispose() {
    calls.removeListener(_changed);
    _tick?.cancel();
    super.dispose();
  }

  void _changed() {
    if (calls.phase == CallPhase.active) {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    } else {
      _tick?.cancel();
      _tick = null;
    }
    setState(() {});
  }

  Future<void> _act(Future<void> Function() fn) async {
    setState(() => _busy = true);
    try {
      await fn();
    } on SocialError catch (e) {
      _note(e.message);
    } catch (_) {
      _note('Something went wrong with the call');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _error;
  void _note(String text) {
    setState(() => _error = text);
    Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _error = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final phase = calls.phase;
    final note = _error ?? calls.endedNote;
    if (phase == null) {
      if (note == null) return const SizedBox.shrink();
      return _Note(text: note);
    }
    final name = calls.group ? (calls.title.isEmpty ? 'Group call' : calls.title) : calls.peer?.displayName ?? '';
    if (phase == CallPhase.incoming) {
      return Align(
        alignment: Alignment.topCenter,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Material(
              color: const Color(0xFF23233A),
              elevation: 12,
              borderRadius: BorderRadius.circular(22),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    PersonAvatar(person: calls.peer, size: 52),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16),
                          ),
                          Text(
                            calls.group
                                ? '${calls.peer?.displayName ?? ''} · group ${calls.video ? 'video' : 'voice'} call'
                                : calls.video ? 'Incoming video call' : 'Incoming voice call',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    _RoundButton(
                      icon: Icons.call_end,
                      label: 'Decline',
                      color: const Color(0xFFE5484D),
                      size: 48,
                      onTap: _busy ? null : () => _act(calls.decline),
                    ),
                    const SizedBox(width: 8),
                    // On a video call the green button answers with the camera
                    // on; the grey one is for answering with sound only.
                    if (calls.video) ...[
                      _RoundButton(
                        icon: Icons.call,
                        label: 'Answer with sound only',
                        size: 48,
                        onTap: _busy ? null : () => _act(() => calls.accept(withVideo: false)),
                      ),
                      const SizedBox(width: 8),
                    ],
                    _RoundButton(
                      icon: calls.video ? Icons.videocam : Icons.call,
                      label: 'Answer',
                      color: const Color(0xFF30A46C),
                      size: 48,
                      onTap: _busy ? null : () => _act(() => calls.accept(withVideo: calls.video)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final status = switch (phase) {
      CallPhase.outgoing => calls.id == null ? 'Calling…' : 'Ringing…',
      CallPhase.connecting => 'Connecting…',
      CallPhase.reconnecting => 'Reconnecting…',
      _ => calls.startedAt == null ? '' : callClock(DateTime.now().difference(calls.startedAt!)),
    };
    final remoteVideo = calls.hasRemoteVideo;
    final localVideo = calls.hasLocalVideo;
    final controls = Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _RoundButton(
                icon: calls.muted ? Icons.mic_off : Icons.mic,
                label: calls.muted ? 'Unmute' : 'Mute',
                on: calls.muted,
                onTap: calls.toggleMute,
              ),
              const SizedBox(width: 16),
              _RoundButton(
                icon: localVideo ? Icons.videocam : Icons.videocam_off,
                label: localVideo ? 'Turn camera off' : 'Turn camera on',
                on: !localVideo,
                onTap: calls.toggleCamera,
              ),
              const SizedBox(width: 16),
              _RoundButton(
                icon: calls.speaker ? Icons.volume_up : Icons.hearing,
                label: calls.speaker ? 'Use earpiece' : 'Use speaker',
                on: calls.speaker,
                onTap: calls.toggleSpeaker,
              ),
              const SizedBox(width: 16),
              _RoundButton(icon: Icons.call_end, label: 'Hang up', color: const Color(0xFFE5484D), onTap: calls.hangUp),
            ],
          ),
        ),
      ),
    );
    if (calls.group) {
      final peers = calls.peers;
      final groupStatus = peers.isEmpty
          ? (phase == CallPhase.outgoing ? 'Ringing…' : 'Waiting for others…')
          : !peers.any((p) => p.connected)
          ? 'Connecting…'
          : status;
      final me = calls.social.conversations
              .where((c) => c.id == calls.conversationId)
              .expand((c) => c.members)
              .where((m) => m.id == calls.social.me)
              .firstOrNull ??
          calls.peer;
      final tiles = <Widget>[
        _Tile(
          name: 'You',
          person: me,
          video: localVideo ? RTCVideoView(calls.localRenderer, mirror: true, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover) : null,
          onTap: localVideo ? calls.switchCamera : null,
        ),
        for (final p in peers)
          _Tile(
            name: p.person.displayName,
            person: p.person,
            connecting: !p.connected,
            video: p.hasVideo && p.renderer != null
                ? RTCVideoView(p.renderer!, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
                : null,
          ),
      ];
      final columns = tiles.length <= 2 ? 1 : 2;
      final rows = (tiles.length / columns).ceil();
      return Material(
        color: const Color(0xFF111116),
        child: Stack(
          fit: StackFit.expand,
          children: [
            SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                    child: Column(
                      children: [
                        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 17)),
                        Text(groupStatus, style: const TextStyle(color: Colors.white70)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 100),
                      child: Column(
                        children: [
                          for (var r = 0; r < rows; r++)
                            Expanded(
                              child: Row(
                                children: [
                                  for (var c = 0; c < columns; c++)
                                    Expanded(
                                      child: r * columns + c < tiles.length
                                          ? Padding(padding: const EdgeInsets.all(4), child: tiles[r * columns + c])
                                          : const SizedBox.shrink(),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            controls,
          ],
        ),
      );
    }
    return Material(
      color: remoteVideo ? Colors.black : const Color(0xFF16162A),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (remoteVideo)
            RTCVideoView(calls.remoteRenderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)
          else
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PersonAvatar(person: calls.peer, size: 112),
                  const SizedBox(height: 14),
                  Text(name, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(status, style: const TextStyle(color: Colors.white70, fontSize: 16)),
                  const SizedBox(height: 90),
                ],
              ),
            ),
          if (remoteVideo)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black54, Colors.transparent]),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                    child: Column(
                      children: [
                        Text(name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 17)),
                        Text(status, style: const TextStyle(color: Colors.white70)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (localVideo)
            Positioned(
              right: 14,
              top: MediaQuery.paddingOf(context).top + (remoteVideo ? 70 : 14),
              width: 110,
              height: 150,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: GestureDetector(
                  onTap: calls.switchCamera,
                  child: RTCVideoView(calls.localRenderer, mirror: true, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                ),
              ),
            ),
          controls,
        ],
      ),
    );
  }
}

/// One person in a group call: their picture, or their face when the camera is off.
class _Tile extends StatelessWidget {
  const _Tile({required this.name, required this.person, this.video, this.connecting = false, this.onTap});
  final String name;
  final Person? person;
  final Widget? video;
  final bool connecting;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: ColoredBox(
        color: const Color(0xFF24242C),
        child: Stack(
          fit: StackFit.expand,
          children: [
            video ?? Center(child: PersonAvatar(person: person, size: 72)),
            Positioned(
              left: 8,
              bottom: 8,
              right: 8,
              child: Align(
                alignment: Alignment.centerLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(99)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    child: Text(
                      connecting ? '$name · connecting…' : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.label, this.onTap, this.color, this.on = false, this.size = 58});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final bool on;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = color ?? (on ? Colors.white : Colors.white24);
    final fg = color != null ? Colors.white : (on ? Colors.black87 : Colors.white);
    // No Tooltip: this sits above the app's navigator, outside any Overlay.
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: bg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: size, height: size, child: Icon(icon, color: fg, size: size * 0.45)),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Material(
          color: const Color(0xFF23233A),
          borderRadius: BorderRadius.circular(99),
          elevation: 8,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
          ),
        ),
      ),
    ),
  );
}

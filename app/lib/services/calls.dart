import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'social.dart';

/// Where a call is.
enum CallPhase { outgoing, incoming, connecting, active, reconnecting }

/// One-to-one voice and video calls (backend/lib/calls.js).
///
/// The server rings, answers and hangs up, and passes the connection details
/// between the two sides over the live event stream. Sound and picture go
/// straight between the two phones or browsers, through Cloudflare's relay
/// when a network blocks that.
class CallService extends ChangeNotifier {
  CallService(this.social) {
    _sub = social.events.listen(_onEvent);
  }

  final Social social;
  late final StreamSubscription<SocialEvent> _sub;

  /// Told apart from this account's other phones and browsers.
  static final device = List.generate(10, (_) => Random().nextInt(36).toRadixString(36)).join();

  String? id;
  String conversationId = '';
  Person? peer;
  bool video = false;
  bool caller = false;
  CallPhase? phase;
  bool muted = false;
  bool cameraOff = false;
  bool peerCameraOff = false;
  bool speaker = false;
  DateTime? startedAt;

  /// Why the last call ended, shown for a moment.
  String? endedNote;

  // Made on first use, so screens and tests without a call never touch the plugin.
  late final localRenderer = RTCVideoRenderer();
  late final remoteRenderer = RTCVideoRenderer();
  bool _renderersReady = false;
  MediaStream? _local;
  MediaStream? _remote;
  RTCPeerConnection? _pc;
  List<Map<String, dynamic>> _ice = const [];
  final _queued = <Map<String, dynamic>>[];
  final _pendingCandidates = <RTCIceCandidate>[];
  Timer? _dropTimer;
  Timer? _ringTimer;
  bool _remoteSet = false;

  bool get inCall => phase != null;
  bool get hasLocalVideo => (_local?.getVideoTracks().isNotEmpty ?? false) && !cameraOff;
  bool get hasRemoteVideo =>
      (_remote?.getVideoTracks().isNotEmpty ?? false) && !peerCameraOff && phase != CallPhase.outgoing;

  Future<void> _ensureRenderers() async {
    if (_renderersReady) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersReady = true;
  }

  // ---- starting and answering ----

  Future<void> start(String conversationId, Person peer, {required bool video}) async {
    if (inCall) throw const SocialError('You are already in a call');
    endedNote = null;
    await _ensureRenderers();
    _local = await _media(video);
    localRenderer.srcObject = _local;
    this.conversationId = conversationId;
    this.peer = peer;
    this.video = video;
    caller = true;
    phase = CallPhase.outgoing;
    speaker = video;
    notifyListeners();
    try {
      final r = await social.call('/v1/calls/start', body: {'conversationId': conversationId, 'video': video});
      if (phase == null) {
        // Hung up while it was starting.
        unawaited(_post('/v1/calls/end', {'callId': (r['call'] as Map)['id']}));
        return;
      }
      id = (r['call'] as Map)['id'] as String;
      _ice = _iceFrom(r['iceServers']);
      unawaited(Helper.setSpeakerphoneOn(speaker).catchError((_) {}));
      notifyListeners();
    } catch (e) {
      await _teardown();
      rethrow;
    }
  }

  Future<void> accept({required bool withVideo}) async {
    if (phase != CallPhase.incoming || id == null) return;
    _stopRinging();
    try {
      await _ensureRenderers();
      _local = await _media(withVideo);
      localRenderer.srcObject = _local;
      cameraOff = video && !withVideo;
      speaker = withVideo;
      phase = CallPhase.connecting;
      notifyListeners();
      final r = await social.call('/v1/calls/answer', body: {'callId': id, 'device': device});
      _ice = _iceFrom(r['iceServers']);
      unawaited(Helper.setSpeakerphoneOn(speaker).catchError((_) {}));
      await _createPeer();
      for (final s in List.of(_queued)) {
        await _onSignal(s);
      }
      _queued.clear();
    } catch (e) {
      unawaited(_post('/v1/calls/decline', {'callId': id}));
      await _teardown();
      rethrow;
    }
  }

  Future<void> decline() async {
    final callId = id;
    await _teardown();
    if (callId != null) await _post('/v1/calls/decline', {'callId': callId});
  }

  Future<void> hangUp() async {
    final callId = id;
    await _teardown();
    if (callId != null) await _post('/v1/calls/end', {'callId': callId});
  }

  void toggleMute() {
    muted = !muted;
    for (final t in _local?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    notifyListeners();
  }

  Future<void> toggleCamera() async {
    final local = _local;
    if (local == null) return;
    final tracks = local.getVideoTracks();
    if (tracks.isEmpty) {
      // A voice call, or answered without video: add the camera now.
      try {
        final cam = await navigator.mediaDevices.getUserMedia({
          'audio': false,
          'video': {'facingMode': 'user', 'width': {'ideal': 1280}, 'height': {'ideal': 720}},
        });
        final track = cam.getVideoTracks().first;
        await local.addTrack(track);
        // Reuse the video slot the call already has (it only received until
        // now), then agree the change with the other side, or no picture flows.
        final transceivers = await _pc?.getTransceivers() ?? const <RTCRtpTransceiver>[];
        final slot = transceivers
            .where((t) => ((t.mid as String?) ?? '').isNotEmpty && t.receiver.track?.kind == 'video')
            .firstOrNull;
        if (slot != null) {
          await slot.sender.replaceTrack(track);
          await slot.setDirection(TransceiverDirection.SendRecv);
        } else {
          await _pc?.addTrack(track, local);
        }
        localRenderer.srcObject = local;
        cameraOff = false;
        video = true;
        _signal({'camera': true});
        notifyListeners();
        await _offer();
      } catch (_) {
        /* no camera, or permission refused */
      }
      return;
    }
    cameraOff = !cameraOff;
    for (final t in tracks) {
      t.enabled = !cameraOff;
    }
    _signal({'camera': !cameraOff});
    notifyListeners();
  }

  Future<void> switchCamera() async {
    final t = _local?.getVideoTracks().firstOrNull;
    if (t != null) await Helper.switchCamera(t);
  }

  Future<void> toggleSpeaker() async {
    speaker = !speaker;
    try {
      await Helper.setSpeakerphoneOn(speaker);
    } catch (_) {}
    notifyListeners();
  }

  /// When the app opens or the live connection comes back: is someone ringing?
  Future<void> checkRinging() async {
    if (inCall || !social.auth.hasAccount) return;
    try {
      final r = await social.call('/v1/calls/current', body: const {});
      final call = r['call'] as Map<String, dynamic>?;
      if (call != null && call['state'] == 'ringing' && call['calleeId'] == social.me && !inCall) _ringing(call);
    } catch (_) {
      /* offline */
    }
  }

  // ---- events from the server ----

  void _ringing(Map<String, dynamic> call) {
    final callerId = call['callerId'] as String;
    final caller = call['caller'] as Map<String, dynamic>? ?? const {};
    final known = social.conversations
        .where((c) => c.id == call['conversationId'])
        .expand((c) => c.members)
        .where((m) => m.id == callerId)
        .firstOrNull;
    endedNote = null;
    id = call['id'] as String;
    conversationId = call['conversationId'] as String;
    peer = known ?? Person(id: callerId, name: caller['name'] as String? ?? '', username: caller['username'] as String?);
    video = call['video'] == true;
    this.caller = false;
    phase = CallPhase.incoming;
    _queued.clear();
    _startRinging();
    notifyListeners();
  }

  Future<void> _onEvent(SocialEvent e) async {
    if (e.type == 'hello') {
      unawaited(checkRinging());
      return;
    }
    if (e.type != 'call') return;
    final type = e.data['type'];
    final call = e.data['call'] as Map<String, dynamic>? ?? const {};
    final mine = call['id'] == id;
    switch (type) {
      case 'ring':
        if (call['calleeId'] == social.me && !inCall) _ringing(call);
      case 'answered':
        if (!mine || !inCall) return;
        if (!caller) {
          // Answered on another phone or browser.
          if (e.data['device'] != device) await _teardown(note: 'Answered on another device');
          return;
        }
        phase = CallPhase.connecting;
        notifyListeners();
        await _createPeer();
        await _offer();
      case 'signal':
        if (!mine) return;
        final data = Map<String, dynamic>.from(e.data['data'] as Map? ?? const {});
        if (_pc == null) {
          _queued.add(data);
        } else {
          await _onSignal(data);
        }
      case 'end':
        if (!mine) return;
        final status = e.data['status'] as String? ?? 'ended';
        await _teardown(
          note: switch (status) {
            'declined' => caller ? 'Call declined' : 'Call ended',
            'missed' => caller ? 'No answer' : 'Missed call',
            _ => 'Call ended',
          },
        );
    }
  }

  Future<void> _onSignal(Map<String, dynamic> s) async {
    final pc = _pc;
    if (pc == null) return;
    if (s['camera'] is bool) {
      peerCameraOff = s['camera'] != true;
      notifyListeners();
    }
    try {
      final sdp = s['sdp'] as Map?;
      // Both sides changed something at once (rare): the caller's offer wins.
      if (sdp != null &&
          sdp['type'] == 'offer' &&
          caller &&
          pc.signalingState == RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
        return;
      }
      if (sdp != null) {
        await pc.setRemoteDescription(RTCSessionDescription(sdp['sdp'] as String?, sdp['type'] as String?));
        _remoteSet = true;
        for (final c in List.of(_pendingCandidates)) {
          await pc.addCandidate(c).catchError((_) {});
        }
        _pendingCandidates.clear();
        if (sdp['type'] == 'offer') {
          final answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          _signal({'sdp': answer.toMap()});
        }
      }
      final cand = s['candidate'] as Map?;
      if (cand != null && cand['candidate'] != null) {
        final c = RTCIceCandidate(cand['candidate'] as String?, cand['sdpMid'] as String?, (cand['sdpMLineIndex'] as num?)?.toInt());
        if (_remoteSet) {
          await pc.addCandidate(c).catchError((_) {});
        } else {
          _pendingCandidates.add(c);
        }
      }
    } catch (err) {
      debugPrint('call signal failed: $err');
    }
  }

  // ---- the connection ----

  Future<void> _createPeer() async {
    final pc = await createPeerConnection({'iceServers': _ice, 'sdpSemantics': 'unified-plan'});
    _pc = pc;
    _remoteSet = false;
    final local = _local;
    if (local != null) {
      for (final t in local.getTracks()) {
        await pc.addTrack(t, local);
      }
    }
    // Always able to receive a picture, so the other side can turn their camera on later.
    // (The caller's offer then carries a video slot; the side answering gets its slots from that offer.)
    if (caller && (local == null || local.getVideoTracks().isEmpty)) {
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
    }
    pc.onIceCandidate = (c) {
      if (c.candidate != null) _signal({'candidate': c.toMap()});
    };
    pc.onTrack = (event) async {
      if (phase == null) return;
      final remote = _remote ??= event.streams.isNotEmpty ? event.streams.first : await createLocalMediaStream('remote');
      if (!remote.getTracks().any((t) => t.id == event.track.id)) await remote.addTrack(event.track);
      // Point the picture at the stream again, so a camera turned on later shows up.
      if (event.track.kind == 'video') remoteRenderer.srcObject = null;
      remoteRenderer.srcObject = remote;
      notifyListeners();
    };
    pc.onConnectionState = (state) {
      if (_pc != pc || phase == null) return;
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _dropTimer?.cancel();
          _dropTimer = null;
          phase = CallPhase.active;
          startedAt ??= DateTime.now();
          if (cameraOff) _signal({'camera': false});
          notifyListeners();
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          phase = CallPhase.reconnecting;
          notifyListeners();
          // Networks drop for a moment (a lift, switching Wi-Fi); give it a while.
          _dropTimer ??= Timer(const Duration(seconds: 20), () => unawaited(hangUp()));
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          if (caller) unawaited(_offer(restart: true));
          _dropTimer ??= Timer(const Duration(seconds: 15), () => unawaited(hangUp()));
        default:
      }
    };
  }

  Future<void> _offer({bool restart = false}) async {
    final pc = _pc;
    if (pc == null) return;
    try {
      final offer = await pc.createOffer(restart ? {'iceRestart': true} : const {});
      await pc.setLocalDescription(offer);
      _signal({'sdp': offer.toMap()});
    } catch (err) {
      debugPrint('call offer failed: $err');
    }
  }

  void _signal(Map<String, dynamic> data) {
    final callId = id;
    if (callId != null) unawaited(_post('/v1/calls/signal', {'callId': callId, 'data': data}));
  }

  Future<void> _post(String path, Map<String, Object?> body) async {
    try {
      await social.call(path, body: body);
    } catch (_) {}
  }

  // ---- ringing: vibration, since a ring sound needs a file we would ship ----

  void _startRinging() {
    _ringTimer?.cancel();
    unawaited(HapticFeedback.heavyImpact());
    _ringTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) => unawaited(HapticFeedback.heavyImpact()));
  }

  void _stopRinging() {
    _ringTimer?.cancel();
    _ringTimer = null;
  }

  Future<void> _teardown({String? note}) async {
    _stopRinging();
    _dropTimer?.cancel();
    _dropTimer = null;
    final pc = _pc;
    _pc = null;
    try {
      await pc?.close();
    } catch (_) {}
    for (final t in _local?.getTracks() ?? const <MediaStreamTrack>[]) {
      try {
        await t.stop();
      } catch (_) {}
    }
    try {
      await _local?.dispose();
    } catch (_) {}
    _local = null;
    _remote = null;
    if (_renderersReady) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    }
    unawaited(Helper.setSpeakerphoneOn(false).catchError((_) {}));
    id = null;
    phase = null;
    peer = null;
    muted = false;
    cameraOff = false;
    peerCameraOff = false;
    startedAt = null;
    _queued.clear();
    _pendingCandidates.clear();
    endedNote = note;
    notifyListeners();
    if (note != null) {
      Timer(const Duration(milliseconds: 2500), () {
        if (endedNote == note && !inCall) {
          endedNote = null;
          notifyListeners();
        }
      });
    }
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    _stopRinging();
    unawaited(_pc?.close());
    if (_renderersReady) {
      unawaited(localRenderer.dispose());
      unawaited(remoteRenderer.dispose());
    }
    super.dispose();
  }
}

List<Map<String, dynamic>> _iceFrom(Object? raw) => [
  for (final s in (raw as List? ?? const [])) Map<String, dynamic>.from(s as Map),
];

Future<MediaStream> _media(bool video) async {
  try {
    return await navigator.mediaDevices.getUserMedia({
      'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
      'video': video ? {'facingMode': 'user', 'width': {'ideal': 1280}, 'height': {'ideal': 720}} : false,
    });
  } catch (e) {
    throw SocialError(
      video
          ? 'Swoopsy needs the camera and microphone for video calls. Allow them in your phone\'s settings.'
          : 'Swoopsy needs the microphone for calls. Allow it in your phone\'s settings.',
    );
  }
}

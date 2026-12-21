import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'social.dart';

/// Where a call is.
enum CallPhase { outgoing, incoming, connecting, active, reconnecting }

/// Someone else in a call, as the call screen shows them.
class CallPeerView {
  const CallPeerView({required this.person, this.renderer, this.hasVideo = false, this.connected = false});
  final Person person;

  /// Their picture (null in screenshots, where there is no camera plugin).
  final RTCVideoRenderer? renderer;
  final bool hasVideo;
  final bool connected;
}

/// One connection: to the other side, or to one person in a group call.
class _Link {
  _Link(this.userId, this.person, this.pc, {required this.impolite});
  final String userId;
  final Person person;
  final RTCPeerConnection pc;

  /// This side wins when both send an offer at once.
  final bool impolite;
  RTCVideoRenderer? renderer;
  MediaStream? remote;
  bool cameraOff = false;
  bool connected = false;
  bool remoteSet = false;
  final candidates = <RTCIceCandidate>[];
  Timer? dropTimer;

  bool get hasVideo => (remote?.getVideoTracks().isNotEmpty ?? false) && !cameraOff;
}

/// Voice and video calls (backend/lib/calls.js): one-to-one, and group calls
/// of up to 6.
///
/// The server rings, answers and hangs up, and passes the connection details
/// between the sides over the live event stream. Sound and picture go
/// straight between the phones or browsers, through Cloudflare's relay
/// when a network blocks that. In a group call every two people have their
/// own connection; whoever joins sends the first offer to everyone in it.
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

  /// One-to-one: the other person. Group: who started it.
  Person? peer;
  bool group = false;

  /// The group's name (group calls).
  String title = '';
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

  /// Group calls going on in your groups, by chat, so a chat can offer "Join".
  final groupCalls = <String, Map<String, dynamic>>{};

  /// Everyone else in a group call (screenshots set this directly).
  List<CallPeerView>? peersOverride;

  // Made on first use, so screens and tests without a call never touch the plugin.
  late final localRenderer = RTCVideoRenderer();
  late final remoteRenderer = RTCVideoRenderer();
  bool _renderersReady = false;
  MediaStream? _local;
  final _links = <String, _Link>{};
  List<Map<String, dynamic>> _ice = const [];

  /// Signals that came before their connection was ready, by sender.
  final _early = <String, List<Map<String, dynamic>>>{};
  Timer? _ringTimer;

  bool get inCall => phase != null;
  String get _me => social.me;
  bool get hasLocalVideo => (_local?.getVideoTracks().isNotEmpty ?? false) && !cameraOff;
  bool get hasRemoteVideo {
    final only = _links.values.firstOrNull;
    return (only?.remote?.getVideoTracks().isNotEmpty ?? false) && !peerCameraOff && phase != CallPhase.outgoing;
  }

  /// Everyone else connected or connecting, in the order they came.
  List<CallPeerView> get peers =>
      peersOverride ??
      [
        for (final l in _links.values)
          CallPeerView(person: l.person, renderer: l.renderer, hasVideo: l.hasVideo, connected: l.connected),
      ];

  Future<void> _ensureRenderers() async {
    if (_renderersReady) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersReady = true;
  }

  Conversation? _conversation(String id) => social.conversations.where((c) => c.id == id).firstOrNull;

  Person _person(String conversationId, String userId, [Map<String, dynamic>? fallback]) =>
      _conversation(conversationId)?.members.where((m) => m.id == userId).firstOrNull ??
      Person(id: userId, name: fallback?['name'] as String? ?? '', username: fallback?['username'] as String?);

  // ---- starting and answering ----

  /// Calls the other person in a one-to-one chat, or everyone in a group
  /// (joining its call if one is already going on).
  Future<void> start(String conversationId, {required bool video}) async {
    if (inCall) throw const SocialError('You are already in a call');
    final c = _conversation(conversationId);
    final isGroup = c?.isGroup ?? false;
    final who = isGroup ? _person(conversationId, _me) : c?.others(_me).firstOrNull;
    if (who == null) throw const SocialError('Nobody to call');
    endedNote = null;
    await _ensureRenderers();
    _local = await _media(video);
    localRenderer.srcObject = _local;
    this.conversationId = conversationId;
    peer = who;
    group = isGroup;
    title = isGroup && c != null ? c.titleFor(_me) : '';
    this.video = video;
    caller = true;
    phase = CallPhase.outgoing;
    speaker = video;
    notifyListeners();
    try {
      final r = await social.call(
        '/v1/calls/start',
        body: {'conversationId': conversationId, 'video': video, 'device': device},
      );
      final call = Map<String, dynamic>.from(r['call'] as Map);
      if (phase == null) {
        // Hung up while it was starting.
        unawaited(_post('/v1/calls/end', {'callId': call['id']}));
        return;
      }
      id = call['id'] as String;
      _ice = _iceFrom(r['iceServers']);
      unawaited(Helper.setSpeakerphoneOn(speaker).catchError((_) {}));
      if (isGroup) {
        this.video = call['video'] == true || video;
        _noteGroup(call);
        // Joined a call already going on: connect to everyone in it.
        final others = _participants(call).where((p) => p != _me).toList();
        if (others.isNotEmpty) {
          phase = CallPhase.connecting;
          for (final p in others) {
            await _connect(p, offer: true);
          }
        }
      }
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
      final call = Map<String, dynamic>.from(r['call'] as Map);
      if (group) {
        _noteGroup(call);
        // The newcomer calls everyone already in it.
        for (final p in _participants(call)) {
          if (p != _me) await _connect(p, offer: true);
        }
      } else {
        await _connect(call['callerId'] as String, offer: false);
      }
      notifyListeners();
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
        localRenderer.srcObject = local;
        cameraOff = false;
        video = true;
        for (final link in List.of(_links.values)) {
          // Reuse the video slot the connection already has (it only received
          // until now), then agree the change with the other side, or no picture flows.
          final transceivers = await link.pc.getTransceivers();
          final slot = transceivers
              .where((t) => ((t.mid as String?) ?? '').isNotEmpty && t.receiver.track?.kind == 'video')
              .firstOrNull;
          if (slot != null) {
            await slot.sender.replaceTrack(track);
            await slot.setDirection(TransceiverDirection.SendRecv);
          } else {
            await link.pc.addTrack(track, local);
          }
          _signal(link.userId, {'camera': true});
          await _offer(link);
        }
        notifyListeners();
      } catch (_) {
        /* no camera, or permission refused */
      }
      return;
    }
    cameraOff = !cameraOff;
    for (final t in tracks) {
      t.enabled = !cameraOff;
    }
    for (final u in _links.keys) {
      _signal(u, {'camera': !cameraOff});
    }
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

  /// When the app opens or the live connection comes back: is someone
  /// ringing, and which group calls are going on?
  Future<void> checkRinging() async {
    if (!social.auth.hasAccount) return;
    try {
      final r = await social.call('/v1/calls/current', body: const {});
      groupCalls
        ..clear()
        ..addAll({
          for (final g in (r['groupCalls'] as List? ?? const []))
            (g as Map)['conversationId'] as String: Map<String, dynamic>.from(g),
        });
      final call = r['call'] as Map<String, dynamic>?;
      if (call != null && !inCall && _ringsMe(call)) _ringing(call);
      notifyListeners();
    } catch (_) {
      /* offline */
    }
  }

  // ---- events from the server ----

  List<String> _participants(Map<String, dynamic> call) => [
    for (final p in (call['participants'] as List? ?? const [])) p as String,
  ];

  /// A call that rings for this account and that this account is not in yet.
  bool _ringsMe(Map<String, dynamic> call) => call['group'] == true
      ? !_participants(call).contains(_me)
      : call['state'] == 'ringing' && call['calleeId'] == _me;

  void _noteGroup(Map<String, dynamic> call) {
    if (call['group'] == true) groupCalls[call['conversationId'] as String] = call;
  }

  void _ringing(Map<String, dynamic> call) {
    final cid = call['conversationId'] as String;
    endedNote = null;
    id = call['id'] as String;
    conversationId = cid;
    peer = _person(cid, call['callerId'] as String, call['caller'] as Map<String, dynamic>?);
    group = call['group'] == true;
    title = group ? (_conversation(cid)?.titleFor(_me) ?? '') : '';
    video = call['video'] == true;
    caller = false;
    phase = CallPhase.incoming;
    _early.clear();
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
    final call = Map<String, dynamic>.from(e.data['call'] as Map? ?? const {});
    final mine = id != null && call['id'] == id;
    if (call['group'] == true) {
      if (type == 'end') {
        groupCalls.remove(call['conversationId']);
      } else {
        _noteGroup(call);
      }
    }
    switch (type) {
      case 'ring':
        if (!inCall && _ringsMe(call)) _ringing(call);
      case 'ring-end':
        // Group call: the ringing stopped (declined here or elsewhere, or nobody picked up in time).
        if (mine && phase == CallPhase.incoming) await _teardown(note: 'Missed call');
      case 'answered':
        if (!mine || !inCall) return;
        if (!caller) {
          // Answered on another phone or browser.
          if (e.data['device'] != device) await _teardown(note: 'Answered on another device');
          return;
        }
        phase = CallPhase.connecting;
        notifyListeners();
        final link = await _connect(call['calleeId'] as String, offer: false, oneToOneCaller: true);
        await _offer(link);
      case 'joined':
        final who = e.data['userId'] as String?;
        if (!mine || who == null) break;
        if (who == _me) {
          // Joined from another phone or browser while it rang here.
          if (phase == CallPhase.incoming && e.data['device'] != device) await _teardown(note: 'Answered on another device');
          break;
        }
        // Someone new: they call us.
        if (phase == CallPhase.outgoing) phase = CallPhase.connecting;
      case 'left':
        final who = e.data['userId'] as String?;
        if (mine && who != null) await _drop(who);
      case 'signal':
        if (!mine) return;
        final data = Map<String, dynamic>.from(e.data['data'] as Map? ?? const {});
        final from = e.data['from'] as String? ?? (call['callerId'] == _me ? call['calleeId'] : call['callerId']) as String? ?? '';
        final link = _links[from];
        final sdp = data['sdp'] as Map?;
        if (link != null) {
          await _onSignal(link, data);
        } else if (group && phase != CallPhase.incoming && sdp?['type'] == 'offer') {
          // A newcomer's first offer: connect back to them.
          await _onSignal(await _connect(from, offer: false), data);
        } else {
          (_early[from] ??= []).add(data);
        }
      case 'end':
        if (!mine) break;
        final status = e.data['status'] as String? ?? 'ended';
        await _teardown(
          note: switch (status) {
            'declined' => caller ? 'Call declined' : 'Call ended',
            'missed' => caller ? (group ? 'Nobody joined' : 'No answer') : 'Missed call',
            _ => 'Call ended',
          },
        );
        return;
    }
    notifyListeners();
  }

  Future<void> _onSignal(_Link link, Map<String, dynamic> s) async {
    final pc = link.pc;
    if (s['camera'] is bool) {
      link.cameraOff = s['camera'] != true;
      if (!group) peerCameraOff = link.cameraOff;
      notifyListeners();
    }
    try {
      final sdp = s['sdp'] as Map?;
      if (sdp != null) {
        // Both sides changed something at once (rare): one side's offer wins.
        if (sdp['type'] == 'offer' && pc.signalingState == RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
          if (link.impolite) return;
          await pc.setLocalDescription(RTCSessionDescription('', 'rollback'));
        }
        await pc.setRemoteDescription(RTCSessionDescription(sdp['sdp'] as String?, sdp['type'] as String?));
        link.remoteSet = true;
        for (final c in List.of(link.candidates)) {
          await pc.addCandidate(c).catchError((_) {});
        }
        link.candidates.clear();
        if (sdp['type'] == 'offer') {
          final answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          _signal(link.userId, {'sdp': answer.toMap()});
        }
      }
      final cand = s['candidate'] as Map?;
      if (cand != null && cand['candidate'] != null) {
        final c = RTCIceCandidate(cand['candidate'] as String?, cand['sdpMid'] as String?, (cand['sdpMLineIndex'] as num?)?.toInt());
        if (link.remoteSet) {
          await pc.addCandidate(c).catchError((_) {});
        } else {
          link.candidates.add(c);
        }
      }
    } catch (err) {
      debugPrint('call signal failed: $err');
    }
  }

  // ---- the connections ----

  /// Opens a connection to one person. [offer]: this side sends the first
  /// offer now (the newcomer in a group call).
  Future<_Link> _connect(String userId, {required bool offer, bool oneToOneCaller = false}) async {
    final existing = _links[userId];
    if (existing != null) return existing;
    final pc = await createPeerConnection({'iceServers': _ice, 'sdpSemantics': 'unified-plan'});
    final link = _Link(
      userId,
      group ? _person(conversationId, userId) : (peer ?? _person(conversationId, userId)),
      pc,
      impolite: group ? _me.compareTo(userId) < 0 : caller,
    );
    _links[userId] = link;
    if (group) {
      final r = RTCVideoRenderer();
      await r.initialize();
      link.renderer = r;
    }
    final local = _local;
    if (local != null) {
      for (final t in local.getTracks()) {
        await pc.addTrack(t, local);
      }
    }
    // Always able to receive a picture, so the other side can turn their camera on later.
    // (The offer then carries a video slot; the side answering gets its slots from that offer.)
    if ((offer || oneToOneCaller) && (local == null || local.getVideoTracks().isEmpty)) {
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
    }
    pc.onIceCandidate = (c) {
      if (c.candidate != null) _signal(userId, {'candidate': c.toMap()});
    };
    pc.onTrack = (event) async {
      if (phase == null || _links[userId] != link) return;
      final remote = link.remote ??= event.streams.isNotEmpty ? event.streams.first : await createLocalMediaStream('remote-$userId');
      if (!remote.getTracks().any((t) => t.id == event.track.id)) await remote.addTrack(event.track);
      // Point the picture at the stream again, so a camera turned on later shows up.
      final renderer = group ? link.renderer : remoteRenderer;
      if (renderer != null) {
        if (event.track.kind == 'video') renderer.srcObject = null;
        renderer.srcObject = remote;
      }
      notifyListeners();
    };
    pc.onConnectionState = (state) => _onState(link, state);
    if (offer) await _offer(link);
    // Anything that came before this connection existed.
    final early = _early.remove(userId);
    if (early != null) {
      for (final s in early) {
        await _onSignal(link, s);
      }
    }
    return link;
  }

  void _onState(_Link link, RTCPeerConnectionState state) {
    if (_links[link.userId] != link || phase == null) return;
    switch (state) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        link.dropTimer?.cancel();
        link.dropTimer = null;
        link.connected = true;
        phase = CallPhase.active;
        startedAt ??= DateTime.now();
        if (cameraOff) _signal(link.userId, {'camera': false});
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        link.connected = false;
        if (!group) phase = CallPhase.reconnecting;
        // Networks drop for a moment (a lift, switching Wi-Fi); give it a while.
        link.dropTimer ??= Timer(const Duration(seconds: 20), () => unawaited(group ? _drop(link.userId) : hangUp()));
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        if (link.impolite) unawaited(_offer(link, restart: true));
        link.dropTimer ??= Timer(const Duration(seconds: 15), () => unawaited(group ? _drop(link.userId) : hangUp()));
      default:
    }
    notifyListeners();
  }

  /// Closes the connection to one person who left a group call.
  Future<void> _drop(String userId) async {
    final link = _links.remove(userId);
    if (link == null) return;
    await _closeLink(link);
    notifyListeners();
  }

  Future<void> _closeLink(_Link link) async {
    link.dropTimer?.cancel();
    try {
      await link.pc.close();
    } catch (_) {}
    final r = link.renderer;
    if (r != null) {
      r.srcObject = null;
      unawaited(r.dispose());
    }
  }

  Future<void> _offer(_Link link, {bool restart = false}) async {
    try {
      final offer = await link.pc.createOffer(restart ? {'iceRestart': true} : const {});
      await link.pc.setLocalDescription(offer);
      _signal(link.userId, {'sdp': offer.toMap()});
    } catch (err) {
      debugPrint('call offer failed: $err');
    }
  }

  void _signal(String to, Map<String, dynamic> data) {
    final callId = id;
    if (callId != null) unawaited(_post('/v1/calls/signal', {'callId': callId, 'to': to, 'data': data}));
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
    final links = List.of(_links.values);
    _links.clear();
    for (final l in links) {
      await _closeLink(l);
    }
    for (final t in _local?.getTracks() ?? const <MediaStreamTrack>[]) {
      try {
        await t.stop();
      } catch (_) {}
    }
    try {
      await _local?.dispose();
    } catch (_) {}
    _local = null;
    if (_renderersReady) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    }
    unawaited(Helper.setSpeakerphoneOn(false).catchError((_) {}));
    id = null;
    phase = null;
    peer = null;
    group = false;
    title = '';
    muted = false;
    cameraOff = false;
    peerCameraOff = false;
    startedAt = null;
    _early.clear();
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
    for (final l in _links.values) {
      unawaited(_closeLink(l));
    }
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

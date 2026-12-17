import 'dart:async';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'auth.dart';
import 'reminders.dart';
import 'social.dart';

/// Message and friend-request notifications through Firebase Cloud Messaging.
///
/// The Firebase project's settings come in at build time
/// (--dart-define=FIREBASE_API_KEY=… and the others below, set by the APK
/// workflow). Without them push is simply off and the app works as before.
/// The phone shows the notification itself while the app is in the
/// background or closed; while it is open the chat list updates live instead.
class PushService {
  PushService(this.auth, this.social);
  final Auth auth;
  final Social social;

  static const _apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const _appId = String.fromEnvironment('FIREBASE_APP_ID');
  static const _senderId = String.fromEnvironment('FIREBASE_SENDER_ID');
  static const _projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');

  static bool get configured =>
      !kIsWeb && Platform.isAndroid && _apiKey != '' && _appId != '' && _senderId != '' && _projectId != '';

  /// Tapping a notification: the chat to open, or null for the Friends screen.
  void Function(String? conversationId)? onOpen;

  /// Tapping a call notification: see whether it is still ringing.
  VoidCallback? onCall;

  bool _started = false;
  String? _token;

  /// The account the token was last registered for.
  String? _registeredFor;

  Future<void> start() async {
    if (_started || !configured) return;
    _started = true;
    try {
      await Firebase.initializeApp(
        options: const FirebaseOptions(apiKey: _apiKey, appId: _appId, messagingSenderId: _senderId, projectId: _projectId),
      );
      await Reminders.createChannel('messages', 'Messages', 'New chat messages and friend requests');
      final messaging = FirebaseMessaging.instance;
      FirebaseMessaging.onMessageOpenedApp.listen(_opened);
      final initial = await messaging.getInitialMessage();
      if (initial != null) _opened(initial);
      messaging.onTokenRefresh.listen((t) {
        _token = t;
        _registeredFor = null;
        unawaited(sync());
      });
      _token = await messaging.getToken();
      auth.addListener(() => unawaited(sync()));
      await sync();
    } catch (e) {
      debugPrint('push unavailable: $e');
    }
  }

  /// Asks Android 13+ for permission to show notifications (once is enough).
  Future<void> askPermission() async {
    if (!_started) return;
    try {
      await FirebaseMessaging.instance.requestPermission();
    } catch (_) {}
  }

  /// Tells the server which account this phone belongs to now.
  Future<void> sync() async {
    final token = _token;
    final user = auth.hasAccount ? auth.user?.id : null;
    if (token == null || user == null || user == _registeredFor) return;
    try {
      await social.call('/v1/push/register', body: {'token': token, 'platform': 'android'});
      _registeredFor = user;
      // Android 13+ asks once; later calls return the saved answer.
      await askPermission();
    } catch (_) {
      // Offline: tried again on the next sign-in, token change or launch.
    }
  }

  /// Before signing out: this phone stops getting the account's notifications.
  Future<void> unregister() async {
    final token = _token;
    if (token == null || !auth.hasAccount) return;
    try {
      await social.call('/v1/push/unregister', body: {'token': token});
    } catch (_) {}
    _registeredFor = null;
  }

  void _opened(RemoteMessage m) {
    final type = m.data['type'];
    if (type == 'message') {
      onOpen?.call(m.data['conversationId'] as String?);
    } else if (type == 'call') {
      onCall?.call();
    } else if (type == 'friends') {
      onOpen?.call(null);
    }
  }
}

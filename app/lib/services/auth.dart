import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/repo.dart';
import 'api.dart';

/// Who is using the app: an account on the Swoopsy server, or a guest whose
/// library lives only on this device.
class AuthUser {
  const AuthUser({
    required this.id,
    required this.email,
    required this.name,
    this.emailVerified = false,
    this.username,
    this.inviteCode,
    this.bio = '',
    this.avatar,
  });

  /// Someone using the app without an account.
  static const guest = AuthUser(id: '', email: '', name: '');

  final String id;
  final String email;
  final String name;
  final bool emailVerified;

  /// The @name friends find you by; null until chosen.
  final String? username;

  /// The code in your personal invite link.
  final String? inviteCode;

  /// A few words about you, shown on your profile.
  final String bio;

  /// Server path of your profile photo (/v1/avatars/…), or null.
  final String? avatar;

  bool get isGuest => id.isEmpty;
  String get initial {
    final s = name.isNotEmpty ? name : email;
    return s.isEmpty ? '?' : s.substring(0, 1).toUpperCase();
  }

  factory AuthUser.fromJson(Map<String, dynamic> j) => AuthUser(
    id: j['id'] as String,
    email: j['email'] as String,
    name: j['name'] as String? ?? '',
    emailVerified: j['emailVerified'] == true,
    username: j['username'] as String?,
    inviteCode: j['inviteCode'] as String?,
    bio: j['bio'] as String? ?? '',
    avatar: j['avatar'] as String?,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'email': email,
    'name': name,
    'emailVerified': emailVerified,
    'username': username,
    'inviteCode': inviteCode,
    'bio': bio,
    'avatar': avatar,
  };
}

/// Thrown with a message that can be shown to the user as is.
class AuthError implements Exception {
  const AuthError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Accounts on the Swoopsy server (backend/lib/accounts.js).
///
/// The server hands out a session token on sign-in. It is kept on the device
/// with the user's profile, so the app opens signed in without a network
/// round trip; [refresh] checks it with the server in the background.
class Auth extends ChangeNotifier {
  Auth(this.repo, this.api);
  final Repo repo;
  final Api api;

  static const minPassword = 8;
  static const _sessionKey = 'auth_session';

  /// Runs after the server accepts a sign-in and before the app shows the
  /// library, with the account id. The store uses it to hand the local
  /// library over to the account (see SyncService.adopt).
  Future<void> Function(String userId)? beforeSignIn;

  AuthUser? _user;
  String? _token;

  AuthUser? get user => _user;
  String? get token => _token;

  /// Past the sign-in screen: with an account or as a guest.
  bool get signedIn => _user != null;

  /// Signed in to a real account, so the library syncs.
  bool get hasAccount => _token != null;

  /// Restores the session saved by the last launch.
  Future<void> load() async {
    final raw = await repo.kv(_sessionKey);
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        if (j['guest'] == true) {
          _user = AuthUser.guest;
        } else {
          _token = j['token'] as String;
          _user = AuthUser.fromJson(j['user'] as Map<String, dynamic>);
        }
      } catch (_) {
        _user = null;
        _token = null;
      }
    } else if (await repo.kv('auth_user') != null) {
      // Signed in with the old on-device accounts: carry on as a guest, so
      // nobody is locked out of their library. Signing in later moves it into
      // the account.
      _user = AuthUser.guest;
      await _save();
    }
    // The old on-device accounts kept password hashes here; nothing reads them now.
    if (await repo.kv('auth_accounts') != null) await repo.setKv('auth_accounts', null);
    if (await repo.kv('auth_user') != null) await repo.setKv('auth_user', null);
    if (hasAccount) unawaited(refresh());
  }

  Future<void> _save() => repo.setKv(
    _sessionKey,
    _user == null
        ? null
        : _user!.isGuest
        ? jsonEncode({'guest': true})
        : jsonEncode({'token': _token, 'user': _user!.toJson()}),
  );

  static String? validateEmail(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter your email';
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v) ? null : 'That does not look like an email';
  }

  static String? validatePassword(String? value) =>
      (value ?? '').length >= minPassword ? null : 'Use at least $minPassword characters';

  /// Runs a server call, turning failures into messages for the screen.
  Future<Map<String, dynamic>> _call(
    String path, {
    Map<String, Object?>? body,
    bool get = false,
    bool auth = true,
  }) async {
    try {
      return await api.call(path, body: body, get: get, token: auth ? _token : null);
    } on Unreachable {
      throw const AuthError('Can\'t reach the Swoopsy server. Check your connection and try again.');
    } on ApiError catch (e) {
      if (auth && e.signedOut && _token != null) await _clear();
      throw AuthError(e.message);
    }
  }

  Future<void> _start(Map<String, dynamic> answer) async {
    final user = AuthUser.fromJson(answer['user'] as Map<String, dynamic>);
    await beforeSignIn?.call(user.id);
    _token = answer['token'] as String;
    _user = user;
    await _save();
    notifyListeners();
  }

  Future<void> _setUser(Map<String, dynamic> answer) async {
    if (_token == null) return;
    _user = AuthUser.fromJson(answer['user'] as Map<String, dynamic>);
    await _save();
    notifyListeners();
  }

  /// Forgets the session on this device only.
  Future<void> _clear() async {
    _token = null;
    _user = null;
    await _save();
    notifyListeners();
  }

  /// Picks up changes made elsewhere (name, confirmed email). Signs out
  /// quietly if the server no longer accepts the session; does nothing offline.
  Future<void> refresh() async {
    if (_token == null) return;
    try {
      await _setUser(await api.call('/v1/auth/me', get: true, token: _token));
    } on ApiError catch (e) {
      if (e.signedOut) await _clear();
    } on Unreachable {
      // Offline: keep the saved profile.
    }
  }

  /// The server turned the session down during sync.
  Future<void> sessionExpired() => _token == null ? Future.value() : _clear();

  Future<void> signIn(String email, String password) async =>
      _start(await _call('/v1/auth/login', body: {'email': email.trim(), 'password': password}, auth: false));

  Future<void> signUp({required String name, required String email, required String password}) async => _start(
    await _call(
      '/v1/auth/register',
      body: {'name': name.trim(), 'email': email.trim(), 'password': password},
      auth: false,
    ),
  );

  /// Uses the app without an account; the library stays on this device.
  Future<void> continueAsGuest() async {
    _token = null;
    _user = AuthUser.guest;
    await _save();
    notifyListeners();
  }

  /// Ends the session on the server too. Works offline (the token is then
  /// just forgotten here).
  Future<void> signOut() async {
    final token = _token;
    if (token != null) {
      try {
        await api.call('/v1/auth/logout', token: token, timeout: const Duration(seconds: 6));
      } catch (_) {}
    }
    await _clear();
  }

  Future<void> updateName(String name) async {
    if (_user?.isGuest ?? true) return;
    await _setUser(await _call('/v1/auth/profile', body: {'name': name.trim()}));
  }

  Future<void> updateBio(String bio) async {
    if (_user?.isGuest ?? true) return;
    await _setUser(await _call('/v1/auth/profile', body: {'bio': bio}));
  }

  /// A new profile photo: JPEG, PNG or WebP bytes, already made small.
  Future<void> setPhoto(List<int> bytes) async {
    await _setUser(await _call('/v1/profile/photo', body: {'image': base64Encode(bytes)}));
  }

  Future<void> removePhoto() async {
    await _setUser(await _call('/v1/profile/photo/remove'));
  }

  /// Other devices are signed out; this one stays in.
  Future<void> changePassword({required String current, required String next}) async {
    await _call('/v1/auth/password', body: {'current': current, 'next': next});
  }

  /// Emails a link to choose a new password. Answers the same whether or not
  /// the email has an account.
  Future<void> requestPasswordReset(String email) async {
    await _call('/v1/auth/forgot', body: {'email': email.trim()}, auth: false);
  }

  Future<void> resendVerification() async {
    await _call('/v1/auth/verify/resend');
  }

  /// Deletes the account and everything synced to it, then signs out.
  Future<void> deleteAccount(String password) async {
    await _call('/v1/auth/delete', body: {'password': password});
    await _clear();
  }
}

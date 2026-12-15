import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../config.dart';
import '../models.dart';
import 'device_meta.dart';
import 'link_parser.dart';

/// Thrown when the backend could not be reached (offline, timeout, 5xx).
class Unreachable implements Exception {}

/// The backend answered with an error meant for the user (wrong password,
/// expired link…). [message] can be shown as is.
class ApiError implements Exception {
  const ApiError(this.status, this.message, [this.code]);
  final int status;
  final String message;
  final String? code;

  /// The session is no longer valid (signed out elsewhere, password changed).
  bool get signedOut => status == 401;

  @override
  String toString() => 'ApiError($status, $message)';
}

/// kv key holding a server address entered in Settings.
const backendUrlKey = 'backend_url';

class Api {
  Api({http.Client? client, String? baseUrl}) : _client = client ?? http.Client() {
    _device = DeviceMeta(client: _client);
    this.baseUrl = baseUrl ?? Config.backendUrl;
  }

  final http.Client _client;
  late final DeviceMeta _device;
  String _base = '';

  /// Where the backend lives. Set at build time, or changed in Settings
  /// (stored under [backendUrlKey]) so one build can point at any server.
  String get baseUrl => _base;
  set baseUrl(String value) {
    final v = value.trim();
    _base = (v.isEmpty ? Config.backendUrl : v).replaceFirst(RegExp(r'/+$'), '');
  }

  /// True when the server answers its health check.
  Future<bool> ping() async {
    try {
      final res = await _client.get(Uri.parse('$_base/health')).timeout(const Duration(seconds: 6));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> _post(String path, Map<String, Object?> body, Duration timeout) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse('$_base$path'),
            headers: {'content-type': 'application/json', if (Config.appKey.isNotEmpty) 'x-app-key': Config.appKey},
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } catch (_) {
      throw Unreachable();
    }
    if (res.statusCode >= 500 || res.statusCode == 429) throw Unreachable();
    if (res.statusCode != 200) return null;
    final json = jsonDecode(utf8.decode(res.bodyBytes));
    return json is Map<String, dynamic> ? json : null;
  }

  /// A JSON call to the accounts and sync API. Throws [Unreachable] when the
  /// server cannot be reached and [ApiError] when it says no.
  Future<Map<String, dynamic>> call(
    String path, {
    Map<String, Object?>? body,
    String? token,
    bool get = false,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = Uri.parse('$_base$path');
    final headers = {
      'content-type': 'application/json',
      if (Config.appKey.isNotEmpty) 'x-app-key': Config.appKey,
      'authorization': ?(token == null ? null : 'Bearer $token'),
    };
    final http.Response res;
    try {
      res =
          await (get
                  ? _client.get(uri, headers: headers)
                  : _client.post(uri, headers: headers, body: jsonEncode(body ?? const {})))
              .timeout(timeout);
    } catch (_) {
      throw Unreachable();
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    final map = json is Map<String, dynamic> ? json : const <String, dynamic>{};
    if (res.statusCode == 200 && json is Map<String, dynamic>) return json;
    // A 5xx without a message, or an HTML error page from a proxy: the server is not really there.
    if (res.statusCode >= 500 && map['code'] == null) throw Unreachable();
    final message = map['error'];
    throw ApiError(
      res.statusCode,
      message is String && message.isNotEmpty ? message : 'Something went wrong (${res.statusCode}). Try again.',
      map['code'] as String?,
    );
  }

  /// Sends a file as it is (not JSON), reading it piece by piece, and
  /// reports how much has gone out. Throws [Unreachable] or [ApiError].
  Future<Map<String, dynamic>> upload(
    String path, {
    required Stream<List<int>> data,
    required int length,
    required String token,
    void Function(double done)? onProgress,
  }) async {
    final req = http.StreamedRequest('POST', Uri.parse('$_base$path'))
      ..contentLength = length
      ..headers['content-type'] = 'application/octet-stream'
      ..headers['authorization'] = 'Bearer $token';
    if (Config.appKey.isNotEmpty) req.headers['x-app-key'] = Config.appKey;
    var sent = 0;
    unawaited(
      data
          .map((chunk) {
            sent += chunk.length;
            if (length > 0) onProgress?.call((sent / length).clamp(0, 1).toDouble());
            return chunk;
          })
          .pipe(req.sink)
          .catchError((Object _) {}),
    );
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(req).timeout(const Duration(minutes: 10)));
    } catch (_) {
      throw Unreachable();
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    final map = json is Map<String, dynamic> ? json : const <String, dynamic>{};
    if (res.statusCode == 200 && json is Map<String, dynamic>) return json;
    if (res.statusCode >= 500 && map['code'] == null) throw Unreachable();
    final message = map['error'];
    throw ApiError(
      res.statusCode,
      message is String && message.isNotEmpty ? message : 'That file could not be sent (${res.statusCode}).',
      map['code'] as String?,
    );
  }

  /// Opens a long-lived response (the live updates stream). The caller
  /// cancels the body's subscription to close it.
  Future<http.StreamedResponse> openStream(String path, {required String token}) {
    final req = http.Request('GET', Uri.parse('$_base$path'))
      ..headers['authorization'] = 'Bearer $token'
      ..headers['accept'] = 'text/event-stream';
    if (Config.appKey.isNotEmpty) req.headers['x-app-key'] = Config.appKey;
    return _client.send(req).timeout(const Duration(seconds: 20));
  }

  /// Resolves short links and fetches the preview: from the phone first
  /// (the platforms answer devices more readily than servers), then through
  /// the backend if that found nothing. Throws [Unreachable] only when
  /// neither route could be reached.
  Future<PostMeta?> metadata(String url, {Duration timeout = const Duration(seconds: 8)}) async {
    PostMeta? local;
    var deviceReached = true;
    try {
      // A browser is not allowed to read other sites' pages, so on the web
      // only the server can fetch previews.
      if (kIsWeb) throw UnsupportedError('no cross-site fetch in a browser');
      local = await _device.fetch(url).timeout(timeout);
    } catch (_) {
      deviceReached = false;
    }
    // Carousels and boards: only the server lists every photo, so ask it even when the phone got a preview.
    if (local != null && local.ok && !mayHaveSlides(url)) return local;
    try {
      final j = await _post('/v1/metadata', {'url': url}, timeout);
      final remote = j == null ? null : PostMeta.fromJson(j);
      if (remote != null && (remote.ok || local == null)) return remote;
    } on Unreachable {
      if (!deviceReached) rethrow;
    }
    return local;
  }

  /// Asks the AI to describe the post and pick (or propose) a folder for it.
  Future<AiAnswer> suggest({
    required Platform2 platform,
    required String? author,
    required String? caption,
    required String? thumbnailUrl,
    required List<String> hashtags,
    required List<Folder> folders,
    required Map<String, FolderContext> context,
    required List<Map<String, String>> hints,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final j = await _post('/v1/suggest', {
      'platform': platform.name,
      'author': author,
      'caption': caption,
      'thumbnailUrl': thumbnailUrl,
      'hashtags': hashtags,
      'folders': [
        for (final f in folders)
          if (!f.isUnsorted) (context[f.id] ?? const FolderContext()).toJson(f),
      ],
      'hints': hints,
    }, timeout);
    if (j == null) return AiAnswer.empty;
    final d = j['description'];
    final description = d is String && d.trim().isNotEmpty ? d.trim() : null;
    final s = j['suggestion'];
    FolderSuggestion? suggestion;
    if (s is Map) {
      if (s['kind'] == 'existing' && folders.any((f) => f.id == s['folderId'])) {
        suggestion = FolderSuggestion.existing(s['folderId'] as String, SuggestionSource.ai);
      } else if (s['kind'] == 'new' && s['name'] is String) {
        suggestion = FolderSuggestion.create(s['name'] as String, (s['emoji'] as String?) ?? '📁');
      }
    }
    final tags = [
      for (final t in (j['tags'] as List?) ?? const [])
        if (t is String && t.trim().isNotEmpty) t.trim().toLowerCase().replaceAll(',', ' '),
    ];
    return AiAnswer(suggestion: suggestion, description: description, tags: tags);
  }

  /// The practical content of a caption (ingredients, steps, tips) and the
  /// place it is about, if any.
  Future<(List<String>, String?)> extract({required Platform2 platform, required String caption}) async {
    final j = await _post('/v1/extract', {'platform': platform.name, 'caption': caption}, const Duration(seconds: 20));
    final points = [
      for (final p in (j?['points'] as List?) ?? const [])
        if (p is String && p.trim().isNotEmpty) p.trim(),
    ];
    final place = j?['place'];
    return (points, place is String && place.trim().isNotEmpty ? place.trim() : null);
  }

  /// Ids of the posts that match [query] by meaning, best first. Null when
  /// the AI could not be asked.
  Future<List<String>?> search(String query, List<Map<String, String>> posts) async {
    final j = await _post('/v1/search', {'query': query, 'posts': posts}, const Duration(seconds: 25));
    if (j == null || j['failed'] == true) return null;
    return ((j['ids'] as List?) ?? const []).whereType<String>().toList();
  }

  /// Raw tidy-up suggestions: folder merges and moves out of Unsorted.
  Future<Map<String, dynamic>?> tidy(Map<String, Object?> library) async {
    final j = await _post('/v1/tidy', library, const Duration(seconds: 40));
    return j == null || j['failed'] == true ? null : j;
  }
}

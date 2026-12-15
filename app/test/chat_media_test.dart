import 'package:flutter_test/flutter_test.dart';
import 'package:stash/services/social.dart';
import 'package:stash/ui/social/chat_media.dart' show mediaSummary, quoteText;

void main() {
  test('reacting adds, changes and removes your reaction', () {
    var r = <Reaction>[const Reaction('❤️', ['ben'])];
    r = Reaction.toggled(r, 'me', '❤️');
    expect(r.single.userIds, ['ben', 'me']);
    r = Reaction.toggled(r, 'me', '😂');
    expect({for (final x in r) x.emoji: x.userIds}, {'❤️': ['ben'], '😂': ['me']});
    r = Reaction.toggled(r, 'me', '😂');
    expect(r.map((x) => x.emoji), ['❤️']);
  });

  test('messages read reactions and media from the server', () {
    final m = Message.fromJson({
      'id': 4,
      'conversationId': 'c',
      'kind': 'media',
      'text': 'Look',
      'createdAt': '2026-12-15T10:00:00Z',
      'attachment': {
        'type': 'media',
        'items': [
          {'kind': 'image', 'url': '/v1/chat/media/a', 'width': 900, 'height': 600},
          {'kind': 'video', 'url': '/v1/chat/media/b', 'poster': '/v1/chat/media/c', 'duration': 12},
        ],
      },
      'reactions': [
        {'emoji': '😂', 'userIds': ['me', 'ben']},
      ],
    });
    expect(m.reactionOf('me'), '😂');
    final items = m.attachment!.media;
    expect(items.map((i) => i.kind), ['image', 'video']);
    expect(items.first.aspect, 1.5);
    expect(items.last.poster, '/v1/chat/media/c');
    expect(mediaSummary(items, 'Look'), '📎 2 photos and videos: Look');
    expect(mediaSummary(items.sublist(1), ''), '🎥 Video');
  });

  test('replies read the answered message', () {
    final m = Message.fromJson({
      'id': 9,
      'conversationId': 'c',
      'kind': 'text',
      'text': 'Tacos!',
      'createdAt': '2026-12-15T10:00:00Z',
      'replyTo': {
        'id': 4,
        'sender': {'id': 'ana', 'name': 'Ana Lee', 'username': 'ana'},
        'kind': 'media',
        'text': '',
        'attachment': {
          'type': 'media',
          'items': [
            {'kind': 'image', 'url': '/v1/chat/media/a'},
          ],
        },
        'deleted': false,
      },
    });
    expect(m.replyTo!.id, 4);
    expect(m.replyTo!.sender!.name, 'Ana Lee');
    expect(quoteText(m.replyTo!), '📷 Photo');
    expect(m.copyWith(pending: 'failed').replyTo!.id, 4);
    final gone = Message.fromJson({
      'id': 10,
      'conversationId': 'c',
      'kind': 'text',
      'text': 'ok',
      'createdAt': '2026-12-15T10:00:00Z',
      'replyTo': {'id': 4, 'kind': 'text', 'text': '', 'deleted': true},
    });
    expect(quoteText(gone.replyTo!), 'Message deleted');
  });
}

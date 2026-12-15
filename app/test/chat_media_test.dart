import 'package:flutter_test/flutter_test.dart';
import 'package:stash/services/social.dart';
import 'package:stash/ui/social/chats_screen.dart' show mediaSummary;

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
}

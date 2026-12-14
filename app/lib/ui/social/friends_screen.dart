import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/store.dart';
import '../../services/social.dart';
import '../dialogs.dart';
import 'chats_screen.dart';
import 'common.dart';

/// Shown instead of social screens for guests: friends need an account.
class NeedsAccount extends StatelessWidget {
  const NeedsAccount({super.key, required this.what});
  final String what;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.group_outlined, size: 48, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text('Sign in to use $what', style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          const Text(
            'Friends, chats and shared folders need a Swoopsy account. Sign in from Settings; your library comes with you.',
            textAlign: TextAlign.center,
          ),
        ],
      ),
    ),
  );
}

/// Choose or change your @username.
Future<void> editUsername(BuildContext context, Store store) async {
  final current = store.auth.user?.username ?? '';
  while (true) {
    final v = await promptText(
      context,
      title: current.isEmpty ? 'Pick a username' : 'Change your username',
      message: 'Friends find you by it. Letters, numbers, dots and underscores.',
      hint: 'e.g. ana.cooks',
      initial: current,
      confirmLabel: 'Save',
      capitalization: TextCapitalization.none,
    );
    if (v == null || !context.mounted) return;
    final err = usernameError(v);
    if (err != null) {
      toast(context, err);
      continue;
    }
    final ok = await succeeded(context, () => store.social.setUsername(v.trim().replaceFirst('@', '').toLowerCase()));
    if (ok || !context.mounted) return;
    // Taken or rejected: the error was shown; ask again.
  }
}

/// Ask to be friends, or accept, after looking up an invite code.
Future<void> acceptInvite(BuildContext context, Store store, String code) async {
  final person = await guarded(context, () => store.social.lookupInvite(code));
  if (person == null || !context.mounted) return;
  if (person.id == store.social.me) {
    toast(context, 'That is your own invite link');
    return;
  }
  final state = store.social.stateOf(person.id);
  if (state == 'friends') {
    toast(context, 'You and ${person.displayName} are already friends');
    return;
  }
  final ok = await confirm(
    context,
    title: 'Add ${person.displayName}?',
    message: state == 'incoming'
        ? '${person.displayName} already asked to be your friend.'
        : 'They get a friend request and can accept it.',
    confirmLabel: state == 'incoming' ? 'Accept' : 'Send request',
    icon: Icons.person_add_alt_1_rounded,
  );
  if (!ok || !context.mounted) return;
  final res = await guarded(context, () => store.social.request(code: code));
  if (res != null && context.mounted) {
    toast(context, res == 'friends' ? 'You are now friends with ${person.displayName}' : 'Request sent');
  }
}

class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key, required this.store});
  final Store store;

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> {
  Store get store => widget.store;
  Social get social => store.social;
  final _search = TextEditingController();
  Timer? _debounce;
  List<Person>? _results;
  bool _searching = false;
  String _last = '';

  @override
  void initState() {
    super.initState();
    if (store.auth.hasAccount) {
      unawaited(social.refreshFriends().catchError((_) {}));
      unawaited(social.refreshBlocked().catchError((_) {}));
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onQuery(String v) {
    _debounce?.cancel();
    final q = v.trim();
    final code = inviteCodeIn(q);
    if (code != null) {
      _search.clear();
      setState(() => _results = null);
      unawaited(acceptInvite(context, store, code));
      return;
    }
    if (q.length < 2) {
      setState(() => _results = null);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      _last = q;
      setState(() => _searching = true);
      try {
        final r = await social.search(q);
        if (mounted && _last == q) setState(() => _results = r);
      } catch (e) {
        if (mounted) toast(context, e.toString());
      } finally {
        if (mounted) setState(() => _searching = false);
      }
    });
  }

  Future<void> _message(Person p) async {
    final c = await guarded(context, () => social.openDirect(p.id));
    if (c != null && mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ConversationScreen(store: store, conversationId: c.id),
        ),
      );
    }
  }

  Widget _action(Person p) {
    final state = p.state ?? social.stateOf(p.id);
    switch (state) {
      case 'friends':
        return IconButton(
          tooltip: 'Message',
          icon: const Icon(Icons.chat_bubble_outline_rounded),
          onPressed: () => _message(p),
        );
      case 'incoming':
        return FilledButton.tonal(
          onPressed: () => guarded(context, () => social.respond(p.id, true)).then((_) => _refreshResults()),
          child: const Text('Accept'),
        );
      case 'outgoing':
        return TextButton(
          onPressed: () => guarded(context, () => social.unfriend(p.id)).then((_) => _refreshResults()),
          child: const Text('Cancel request'),
        );
      default:
        return FilledButton.tonal(
          onPressed: () => guarded(context, () => social.request(userId: p.id)).then((_) => _refreshResults()),
          child: const Text('Add'),
        );
    }
  }

  void _refreshResults() {
    // Results carry the state they had when searched; recompute from the lists.
    if (_results != null && mounted) {
      setState(() => _results = [for (final p in _results!) Person(id: p.id, name: p.name, username: p.username)]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Friends')),
      body: !store.auth.hasAccount
          ? const NeedsAccount(what: 'friends')
          : ListenableBuilder(
              listenable: Listenable.merge([social, store.auth]),
              builder: (context, _) {
                final user = store.auth.user;
                return RefreshIndicator(
                  onRefresh: () => social.refresh(),
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 32),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: TextField(
                          controller: _search,
                          onChanged: _onQuery,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search_rounded),
                            hintText: '@username, name, email or invite link',
                            suffixIcon: _searching
                                ? const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ),
                      if (_results != null) ...[
                        if (_results!.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(20),
                            child: Text('Nobody found. Try their @username or full email.'),
                          ),
                        for (final p in _results!)
                          ListTile(
                            leading: PersonAvatar(person: p, store: widget.store),
                            title: Text(p.displayName),
                            subtitle: p.username == null ? null : Text('@${p.username}'),
                            trailing: _action(p),
                          ),
                        const Divider(),
                      ],
                      if (user?.username == null)
                        _Callout(
                          icon: Icons.alternate_email_rounded,
                          text: 'Pick a username so friends can find you.',
                          action: 'Pick one',
                          onTap: () => editUsername(context, store),
                        ),
                      _InviteCard(store: store),
                      if (social.incoming.isNotEmpty) ...[
                        _Header('Requests · ${social.incoming.length}'),
                        for (final p in social.incoming)
                          ListTile(
                            leading: PersonAvatar(person: p, store: widget.store),
                            title: Text(p.displayName),
                            subtitle: Text(
                              p.username == null ? 'Wants to be friends' : '@${p.username} wants to be friends',
                            ),
                            trailing: Wrap(
                              spacing: 4,
                              children: [
                                IconButton(
                                  tooltip: 'Block',
                                  icon: const Icon(Icons.block_rounded),
                                  onPressed: () => blockFlow(context, store, p),
                                ),
                                IconButton(
                                  tooltip: 'Decline',
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () => guarded(context, () => social.respond(p.id, false)),
                                ),
                                FilledButton(
                                  onPressed: () => guarded(context, () => social.respond(p.id, true)),
                                  child: const Text('Accept'),
                                ),
                              ],
                            ),
                          ),
                      ],
                      _Header(social.friends.isEmpty ? 'Friends' : 'Friends · ${social.friends.length}'),
                      if (social.friends.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                          child: Text(
                            'No friends yet. Search above, or send someone your invite link.',
                            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      for (final p in social.friends)
                        ListTile(
                          leading: PersonAvatar(person: p, store: widget.store),
                          title: Text(p.displayName),
                          subtitle: p.username == null ? null : Text('@${p.username}'),
                          onTap: () => _message(p),
                          trailing: PopupMenuButton<String>(
                            onSelected: (v) async {
                              if (v == 'message') return _message(p);
                              if (v == 'block') return blockFlow(context, store, p);
                              final ok = await confirm(
                                context,
                                title: 'Unfriend ${p.displayName}?',
                                message:
                                    'Folders you share with each other stop being shared. Your chat stays, but you can\'t send new messages.',
                                confirmLabel: 'Unfriend',
                                destructive: true,
                              );
                              if (ok && context.mounted) await guarded(context, () => social.unfriend(p.id));
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'message', child: Text('Message')),
                              PopupMenuItem(value: 'remove', child: Text('Unfriend')),
                              PopupMenuItem(value: 'block', child: Text('Block')),
                            ],
                          ),
                        ),
                      if (social.outgoing.isNotEmpty) ...[
                        _Header('Waiting for them · ${social.outgoing.length}'),
                        for (final p in social.outgoing)
                          ListTile(
                            leading: PersonAvatar(person: p, store: widget.store),
                            title: Text(p.displayName),
                            subtitle: const Text('Request sent'),
                            trailing: TextButton(
                              onPressed: () => guarded(context, () => social.unfriend(p.id)),
                              child: const Text('Cancel'),
                            ),
                          ),
                      ],
                      if (social.blocked.isNotEmpty) ...[
                        _Header('Blocked · ${social.blocked.length}'),
                        for (final p in social.blocked)
                          ListTile(
                            leading: PersonAvatar(person: p),
                            title: Text(p.displayName),
                            subtitle: const Text('Can\'t find you, message you or see your folders'),
                            trailing: TextButton(
                              onPressed: () => guarded(context, () => social.unblock(p.id)),
                              child: const Text('Unblock'),
                            ),
                          ),
                      ],
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _Callout extends StatelessWidget {
  const _Callout({required this.icon, required this.text, required this.action, required this.onTap});
  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.primaryContainer,
      child: ListTile(
        leading: Icon(icon),
        title: Text(text),
        trailing: TextButton(onPressed: onTap, child: Text(action)),
      ),
    ),
  );
}

class _InviteCard extends StatelessWidget {
  const _InviteCard({required this.store});
  final Store store;

  @override
  Widget build(BuildContext context) {
    final user = store.auth.user;
    final code = user?.inviteCode;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Card(
        elevation: 0,
        color: scheme.surfaceContainerHigh,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PersonAvatar(
                    person: Person(id: user?.id ?? '', name: user?.name ?? '', username: user?.username),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user?.name.isNotEmpty == true ? user!.name : 'You',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          user?.username != null ? '@${user!.username}' : 'No username yet',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => editUsername(context, store),
                    child: Text(user?.username == null ? 'Pick' : 'Change'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text('Invite friends with your link. Anyone who opens it can send you a request.'),
              if (code != null) ...[
                const SizedBox(height: 8),
                SelectableText(inviteLinkFor(code), style: TextStyle(color: scheme.primary)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: const Text('Copy link'),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: inviteLinkFor(code)));
                        if (context.mounted) toast(context, 'Invite link copied');
                      },
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.share_rounded, size: 18),
                      label: const Text('Share'),
                      onPressed: () => shareText(context, 'Add me on Swoopsy: ${inviteLinkFor(code)}'),
                    ),
                    TextButton(
                      onPressed: () async {
                        final ok = await confirm(
                          context,
                          title: 'Make a new link?',
                          message: 'Your current link stops working. Requests already sent stay.',
                          confirmLabel: 'New link',
                        );
                        if (ok && context.mounted) await guarded(context, () => store.social.resetInvite());
                      },
                      child: const Text('New link'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The phone's share menu, or the clipboard where there is none.
Future<void> shareText(BuildContext context, String text) async {
  try {
    await const MethodChannel('stash/open').invokeMethod<void>('shareText', {'text': text, 'title': 'Swoopsy'});
  } catch (_) {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) toast(context, 'Copied. Paste it into a message.');
  }
}

/// Blocks someone after saying what that does.
Future<void> blockFlow(BuildContext context, Store store, Person person) async {
  final ok = await confirm(
    context,
    title: 'Block ${person.displayName}?',
    message:
        'They are removed from your friends and can\'t find you, send you requests or message you. Folders you share with each other stop being shared. They are not told. You can unblock them from Friends.',
    confirmLabel: 'Block',
    icon: Icons.block_rounded,
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  final done = await succeeded(context, () => store.social.block(person.id));
  if (done && context.mounted) toast(context, '${person.displayName} is blocked');
}

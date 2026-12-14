import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../data/store.dart';
import '../services/api.dart';
import '../services/auth.dart';
import '../services/reminders.dart';
import '../services/sounds.dart';
import 'package:image_picker/image_picker.dart';

import 'dialogs.dart';
import 'qr_scan_screen.dart';
import 'social/common.dart';
import 'auth_screens.dart';
import 'theme.dart';

/// Settings: the signed-in account, and the server the app talks to.
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.store});
  final Store store;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        _AccountSection(store: store),
        const SizedBox(height: 16),
        if (!kIsWeb) ...const [
          _Card(icon: Icons.notifications_none_rounded, child: _NotificationsSection()),
          SizedBox(height: 16),
        ],
        _Card(
          padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
          child: ValueListenableBuilder<bool>(
            valueListenable: SaveSound.enabled,
            builder: (context, on, _) => SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.volume_up_outlined),
              title: const Text('Swoop sound'),
              subtitle: const Text('Play a little swoop when a video is saved.'),
              value: on,
              onChanged: (v) => SaveSound.setEnabled(store.repo, v),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _Card(
          icon: Icons.cloud_outlined,
          child: _ServerSection(store: store),
        ),
      ],
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.icon, this.padding = const EdgeInsets.all(20)});
  final IconData? icon;
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (icon != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 40,
                  height: 40,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, size: 22, color: scheme.onPrimaryContainer),
                ),
              ),
            child,
          ],
        ),
      ),
    );
  }
}

/// Whether reminders can reach the user, and a way to fix it when they cannot.
class _NotificationsSection extends StatefulWidget {
  const _NotificationsSection();

  @override
  State<_NotificationsSection> createState() => _NotificationsSectionState();
}

class _NotificationsSectionState extends State<_NotificationsSection> with WidgetsBindingObserver {
  bool? _on;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from the system settings page: look again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    final on = await Reminders.enabled();
    if (mounted) setState(() => _on = on);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final on = _on;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Notifications', style: theme.textTheme.titleMedium)),
            if (on != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: on ? const Color(0x2230A46C) : scheme.errorContainer,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  on ? 'On' : 'Off',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: on ? const Color(0xFF218358) : scheme.onErrorContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          on == false
              ? 'Reminders cannot reach you while notifications are off.'
              : 'Used only for the reminders you set on saved posts.',
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
        ),
        const SizedBox(height: 16),
        if (on == false)
          FilledButton.tonal(style: fullWidthButton, 
            onPressed: () async {
              await Reminders.ensurePermission(context);
              await _check();
            },
            child: const Text('Turn on notifications'),
          )
        else
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            onPressed: Reminders.openSettings,
            child: const Text('Notification settings'),
          ),
      ],
    );
  }
}

/// Profile, sync status, password, sign out and delete account. A guest is
/// offered an account instead.
class _AccountSection extends StatelessWidget {
  const _AccountSection({required this.store});
  final Store store;
  Auth get auth => store.auth;

  void _snack(BuildContext context, String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _editName(BuildContext context, AuthUser user) async {
    final name = await promptText(
      context,
      title: 'Your name',
      hint: 'Name',
      initial: user.name,
      capitalization: TextCapitalization.words,
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await auth.updateName(name);
    } on AuthError catch (e) {
      if (context.mounted) _snack(context, e.message);
    }
  }

  Future<void> _editBio(BuildContext context, AuthUser user) async {
    final bio = await promptText(
      context,
      title: 'Bio',
      message: 'A few words about you and what you save. Friends see it on your profile. Up to 160 characters.',
      hint: 'e.g. Pasta, trains and slow travel',
      initial: user.bio,
      maxLines: 3,
      allowEmpty: true,
    );
    if (bio == null) return;
    try {
      await auth.updateBio(bio);
    } on AuthError catch (e) {
      if (context.mounted) _snack(context, e.message);
    }
  }

  Future<void> _photo(BuildContext context, AuthUser user) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose a photo'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            if (!kIsWeb)
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Take a photo'),
                onTap: () => Navigator.pop(context, 'camera'),
              ),
            if (user.avatar != null)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
                title: Text('Remove photo', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => Navigator.pop(context, 'remove'),
              ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    try {
      if (choice == 'remove') {
        await auth.removePhoto();
        if (context.mounted) _snack(context, 'Photo removed');
        return;
      }
      // Made small on the phone: a profile photo never needs more.
      final file = await ImagePicker().pickImage(
        source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
        preferredCameraDevice: CameraDevice.front,
      );
      if (file == null) return;
      await auth.setPhoto(await file.readAsBytes());
      if (context.mounted) _snack(context, 'Profile photo saved');
    } on AuthError catch (e) {
      if (context.mounted) _snack(context, e.message);
    } catch (_) {
      if (context.mounted) _snack(context, 'That photo could not be used. Try another one.');
    }
  }

  Future<void> _changePassword(BuildContext context) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _PasswordDialog(auth: auth),
    );
    if (changed == true && context.mounted) _snack(context, 'Password changed. Your other devices are signed out.');
  }

  Future<void> _resendVerification(BuildContext context) async {
    try {
      await auth.resendVerification();
      if (context.mounted) _snack(context, 'Sent. Check your inbox for the link.');
    } on AuthError catch (e) {
      if (context.mounted) _snack(context, e.message);
    }
  }

  Future<void> _signOut(BuildContext context) async {
    final ok = await confirm(
      context,
      icon: Icons.logout_rounded,
      title: 'Sign out?',
      message: 'Your saves stay in your account and come back when you sign in again, here or on the web.',
      confirmLabel: 'Sign out',
    );
    if (ok != true || !context.mounted) return;
    if (!await store.signOut()) {
      if (!context.mounted) return;
      final force = await confirm(
        context,
        icon: Icons.cloud_off_rounded,
        title: 'Some saves have not synced',
        message:
            'A few recent changes have not reached your account yet, probably because you are offline. '
            'If you sign out now they are lost. Connect to the internet and try again to keep them.',
        confirmLabel: 'Sign out anyway',
        destructive: true,
      );
      if (force != true || !context.mounted) return;
      await store.signOut(force: true);
    }
    // Back to the root, which is now the sign-in screen.
    if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  Future<void> _delete(BuildContext context, AuthUser user) async {
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _DeleteDialog(email: user.email),
    );
    if (password == null || !context.mounted) return;
    try {
      await store.deleteAccount(password);
      if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } on AuthError catch (e) {
      if (context.mounted) _snack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: auth,
    builder: (context, _) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final user = auth.user;
      if (user == null) return const SizedBox.shrink();
      final muted = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.4);

      if (user.isGuest) {
        return _Card(
          icon: Icons.person_outline_rounded,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('No account yet', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                'Your saves are only on this device. Create a free account to see them on the web and '
                'your other devices, and to keep them if you lose this one. Everything here moves into the account.',
                style: muted,
              ),
              const SizedBox(height: 16),
              FilledButton(style: fullWidthButton, 
                onPressed: () =>
                    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SignUpScreen(auth: auth))),
                child: const Text('Create an account'),
              ),
              const SizedBox(height: 8),
              FilledButton.tonal(style: fullWidthButton, 
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => SignInScreen(auth: auth, fromSettings: true)),
                ),
                child: const Text('I have an account'),
              ),
            ],
          ),
        );
      }

      Widget row(IconData icon, String label, VoidCallback onTap, {Color? color, String? value}) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        leading: Icon(icon, color: color ?? scheme.onSurfaceVariant),
        title: Text(label, style: TextStyle(color: color)),
        trailing: value != null
            ? Text(value, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant))
            : Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
        onTap: onTap,
      );

      return _Card(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Row(
                children: [
                  Semantics(
                    button: true,
                    label: user.avatar == null ? 'Add a profile photo' : 'Change profile photo',
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => _photo(context, user),
                      child: Stack(
                        children: [
                          ExcludeSemantics(child: MyAvatar(store: store, size: 60)),
                          Positioned(
                            right: -2,
                            bottom: -2,
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                shape: BoxShape.circle,
                                border: Border.all(color: scheme.surfaceContainerLow, width: 2),
                              ),
                              child: Icon(Icons.photo_camera_rounded, size: 13, color: scheme.onPrimary),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user.name.isEmpty ? 'Your account' : user.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          user.email,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Icon(Icons.cloud_done_outlined, size: 18, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Your saves sync with the web app and your other devices.', style: muted)),
                ],
              ),
            ),
            if (!user.emailVerified)
              Container(
                margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(16)),
                child: Row(
                  children: [
                    Icon(Icons.mark_email_unread_outlined, size: 20, color: scheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Confirm your email with the link we sent, so you can reset your password if you forget it.',
                        style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                      ),
                    ),
                    TextButton(onPressed: () => _resendVerification(context), child: const Text('Resend')),
                  ],
                ),
              ),
            row(Icons.badge_outlined, 'Name', () => _editName(context, user), value: user.name),
            row(
              Icons.notes_rounded,
              'Bio',
              () => _editBio(context, user),
              value: user.bio.isEmpty ? 'Add' : (user.bio.length > 18 ? '${user.bio.substring(0, 18).trim()}…' : user.bio),
            ),
            if (!kIsWeb)
              row(
                Icons.qr_code_scanner_rounded,
                'Sign in on a computer',
                () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => QrScanScreen(store: store))),
              ),
            row(Icons.lock_outline_rounded, 'Change password', () => _changePassword(context)),
            row(Icons.logout_rounded, 'Sign out', () => _signOut(context)),
            row(Icons.delete_outline_rounded, 'Delete account', () => _delete(context, user), color: scheme.error),
          ],
        ),
      );
    },
  );
}

/// Asks for the password before deleting the account for good.
class _DeleteDialog extends StatefulWidget {
  const _DeleteDialog({required this.email});
  final String email;

  @override
  State<_DeleteDialog> createState() => _DeleteDialogState();
}

class _DeleteDialogState extends State<_DeleteDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _ok() {
    if (_password.text.isNotEmpty) Navigator.pop(context, _password.text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      icon: Icon(Icons.person_remove_outlined, color: scheme.error),
      title: const Text('Delete your account?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'This deletes ${widget.email} and every saved post and folder in it, on all your devices and the web. '
            'It cannot be undone.',
          ),
          const SizedBox(height: 16),
          PasswordField(controller: _password, hint: 'Your password', onSubmitted: _ok),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(
          onPressed: _ok,
          style: TextButton.styleFrom(foregroundColor: scheme.error),
          child: const Text('Delete account'),
        ),
      ],
    );
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.auth});
  final Auth auth;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    try {
      await widget.auth.changePassword(current: _current.text, next: _next.text);
      if (mounted) Navigator.pop(context, true);
    } on AuthError catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Change password'),
    content: Form(
      key: _formKey,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PasswordField(
              controller: _current,
              hint: 'Current password',
              textInputAction: TextInputAction.next,
              validator: (v) => (v ?? '').isEmpty ? 'Enter your current password' : null,
            ),
            const SizedBox(height: 12),
            PasswordField(
              controller: _next,
              hint: 'New password',
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.next,
              validator: Auth.validatePassword,
            ),
            const SizedBox(height: 12),
            PasswordField(
              controller: _confirm,
              hint: 'Repeat new password',
              autofillHints: const [AutofillHints.newPassword],
              validator: (v) => v == _next.text ? null : 'The two passwords do not match',
              onSubmitted: _save,
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(onPressed: _save, child: const Text('Change')),
    ],
  );
}

/// Where previews and folder suggestions come from. Lets one build of the app
/// be pointed at any deployment of the backend.
class _ServerSection extends StatefulWidget {
  const _ServerSection({required this.store});
  final Store store;

  @override
  State<_ServerSection> createState() => _ServerSectionState();
}

class _ServerSectionState extends State<_ServerSection> {
  late final _url = TextEditingController(text: widget.store.api.baseUrl);
  bool _busy = false;
  bool? _ok;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _ok = null;
    });
    final store = widget.store;
    store.api.baseUrl = _url.text;
    _url.text = store.api.baseUrl;
    await store.repo.setKv(backendUrlKey, _url.text);
    final ok = await store.api.ping();
    if (ok) await store.background();
    if (mounted) {
      setState(() {
        _busy = false;
        _ok = ok;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.4);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Server', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          'The AI (descriptions, folders, search) runs on your Swoopsy server. '
          'Saving still works without it, into the last used folder.',
          style: muted,
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _url,
          keyboardType: TextInputType.url,
          autocorrect: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _save(),
          decoration: const InputDecoration(hintText: 'https://your-server.example.com'),
        ),
        const SizedBox(height: 12),
        FilledButton.tonal(style: fullWidthButton, onPressed: _busy ? null : _save, child: Text(_busy ? 'Checking…' : 'Save and test')),
        if (_ok != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Row(
              children: [
                Icon(
                  _ok! ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                  size: 20,
                  color: _ok! ? const Color(0xFF30A46C) : scheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _ok!
                        ? 'Connected. New saves will get descriptions and suggestions.'
                        : 'No answer from this address. Check it and that the server is running.',
                    style: muted,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../data/store.dart';
import 'theme.dart';

/// The id in a Swoopsy sign-in code (https://swoopsy.space/qr#ID), if the text is one.
String? qrLoginId(String? text) {
  final m = RegExp(r'^https?://[^/]+/qr[#/]([A-Za-z0-9_-]{16,32})$').firstMatch((text ?? '').trim());
  return m?.group(1);
}

/// Opens the camera to scan the code on the website's sign-in page, then
/// asks before signing that browser in to your account.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, required this.store});
  final Store store;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final _camera = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _handling = false;
  String? _hint;

  @override
  void dispose() {
    unawaited(_camera.dispose());
    super.dispose();
  }

  Future<void> _found(BarcodeCapture capture) async {
    if (_handling) return;
    final raw = capture.barcodes.firstOrNull?.rawValue;
    final id = qrLoginId(raw);
    if (id == null) {
      if (raw != null && mounted) setState(() => _hint = 'That is not a Swoopsy sign-in code.');
      return;
    }
    _handling = true;
    await _camera.stop();
    final social = widget.store.social;
    try {
      final device = await social.qrScan(id);
      if (!mounted) return;
      final ok = await _confirm(device);
      if (!mounted) return;
      if (ok == true) {
        await social.qrApprove(id);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Signed in on $device')));
        Navigator.pop(context, true);
        return;
      }
      await social.qrCancel(id).catchError((_) {});
      if (mounted) Navigator.pop(context, false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _hint = e.toString());
      _handling = false;
      await _camera.start();
    }
  }

  Future<bool?> _confirm(String device) {
    final user = widget.store.auth.user;
    return showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isDismissible: false,
      builder: (context) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.computer_rounded, size: 40, color: scheme.primary),
                const SizedBox(height: 12),
                Text(
                  'Sign in on $device?',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  'That browser gets full access to ${user?.email ?? 'your account'}: your saves, chats and friends. '
                  'Only approve a code you are looking at on your own screen. Never approve one someone sent you.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
                ),
                const SizedBox(height: 20),
                FilledButton(style: fullWidthButton, onPressed: () => Navigator.pop(context, true), child: const Text('Approve')),
                const SizedBox(height: 8),
                TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Scan QR code'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _camera,
            onDetect: _found,
            errorBuilder: (context, error) => _Message(
              icon: Icons.no_photography_outlined,
              text: error.errorCode == MobileScannerErrorCode.permissionDenied
                  ? 'Swoopsy needs the camera to scan the code. Allow it in your phone\'s settings.'
                  : 'The camera could not start.',
            ),
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white, width: 3),
                  borderRadius: BorderRadius.circular(radiusLg),
                ),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 40,
            child: Column(
              children: [
                Text(
                  'On the computer, open swoopsy.space and choose “Sign in with your phone”. Point the camera at the code.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
                ),
                if (_hint != null) ...[
                  const SizedBox(height: 12),
                  Text(_hint!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFFB4AB))),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white70, size: 40),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
        ],
      ),
    ),
  );
}

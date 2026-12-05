import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import 'prism_ui.dart';

class QrLoginDialog extends ConsumerStatefulWidget {
  const QrLoginDialog({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  ConsumerState<QrLoginDialog> createState() => _QrLoginDialogState();
}

class _QrLoginDialogState extends ConsumerState<QrLoginDialog> {
  String _selectedMethod = '';
  ScanSession? _session;
  String _statusText = '正在获取登录二维码…';
  bool _loading = true;
  bool _disposed = false;
  int _loopGeneration = 0;

  @override
  void initState() {
    super.initState();
    final methods = widget.plugin.meta.loginMethods;
    _selectedMethod = methods.isNotEmpty ? methods.first.key : '';
    _startSession();
  }

  @override
  void dispose() {
    _disposed = true;
    _loopGeneration++;
    super.dispose();
  }

  Future<void> _startSession() async {
    final gen = ++_loopGeneration;
    setState(() {
      _loading = true;
      _statusText = '正在获取登录二维码…';
      _session = null;
    });
    try {
      final manager = ref.read(pluginManagerProvider);
      final session = await manager.getLoginSession(
        widget.plugin,
        method: _selectedMethod,
      );
      if (_disposed || gen != _loopGeneration) return;
      setState(() {
        _session = session;
        _loading = false;
        _statusText = session.hint ?? '请使用对应 App 扫描二维码登录';
      });
      unawaited(_pollLoop(session, gen));
    } catch (e) {
      if (_disposed || gen != _loopGeneration) return;
      setState(() {
        _loading = false;
        _statusText = '获取二维码失败：$e';
      });
    }
  }

  Future<void> _pollLoop(ScanSession initial, int gen) async {
    final manager = ref.read(pluginManagerProvider);
    var current = initial;
    final deadline = current.expiresInSec != null
        ? DateTime.now().add(Duration(seconds: current.expiresInSec!))
        : null;

    while (!_disposed && gen == _loopGeneration) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_disposed || gen != _loopGeneration) return;
      if (deadline != null && DateTime.now().isAfter(deadline)) {
        setState(() => _statusText = '二维码已过期，请点击刷新重试');
        return;
      }
      try {
        final status = await manager.pollLoginStatus(
          widget.plugin,
          current.session,
        );
        if (_disposed || gen != _loopGeneration) return;

        if (status.state == ScanPollState.confirmed) {
          if (status.variables != null && status.variables!.isNotEmpty) {
            ref
                .read(pluginsProvider.notifier)
                .updateUserVariables(widget.plugin.id, status.variables!);
          } else {
            ref.read(pluginsProvider.notifier).refreshAccountInfo(widget.plugin.id);
          }
          if (mounted) Navigator.of(context).pop(true);
          return;
        }

        if (status.state == ScanPollState.expired ||
            status.state == ScanPollState.failed) {
          setState(() => _statusText = status.message ?? '扫码失败或已过期，请刷新重试');
          return;
        }

        if (status.session != null ||
            status.qrText != null ||
            status.qrImageBase64 != null) {
          current = ScanSession(
            session: status.session ?? current.session,
            qrText: status.qrText ?? current.qrText,
            qrImageBase64: status.qrImageBase64 ?? current.qrImageBase64,
            expiresInSec: status.expiresInSec ?? current.expiresInSec,
            hint: current.hint,
          );
          setState(() => _session = current);
        }
        if (status.message != null && status.message!.trim().isNotEmpty) {
          setState(() => _statusText = status.message!);
        }
      } catch (e) {
        if (_disposed || gen != _loopGeneration) return;
        setState(() => _statusText = '轮询异常：$e');
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final methods = widget.plugin.meta.loginMethods;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: p.dialogBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${widget.plugin.platform} 扫码登录',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (methods.length > 1) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final m in methods)
                          PrismTagPill(
                            label: m.name,
                            selected: _selectedMethod == m.key,
                            onTap: () {
                              setState(() => _selectedMethod = m.key);
                              _startSession();
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  Container(
                    width: 220,
                    height: 220,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFFFF),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: _loading
                        ? CupertinoActivityIndicator(color: p.accent)
                        : _buildQrWidget(),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    _statusText,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      PrismButton(
                        label: '刷新二维码',
                        compact: true,
                        onPressed: _startSession,
                      ),
                      const SizedBox(width: 8),
                      PrismButton(
                        label: '关闭',
                        compact: true,
                        primary: true,
                        onPressed: () => Navigator.of(context).pop(false),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQrWidget() {
    final s = _session;
    if (s == null) {
      return const Icon(CupertinoIcons.qrcode, size: 72, color: Color(0xFF8E8E93));
    }
    if (s.qrText != null && s.qrText!.isNotEmpty) {
      return QrImageView(data: s.qrText!, size: 200);
    }
    if (s.qrImageBase64 != null && s.qrImageBase64!.isNotEmpty) {
      try {
        final bytes = Uint8List.fromList(base64Decode(s.qrImageBase64!));
        return Image.memory(bytes, width: 200, height: 200, fit: BoxFit.contain);
      } catch (_) {}
    }
    return const Text(
      '无可用二维码数据',
      style: TextStyle(color: Color(0x8A000000)),
    );
  }
}

Future<bool?> showQrLogin(BuildContext context, InstalledPlugin plugin) {
  return showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: const Color(0x66000000),
    pageBuilder: (_, __, ___) => QrLoginDialog(plugin: plugin),
  );
}

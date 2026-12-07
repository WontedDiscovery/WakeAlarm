import 'package:flutter/material.dart';

import 'cloud.dart';
import 'core.dart';
import 'liquid_glass.dart';
import 'themes.dart';

// 帳號：註冊、登入、切換帳號、登出、刪除帳號（規格書 6.1）
class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.store});
  final Store store;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  late final Cloud _cloud = Cloud(widget.store);
  final _email = TextEditingController();
  final _pw = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    _pw.dispose();
    super.dispose();
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _do(Future<String?> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final m = await job();
      if (m != null) _snack(m);
    } on CloudException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('發生錯誤：$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<bool> _confirm(String title, String body, String ok) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _register() => _do(() async {
        final linking = _cloud.hasSession && _cloud.email == null;
        await _cloud.register(_email.text, _pw.text);
        _pw.clear();
        return linking
            ? '已綁定 Email，並寄出驗證信，驗證後才能繼續使用好友功能'
            : '註冊成功，已寄出驗證信，驗證後才能使用好友功能';
      });

  Future<void> _signIn() async {
    if (_cloud.hasSession && _cloud.email == null) {
      final ok = await _confirm('改用其他帳號登入？', '你現在是匿名帳號，登入後會離開它，匿名帳號的好友資料就找不回來了。', '繼續登入');
      if (!ok) return;
    }
    await _do(() async {
      await _cloud.signIn(_email.text, _pw.text);
      _pw.clear();
      return '登入成功';
    });
  }

  Future<void> _forgot() => _do(() async {
        await _cloud.sendPasswordReset(_email.text);
        return '如果這個 Email 有註冊，會收到重設密碼的信（也看一下垃圾信件匣）';
      });

  Future<void> _signOut() async {
    if (!await _confirm('登出？', '鬧鐘不受影響。之後可以用 Email 和密碼登入，或從「切換帳號」回來。', '登出')) return;
    await _do(() async {
      await _cloud.signOut();
      return '已登出';
    });
  }

  Future<void> _delete() async {
    final needPw = _cloud.email != null;
    final ctrl = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('刪除帳號'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('會刪除暱稱、好友代碼、好友關係與加油紀錄，並從好友的名單中移除你，無法復原。手機上的鬧鐘不會被刪。'),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              obscureText: needPw,
              decoration: InputDecoration(labelText: needPw ? '輸入密碼確認' : '輸入「刪除」確認'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('刪除')),
        ],
      ),
    );
    if (v == null) return;
    if (!needPw && v.trim() != '刪除') {
      _snack('請輸入「刪除」');
      return;
    }
    await _do(() async {
      await _cloud.deleteAccount(password: needPw ? v : null);
      return '帳號已刪除';
    });
  }

  Widget _card(Widget child) => AdaptiveCard(
        color: cardColorOf(context),
        shape: cardShapeOf(context),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final signedIn = _cloud.hasSession;
    final mail = _cloud.email;
    final anonymous = signedIn && mail == null;
    final myUid = widget.store.prefs.getString('cloud_uid');
    final others = _cloud.savedAccounts.where((a) => a['uid'] != myUid).toList();

    return Scaffold(
      appBar: AppBar(
        backgroundColor: kLiquidGlass ? Colors.transparent : scheme.primary,
        foregroundColor: kLiquidGlass ? scheme.onSurface : scheme.onPrimary,
        surfaceTintColor: kLiquidGlass ? Colors.transparent : null,
        elevation: kLiquidGlass ? 0.0 : null,
        flexibleSpace: appBarHeader(context),
        title: const Text('帳號'),
      ),
      body: ThemedBackdrop(
        child: ListView(
          padding: EdgeInsets.only(bottom: 24 + pageBottomInset(context)),
          children: [
            _card(ListTile(
              leading: Icon(signedIn ? Icons.account_circle : Icons.account_circle_outlined),
              title: Text(!signedIn ? '尚未登入' : (mail ?? '匿名帳號')),
              subtitle: Text(anonymous ? '刪除 App 重裝會遺失，建議綁定 Email' : (signedIn ? '已登入' : '登入後才能使用好友功能')),
            )),
            _card(Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    anonymous
                        ? '綁定 Email（保留目前的好友與排行榜）'
                        : (signedIn ? '登入或註冊另一個帳號' : '登入或註冊'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: 'Email'),
                  ),
                  TextField(
                    controller: _pw,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: '密碼（至少 6 個字）'),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(onPressed: _busy ? null : _forgot, child: const Text('忘記密碼？')),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: _busy ? null : _register,
                          child: Text(anonymous ? '綁定 Email' : '註冊'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(onPressed: _busy ? null : _signIn, child: const Text('登入')),
                      ),
                    ],
                  ),
                ],
              ),
            )),
            if (!signedIn)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _do(() async {
                            await _cloud.signInAnonymously();
                            return '已用匿名帳號開始';
                          }),
                  child: const Text('先匿名使用（之後可綁定 Email）'),
                ),
              ),
            if (others.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 2),
                child: Text('切換帳號', style: Theme.of(context).textTheme.titleSmall),
              ),
              for (final a in others)
                _card(ListTile(
                  leading: const Icon(Icons.swap_horiz),
                  title: Text(a['email'] ?? ''),
                  onTap: _busy
                      ? null
                      : () => _do(() async {
                            await _cloud.switchTo(a);
                            return '已切換到 ${a['email']}';
                          }),
                )),
            ],
            if (signedIn) ...[
              const SizedBox(height: 8),
              _card(ListTile(
                leading: const Icon(Icons.logout),
                title: const Text('登出'),
                onTap: _busy ? null : _signOut,
              )),
              _card(ListTile(
                leading: Icon(Icons.delete_forever, color: scheme.error),
                title: Text('刪除帳號', style: TextStyle(color: scheme.error)),
                onTap: _busy ? null : _delete,
              )),
            ],
          ],
        ),
      ),
    );
  }
}

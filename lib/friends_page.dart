import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account_page.dart';
import 'chat_page.dart';
import 'cloud.dart';
import 'core.dart';
import 'liquid_glass.dart';
import 'share_card.dart' show doneTodayOf;
import 'themes.dart';

const _avatarEmojis = [
  '⏰', '😴', '🌅', '☀️', '💪', '🏃', '🧘', '☕',
  '🐱', '🐶', '🐰', '🐻', '🐼', '🐸', '🦊', '🐧',
  '🌱', '🔥', '⭐', '🌈', '🍀', '🎧', '📚', '🚀',
];
const _avatarColors = [
  Color(0xFFFFCDD2), Color(0xFFFFE0B2), Color(0xFFFFF59D), Color(0xFFC8E6C9),
  Color(0xFFB2EBF2), Color(0xFFBBDEFB), Color(0xFFD1C4E9), Color(0xFFF8BBD0),
];

Widget _avatarView(String emoji, int bg, {double radius = 20}) => CircleAvatar(
      radius: radius,
      backgroundColor: _avatarColors[bg.clamp(0, _avatarColors.length - 1)],
      child: Text(emoji, style: TextStyle(fontSize: radius)),
    );

// 排行榜上的一列（我自己 + 好友）
class _Row {
  const _Row({
    required this.uid,
    required this.nick,
    required this.streak,
    required this.todayOk,
    required this.isMe,
    required this.allowCheer,
    required this.avatar,
    required this.avatarBg,
  });
  final String uid;
  final String nick;
  final int? streak;
  final bool todayOk;
  final bool isMe;
  final bool allowCheer;
  final String avatar;
  final int avatarBg;
}

class FriendsPage extends StatefulWidget {
  const FriendsPage({super.key, required this.store});
  final Store store;

  @override
  State<FriendsPage> createState() => _FriendsPageState();
}

class _FriendsPageState extends State<FriendsPage> {
  late final Cloud _cloud = Cloud(widget.store);
  final _codeCtrl = TextEditingController();
  Timer? _timer;

  MyProfile? _me;
  List<Friend> _friends = [];
  int _cheers = 0;
  bool _loading = true;
  bool _needVerify = false; // Email 還沒驗證
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!Cloud.configured) {
      _loading = false;
      return;
    }
    _load();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!_cloud.hasSession) {
      // 還沒登入：不連網，畫面顯示登入入口
      if (mounted) {
        setState(() {
          _me = null;
          _friends = [];
          _loading = false;
          _error = null;
        });
      }
      return;
    }
    if (!silent && mounted) setState(() => _loading = true);
    try {
      if (!await _cloud.ensureVerified()) {
        if (mounted) {
          setState(() {
            _me = null;
            _friends = [];
            _needVerify = true;
            _loading = false;
            _error = null;
          });
        }
        return;
      }
      var me = await _cloud.loadMe();
      if (me == null) {
        if (!mounted) return;
        final nick = await _askNick('設定暱稱');
        if (nick == null) {
          if (mounted) setState(() {
            _loading = false;
            _error = '需要先設定暱稱才能使用好友功能';
          });
          return;
        }
        me = await _cloud.createProfile(nick);
      }
      await _cloud.syncProfile();
      final friends = await _cloud.loadFriends();
      final cheers = await _cloud.cheersToday();
      if (!mounted) return;
      setState(() {
        _me = me;
        _friends = friends;
        _cheers = cheers;
        _loading = false;
        _needVerify = false;
        _error = null;
      });
    } on CloudException catch (e) {
      _fail(e.message, silent);
    } catch (e) {
      _fail('發生錯誤：$e', silent);
    }
  }

  void _fail(String msg, bool silent) {
    if (!mounted) return;
    // 背景更新失敗時，已經有資料就不蓋掉畫面
    if (silent && _me != null) return;
    setState(() {
      _loading = false;
      _error = msg;
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  // 執行一個動作，成功顯示訊息、失敗顯示原因，最後重新整理
  Future<void> _run(Future<String?> Function() job) async {
    try {
      final msg = await job();
      if (msg != null) _snack(msg);
    } on CloudException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('發生錯誤：$e');
    }
    await _load(silent: true);
  }

  Future<String?> _askNick(String title, {String initial = ''}) {
    final ctrl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          maxLength: 12,
          autofocus: true,
          decoration: const InputDecoration(hintText: '好友會看到這個名字'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              final t = ctrl.text.trim();
              if (t.isNotEmpty) Navigator.pop(ctx, t);
            },
            child: const Text('確定'),
          ),
        ],
      ),
    );
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AccountPage(store: widget.store),
    ));
    if (!mounted) return;
    setState(() {
      _me = null;
      _friends = [];
      _cheers = 0;
      _error = null;
    });
    await _load();
  }

  Future<void> _sendRequest() async {
    final code = _codeCtrl.text;
    if (code.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    await _run(() async {
      final msg = await _cloud.sendRequest(code);
      _codeCtrl.clear();
      return msg;
    });
  }

  Future<void> _changeNick() async {
    final me = _me;
    if (me == null) return;
    final nick = await _askNick('修改暱稱', initial: me.nickname);
    if (nick == null) return;
    await _run(() async {
      await _cloud.setNickname(me, nick);
      return '暱稱已更新';
    });
  }

  Future<void> _pickAvatar() async {
    final me = _me;
    if (me == null) return;
    var emoji = me.avatar;
    var bg = me.avatarBg.clamp(0, _avatarColors.length - 1);
    final save = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _avatarView(emoji, bg, radius: 40),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final e in _avatarEmojis)
                      GestureDetector(
                        onTap: () => setSheet(() => emoji = e),
                        child: Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              width: 2,
                              color: e == emoji ? Theme.of(ctx).colorScheme.primary : Colors.transparent,
                            ),
                          ),
                          child: Text(e, style: const TextStyle(fontSize: 26)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  children: [
                    for (var i = 0; i < _avatarColors.length; i++)
                      GestureDetector(
                        onTap: () => setSheet(() => bg = i),
                        child: CircleAvatar(
                          radius: 16,
                          backgroundColor: _avatarColors[i],
                          child: i == bg ? const Icon(Icons.check, size: 18, color: Colors.black87) : null,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('儲存')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (save == true) {
      await _run(() async {
        await _cloud.setAvatar(me, emoji, bg);
        return '頭像已更新';
      });
    }
  }

  Future<void> _openSettings() async {
    final me = _me;
    if (me == null) return;
    var join = me.joinLeaderboard;
    var cheer = me.allowCheer;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.face),
                title: const Text('頭像'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickAvatar();
                },
              ),
              ListTile(
                leading: const Icon(Icons.badge_outlined),
                title: const Text('暱稱'),
                subtitle: Text(me.nickname),
                onTap: () {
                  Navigator.pop(ctx);
                  _changeNick();
                },
              ),
              ListTile(
                leading: const Icon(Icons.block),
                title: const Text('封鎖名單'),
                onTap: () {
                  Navigator.pop(ctx);
                  _openBlocks();
                },
              ),
              SwitchListTile(
                title: const Text('參與好友排行榜'),
                subtitle: const Text('關閉後，好友看不到你的連續天數'),
                value: join,
                onChanged: (v) {
                  setSheet(() => join = v);
                  _run(() async {
                    await _cloud.setPrivacy(me, join: join, cheer: cheer);
                    return null;
                  });
                },
              ),
              SwitchListTile(
                title: const Text('允許好友幫我加油'),
                value: cheer,
                onChanged: (v) {
                  setSheet(() => cheer = v);
                  _run(() async {
                    await _cloud.setPrivacy(me, join: join, cheer: cheer);
                    return null;
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openChat(String uid, String nick) async {
    final blocked = await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
      builder: (_) => ChatPage(store: widget.store, friendUid: uid, friendNick: nick),
    ));
    if (blocked == true) _snack('已封鎖 $nick');
    await _load(silent: true);
  }

  Future<void> _friendMenu(String uid, String nick) {
    return showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.person_remove_outlined),
              title: const Text('刪除好友'),
              onTap: () {
                Navigator.pop(ctx);
                _confirmRemove(Friend(uid: uid, status: 'friend', nick: nick));
              },
            ),
            ListTile(
              leading: const Icon(Icons.block),
              title: const Text('封鎖'),
              onTap: () {
                Navigator.pop(ctx);
                _confirmBlock(uid, nick);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmBlock(String uid, String nick) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('封鎖「$nick」？'),
        content: const Text('會把對方從好友移除、刪除聊天紀錄，對方也不能再送好友請求給你。可在好友設定的「封鎖名單」解除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('封鎖')),
        ],
      ),
    );
    if (ok == true) {
      await _run(() async {
        await _cloud.blockUser(uid, nick);
        return '已封鎖 $nick';
      });
    }
  }

  Future<void> _openBlocks() async {
    List<(String, String)> list;
    try {
      list = await _cloud.listBlocks();
    } on CloudException catch (e) {
      _snack(e.message);
      return;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: list.isEmpty
              ? const Padding(padding: EdgeInsets.all(24), child: Text('封鎖名單是空的'))
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final b in list)
                      ListTile(
                        leading: const Icon(Icons.block),
                        title: Text(b.$2),
                        trailing: TextButton(
                          onPressed: () async {
                            try {
                              await _cloud.unblock(b.$1);
                              setSheet(() => list = [for (final x in list) if (x.$1 != b.$1) x]);
                            } on CloudException catch (e) {
                              _snack(e.message);
                            }
                          },
                          child: const Text('解除封鎖'),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }

  Future<void> _confirmRemove(Friend f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('刪除好友「${f.nick}」？'),
        content: const Text('雙方都會從彼此的好友名單中移除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('刪除')),
        ],
      ),
    );
    if (ok == true) {
      await _run(() async {
        await _cloud.removeFriend(f.uid);
        return '已刪除';
      });
    }
  }

  // ── 畫面 ─────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kLiquidGlass ? Colors.transparent : scheme.primary,
        foregroundColor: kLiquidGlass ? scheme.onSurface : scheme.onPrimary,
        surfaceTintColor: kLiquidGlass ? Colors.transparent : null,
        elevation: kLiquidGlass ? 0.0 : null,
        flexibleSpace: appBarHeader(context),
        title: const Text('好友'),
        actions: [
          if (Cloud.configured)
            IconButton(tooltip: '帳號', icon: const Icon(Icons.account_circle_outlined), onPressed: _openAccount),
          if (_me != null)
            IconButton(tooltip: '好友設定', icon: const Icon(Icons.tune), onPressed: _openSettings),
        ],
      ),
      body: ThemedBackdrop(child: _body(context)),
    );
  }

  Widget _card(BuildContext context, Widget child) => AdaptiveCard(
        color: cardColorOf(context),
        shape: cardShapeOf(context),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: child,
      );

  Widget _header(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 2),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );

  Widget _body(BuildContext context) {
    if (!Cloud.configured) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '好友功能還沒設定。\n請照 SETUP_FRIENDS.md 建立 Firebase，並把金鑰填進 lib/cloud_config.dart。',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
      );
    }
    if (!_cloud.hasSession) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('登入後才能使用好友功能', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _openAccount, child: const Text('登入 / 註冊')),
              TextButton(
                onPressed: () => _run(() async {
                  await _cloud.signInAnonymously();
                  return null;
                }),
                child: const Text('先匿名使用'),
              ),
            ],
          ),
        ),
      );
    }
    if (_needVerify) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '請先驗證 Email\n\n我們寄了一封驗證信到\n${_cloud.email ?? ''}\n點信裡的連結後，回來按「我已驗證」。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: () => _load(), child: const Text('我已驗證')),
              TextButton(
                onPressed: () => _run(() async {
                  await _cloud.sendVerification();
                  return '已重新寄出驗證信（也看一下垃圾信件匣）';
                }),
                child: const Text('重新寄送驗證信'),
              ),
              TextButton(onPressed: _openAccount, child: const Text('登出或換帳號')),
            ],
          ),
        ),
      );
    }
    if (_loading && _me == null) return const Center(child: CircularProgressIndicator());
    final me = _me;
    if (me == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error ?? '無法載入', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重試')),
            ],
          ),
        ),
      );
    }

    final incoming = _friends.where((f) => f.status == 'incoming').toList();
    final outgoing = _friends.where((f) => f.status == 'outgoing').toList();
    final rows = <_Row>[
      _Row(
        uid: me.uid,
        nick: me.nickname,
        streak: widget.store.streak,
        todayOk: doneTodayOf(widget.store),
        isMe: true,
        allowCheer: false,
        avatar: me.avatar,
        avatarBg: me.avatarBg,
      ),
      for (final f in _friends.where((f) => f.status == 'friend'))
        _Row(
          uid: f.uid,
          nick: f.nick,
          streak: f.streak,
          todayOk: f.todayOk,
          isMe: false,
          allowCheer: f.allowCheer,
          avatar: f.avatar,
          avatarBg: f.avatarBg,
        ),
    ]..sort((a, b) => (b.streak ?? -1).compareTo(a.streak ?? -1));

    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      child: ListView(
        padding: EdgeInsets.only(bottom: 24 + pageBottomInset(context)),
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          _card(
            context,
            ListTile(
              leading: GestureDetector(
                onTap: _pickAvatar,
                child: _avatarView(me.avatar, me.avatarBg, radius: 24),
              ),
              title: const Text('我的好友代碼'),
              subtitle: Text(
                me.code,
                style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, letterSpacing: 4),
              ),
              trailing: IconButton(
                tooltip: '複製',
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: me.code));
                  _snack('已複製好友代碼');
                },
              ),
            ),
          ),
          _card(
            context,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _codeCtrl,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 6,
                      decoration: const InputDecoration(labelText: '輸入對方的好友代碼', counterText: ''),
                      onSubmitted: (_) => _sendRequest(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _sendRequest, child: const Text('送出請求')),
                ],
              ),
            ),
          ),
          if (_cheers > 0)
            _card(
              context,
              ListTile(
                leading: const Text('❤️', style: TextStyle(fontSize: 24)),
                title: Text('今天有 $_cheers 位好友幫你加油'),
              ),
            ),
          if (incoming.isNotEmpty) ...[
            _header('好友請求'),
            for (final f in incoming)
              _card(
                context,
                ListTile(
                  title: Text(f.nick),
                  subtitle: const Text('想加你為好友'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '封鎖',
                        icon: const Icon(Icons.block),
                        onPressed: () => _confirmBlock(f.uid, f.nick),
                      ),
                      IconButton(
                        tooltip: '拒絕',
                        icon: const Icon(Icons.close),
                        onPressed: () => _run(() async {
                          await _cloud.removeFriend(f.uid);
                          return '已拒絕';
                        }),
                      ),
                      IconButton(
                        tooltip: '接受',
                        icon: const Icon(Icons.check),
                        onPressed: () => _run(() async {
                          await _cloud.acceptRequest(f.uid);
                          return '你們成為好友了';
                        }),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          if (outgoing.isNotEmpty) ...[
            _header('已送出的請求'),
            for (final f in outgoing)
              _card(
                context,
                ListTile(
                  title: Text(f.nick),
                  subtitle: const Text('等待對方接受'),
                  trailing: TextButton(
                    onPressed: () => _run(() async {
                      await _cloud.removeFriend(f.uid);
                      return '已取消請求';
                    }),
                    child: const Text('取消'),
                  ),
                ),
              ),
          ],
          _header('排行榜（連續天數）'),
          for (var i = 0; i < rows.length; i++) _rankTile(context, i + 1, rows[i]),
          if (rows.length == 1)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text('還沒有好友。把你的代碼傳給朋友，或輸入朋友的代碼。'),
            ),
        ],
      ),
    );
  }

  Widget _rankTile(BuildContext context, int rank, _Row r) {
    final cheered = _cloud.cheeredToday(r.uid);
    final streakText = r.streak == null ? '未公開' : '${r.streak} 天';
    return _card(
      context,
      ListTile(
        leading: _avatarView(r.avatar, r.avatarBg),
        title: Text('${rank <= 3 ? ['🥇', '🥈', '🥉'][rank - 1] : '$rank.'} ${r.isMe ? '${r.nick}（我）' : r.nick}'),
        subtitle: Text(r.streak == null ? '' : (r.todayOk ? '今天已完成 ✅' : '今天還沒完成')),
        onLongPress: r.isMe ? null : () => _friendMenu(r.uid, r.nick),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(streakText, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            if (!r.isMe)
              IconButton(
                tooltip: '聊天',
                icon: const Icon(Icons.chat_bubble_outline),
                onPressed: () => _openChat(r.uid, r.nick),
              ),
            if (!r.isMe)
              IconButton(
                tooltip: r.allowCheer ? '加油' : '對方沒有開放加油',
                icon: Icon(cheered ? Icons.favorite : Icons.favorite_border),
                color: Colors.redAccent,
                onPressed: (!r.allowCheer || cheered)
                    ? null
                    : () => _run(() async {
                          await _cloud.sendCheer(r.uid);
                          return '已幫 ${r.nick} 加油 ❤️';
                        }),
              ),
          ],
        ),
      ),
    );
  }
}

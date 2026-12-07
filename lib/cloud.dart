import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'cloud_config.dart';
import 'core.dart';
import 'share_card.dart' show doneTodayOf;

// 好友功能的雲端部分。
// 不用 Firebase 原生套件（不增加 iOS 建置負擔、不需要 GoogleService-Info.plist），
// 直接用 REST：匿名登入（Identity Toolkit）+ Firestore REST。
// 只用 dart:io，不需要新增任何套件。

class CloudException implements Exception {
  CloudException(this.message);
  final String message;
  @override
  String toString() => message;
}

class MyProfile {
  const MyProfile({
    required this.uid,
    required this.nickname,
    required this.code,
    required this.joinLeaderboard,
    required this.allowCheer,
    this.avatar = '⏰',
    this.avatarBg = 0,
  });
  final String uid;
  final String nickname;
  final String code;
  final bool joinLeaderboard;
  final bool allowCheer;
  final String avatar; // 一個 emoji
  final int avatarBg; // 底色編號（對照 friends_page.dart 的色盤）
}

// status：friend 已是好友｜incoming 對方送來的請求｜outgoing 我送出的請求
class Friend {
  const Friend({
    required this.uid,
    required this.status,
    required this.nick,
    this.streak,
    this.todayOk = false,
    this.allowCheer = true,
    this.avatar = '⏰',
    this.avatarBg = 0,
  });
  final String uid;
  final String status;
  final String nick;
  final int? streak; // null = 對方沒有公開（或讀不到）
  final bool todayOk;
  final bool allowCheer;
  final String avatar;
  final int avatarBg;
}

class ChatMsg {
  const ChatMsg({required this.id, required this.from, required this.text, required this.ts});
  final String id;
  final String from;
  final String text;
  final int ts; // 毫秒
}

const _codeChars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // 去掉容易看錯的 I O 0 1

class Cloud {
  Cloud(this.store);
  final Store store;

  static bool get configured => kFirebaseApiKey.isNotEmpty && kFirebaseProjectId.isNotEmpty;

  // 背景同步用：失敗就算了，不打擾使用者
  static Future<void> trySync(Store store) async {
    try {
      await Cloud(store).syncProfile();
    } catch (_) {}
  }

  String get _base =>
      'https://firestore.googleapis.com/v1/projects/$kFirebaseProjectId/databases/(default)/documents';

  // ── 網路 ─────────────────────────────────────────
  Future<(int, dynamic)> _http(String method, String url,
      {Object? json, String? form, String? token}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.openUrl(method, Uri.parse(url));
      if (token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      if (json != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(json)));
      } else if (form != null) {
        req.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
        req.add(utf8.encode(form));
      }
      final res = await req.close().timeout(const Duration(seconds: 15));
      final text = await res.transform(utf8.decoder).join();
      dynamic data;
      if (text.isNotEmpty) {
        try {
          data = jsonDecode(text);
        } catch (_) {}
      }
      return (res.statusCode, data);
    } on SocketException {
      throw CloudException('連不上網路');
    } on TimeoutException {
      throw CloudException('連線逾時，請稍後再試');
    } on HandshakeException {
      throw CloudException('安全連線失敗');
    } finally {
      client.close();
    }
  }

  String _msgOf(dynamic body) {
    final e = body is Map ? body['error'] : null;
    if (e is Map) return '${e['message'] ?? ''}';
    return '';
  }

  CloudException _err(int code, dynamic body) {
    final msg = _msgOf(body);
    if (code == 403) return CloudException('沒有權限：Firestore 還沒建立，或安全規則沒貼好（$msg）');
    if (code == 401) return CloudException('登入失效，請再試一次');
    return CloudException('伺服器錯誤 $code $msg');
  }

  // ── 登入 / 帳號 ──────────────────────────────────
  bool get hasSession => store.prefs.getString('cloud_refresh') != null;

  // null = 匿名帳號
  String? get email => store.prefs.getString('cloud_email');

  // 這支手機登入過的 Email 帳號（用來「切換帳號」，不存密碼，只存登入憑證）
  List<Map<String, String>> get savedAccounts {
    final raw = store.prefs.getString('cloud_accounts');
    if (raw == null) return [];
    try {
      return [
        for (final e in jsonDecode(raw) as List)
          {for (final k in (e as Map).entries) '${k.key}': '${k.value}'},
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveAccounts(List<Map<String, String>> list) =>
      store.prefs.setString('cloud_accounts', jsonEncode(list));

  Future<void> _remember(String email, String uid, String refresh) async {
    final list = savedAccounts.where((a) => a['uid'] != uid).toList()
      ..add({'email': email, 'uid': uid, 'refresh': refresh});
    await _saveAccounts(list);
  }

  Future<void> _forget(String uid) =>
      _saveAccounts(savedAccounts.where((a) => a['uid'] != uid).toList());

  String _authMsg(int c, dynamic b) {
    final m = _msgOf(b);
    if (m.contains('OPERATION_NOT_ALLOWED')) {
      return '請先到 Firebase 的 Authentication 開啟這個登入方式（匿名、電子郵件/密碼）';
    }
    if (m.contains('EMAIL_EXISTS')) return '這個 Email 已經註冊過了，請改用登入';
    if (m.contains('INVALID_LOGIN_CREDENTIALS') ||
        m.contains('INVALID_PASSWORD') ||
        m.contains('EMAIL_NOT_FOUND')) {
      return 'Email 或密碼不正確';
    }
    if (m.contains('WEAK_PASSWORD')) return '密碼太短，至少 6 個字';
    if (m.contains('INVALID_EMAIL')) return 'Email 格式不正確';
    if (m.contains('TOO_MANY_ATTEMPTS')) return '嘗試次數太多，請稍後再試';
    if (m.contains('CREDENTIAL_TOO_OLD')) return '登入太久了，請登出重新登入後再試';
    if (m.contains('API key')) return 'API 金鑰不正確，請檢查 cloud_config.dart';
    return '登入失敗 $c $m';
  }

  Future<Map> _auth(String endpoint, Map<String, Object?> body) async {
    final (c, b) = await _http(
      'POST',
      'https://identitytoolkit.googleapis.com/v1/accounts:$endpoint?key=$kFirebaseApiKey',
      json: body,
    );
    if (c != 200 || b is! Map) throw CloudException(_authMsg(c, b));
    return b;
  }

  Future<String> _token() async {
    final p = store.prefs;
    final exp = p.getInt('cloud_exp') ?? 0;
    final cached = p.getString('cloud_id');
    if (cached != null && DateTime.now().millisecondsSinceEpoch < exp - 60000) return cached;

    final refresh = p.getString('cloud_refresh');
    if (refresh == null) throw CloudException('尚未登入');
    final (rc, rb) = await _http(
      'POST',
      'https://securetoken.googleapis.com/v1/token?key=$kFirebaseApiKey',
      form: 'grant_type=refresh_token&refresh_token=${Uri.encodeQueryComponent(refresh)}',
    );
    if (rc != 200 || rb is! Map) throw CloudException('登入失效（${_msgOf(rb)}），請重新登入');
    await _saveSession('${rb['id_token']}', '${rb['refresh_token']}', '${rb['user_id']}', rb['expires_in'],
        email: p.getString('cloud_email'));
    return '${rb['id_token']}';
  }

  Future<void> _saveSession(String id, String refresh, String uid, dynamic expiresIn,
      {required String? email}) async {
    final p = store.prefs;
    final secs = int.tryParse('$expiresIn') ?? 3600;
    await p.setString('cloud_id', id);
    await p.setString('cloud_refresh', refresh);
    await p.setString('cloud_uid', uid);
    await p.setInt('cloud_exp', DateTime.now().millisecondsSinceEpoch + secs * 1000);
    if (email == null) {
      await p.remove('cloud_email');
    } else {
      await p.setString('cloud_email', email);
      await _remember(email, uid, refresh);
    }
  }

  // 換了帳號：清掉上一個帳號的暱稱與隱私快取
  Future<void> _resetAccountState() async {
    final p = store.prefs;
    await p.remove('cloud_ready');
    await p.remove('cloud_nick');
    await p.remove('cloud_join');
  }

  Future<void> signInAnonymously() async {
    final b = await _auth('signUp', {'returnSecureToken': true});
    await _saveSession('${b['idToken']}', '${b['refreshToken']}', '${b['localId']}', b['expiresIn'], email: null);
    await _resetAccountState();
  }

  // 註冊。目前是匿名帳號的話，是「綁定 Email」：uid 不變，好友與排行榜都保留
  Future<void> register(String mail, String password) async {
    final e = mail.trim();
    if (hasSession && email == null) {
      final t = await _token();
      final u = await _auth('update', {'idToken': t, 'email': e, 'password': password, 'returnSecureToken': true});
      await _saveSession('${u['idToken']}', '${u['refreshToken']}',
          '${u['localId'] ?? store.prefs.getString('cloud_uid')}', u['expiresIn'],
          email: e);
      await store.prefs.remove('cloud_verified_uid');
      await _trySendVerification();
      return;
    }
    final b = await _auth('signUp', {'email': e, 'password': password, 'returnSecureToken': true});
    await _saveSession('${b['idToken']}', '${b['refreshToken']}', '${b['localId']}', b['expiresIn'], email: e);
    await _resetAccountState();
    await _trySendVerification();
  }

  Future<void> _trySendVerification() async {
    try {
      await sendVerification();
    } catch (_) {} // 寄信失敗不擋註冊，之後可在好友頁按「重新寄送」
  }

  Future<void> signIn(String mail, String password) async {
    final e = mail.trim();
    final b = await _auth('signInWithPassword', {'email': e, 'password': password, 'returnSecureToken': true});
    await _saveSession('${b['idToken']}', '${b['refreshToken']}', '${b['localId']}', b['expiresIn'], email: e);
    await _resetAccountState();
  }

  // ── Email 驗證 ───────────────────────────────────
  // 伺服器上這個帳號的 Email 驗證了沒（匿名帳號沒有 Email，視為不需要）
  Future<bool> isVerified() async {
    if (email == null) return true;
    final t = await _token();
    final b = await _auth('lookup', {'idToken': t});
    final users = b['users'];
    if (users is List && users.isNotEmpty && users.first is Map) {
      return (users.first as Map)['emailVerified'] == true;
    }
    return false;
  }

  // 好友功能的門檻：Email 帳號必須已驗證。驗證通過後換一張新的登入憑證
  // （Firestore 規則看的是憑證裡的 email_verified，舊憑證要換掉才會是 true）
  Future<bool> ensureVerified() async {
    if (email == null) return true;
    final p = store.prefs;
    final uid = p.getString('cloud_uid');
    if (uid != null && p.getString('cloud_verified_uid') == uid) return true;
    if (!await isVerified()) return false;
    await p.remove('cloud_id');
    await p.remove('cloud_exp');
    await _token();
    await p.setString('cloud_verified_uid', uid ?? '');
    return true;
  }

  Future<void> sendVerification() async {
    final t = await _token();
    await _auth('sendOobCode', {'requestType': 'VERIFY_EMAIL', 'idToken': t});
  }

  // 忘記密碼：Firebase 寄出重設連結。Email 不存在時也回報成功，避免被拿來探測誰有註冊
  Future<void> sendPasswordReset(String mail) async {
    final e = mail.trim();
    if (e.isEmpty) throw CloudException('請先在上面輸入 Email');
    final (c, b) = await _http(
      'POST',
      'https://identitytoolkit.googleapis.com/v1/accounts:sendOobCode?key=$kFirebaseApiKey',
      json: {'requestType': 'PASSWORD_RESET', 'email': e},
    );
    if (c == 200 || _msgOf(b).contains('EMAIL_NOT_FOUND')) return;
    throw CloudException(_authMsg(c, b));
  }

  // 登出：只清掉登入狀態，手機上的鬧鐘不受影響；曾登入的帳號仍可從「切換帳號」回去
  Future<void> signOut() async {
    final p = store.prefs;
    for (final k in ['cloud_id', 'cloud_refresh', 'cloud_uid', 'cloud_exp', 'cloud_email']) {
      await p.remove(k);
    }
    await _resetAccountState();
  }

  Future<void> switchTo(Map<String, String> acct) async {
    final p = store.prefs;
    await p.setString('cloud_refresh', acct['refresh'] ?? '');
    await p.setString('cloud_uid', acct['uid'] ?? '');
    await p.setString('cloud_email', acct['email'] ?? '');
    await p.remove('cloud_id');
    await p.remove('cloud_exp');
    await _resetAccountState();
    try {
      await _token();
    } catch (e) {
      await _forget(acct['uid'] ?? '');
      await signOut();
      throw CloudException('這個帳號的登入已失效，請用 Email 和密碼重新登入');
    }
  }

  // 刪除帳號：先刪雲端資料（好友關係、加油、好友代碼、個人檔案），再刪登入帳號
  // Email 帳號需要輸入密碼（順便重新驗證）；本機的鬧鐘不會被刪
  Future<void> deleteAccount({String? password}) async {
    final mail = email;
    if (mail != null) {
      if (password == null || password.isEmpty) throw CloudException('請輸入密碼');
      await signIn(mail, password);
    }
    final uid = await _uid();
    // 還沒驗證 Email 的帳號不可能有雲端資料（規則擋住），直接刪登入帳號就好
    if (await isVerified()) {
      final me = await _getDoc('users/$uid');
      for (final r in await _list('users/$uid/friends')) {
        await removeFriend(r.$1);
      }
      for (final r in await _list('users/$uid/cheers')) {
        await _delete('users/$uid/cheers/${r.$1}');
      }
      final code = me?['friendCode'];
      if (code is String && code.isNotEmpty) {
        try {
          await _delete('friendCodes/$code');
        } catch (_) {}
      }
      for (final r in await _list('users/$uid/blocks')) {
        await _delete('users/$uid/blocks/${r.$1}');
      }
      if (me != null) await _delete('users/$uid');
    }
    final t = await _token();
    final (c, b) = await _http(
      'POST',
      'https://identitytoolkit.googleapis.com/v1/accounts:delete?key=$kFirebaseApiKey',
      json: {'idToken': t},
    );
    if (c != 200) {
      if (_msgOf(b).contains('CREDENTIAL_TOO_OLD')) {
        throw CloudException('雲端資料已刪除，但登入帳號還在：請登出、重新登入後再刪除一次');
      }
      throw CloudException(_authMsg(c, b));
    }
    await _forget(uid);
    await signOut();
  }

  Future<String> _uid() async {
    await _token();
    return store.prefs.getString('cloud_uid')!;
  }

  // ── Firestore 基本操作 ───────────────────────────
  Map<String, Object?> _val(Object? v) {
    if (v == null) return {'nullValue': null};
    if (v is bool) return {'booleanValue': v};
    if (v is int) return {'integerValue': '$v'};
    return {'stringValue': '$v'};
  }

  Map<String, Object?> _enc(Map<String, Object?> m) => {
        'fields': {for (final e in m.entries) e.key: _val(e.value)},
      };

  Map<String, Object?> _dec(Map doc) {
    final out = <String, Object?>{};
    final f = doc['fields'];
    if (f is Map) {
      f.forEach((k, v) {
        if (v is! Map) return;
        if (v.containsKey('stringValue')) {
          out['$k'] = v['stringValue'];
        } else if (v.containsKey('integerValue')) {
          out['$k'] = int.tryParse('${v['integerValue']}');
        } else if (v.containsKey('booleanValue')) {
          out['$k'] = v['booleanValue'];
        } else {
          out['$k'] = null;
        }
      });
    }
    return out;
  }

  Future<(int, dynamic)> _fs(String method, String path,
      {Map<String, Object?>? data, List<String>? mask, bool mustNotExist = false, String? extra}) async {
    final token = await _token();
    final params = <String>[
      if (mask != null) for (final f in mask) 'updateMask.fieldPaths=${Uri.encodeQueryComponent(f)}',
      if (mustNotExist) 'currentDocument.exists=false',
      if (extra != null) extra,
    ];
    final url = '$_base/$path${params.isEmpty ? '' : '?${params.join('&')}'}';
    return _http(method, url, json: data == null ? null : _enc(data), token: token);
  }

  Future<Map<String, Object?>?> _getDoc(String path) async {
    final (c, b) = await _fs('GET', path);
    if (c == 404) return null;
    if (c != 200 || b is! Map) throw _err(c, b);
    return _dec(b);
  }

  Future<void> _put(String path, Map<String, Object?> data, {List<String>? mask}) async {
    final (c, b) = await _fs('PATCH', path, data: data, mask: mask);
    if (c != 200) throw _err(c, b);
  }

  // 只在文件還不存在時建立；已存在（或規則不允許改）回傳 false
  Future<bool> _create(String path, Map<String, Object?> data) async {
    final (c, b) = await _fs('PATCH', path, data: data, mustNotExist: true);
    if (c == 200) return true;
    if (c == 409 || c == 403 || (c == 400 && _msgOf(b).toLowerCase().contains('exist'))) return false;
    throw _err(c, b);
  }

  Future<void> _delete(String path) async {
    final (c, b) = await _fs('DELETE', path);
    if (c != 200) throw _err(c, b);
  }

  Future<List<(String, Map<String, Object?>)>> _list(String path, {String extra = 'pageSize=300'}) async {
    final (c, b) = await _fs('GET', path, extra: extra);
    if (c != 200 || b is! Map) throw _err(c, b);
    final docs = b['documents'];
    if (docs is! List) return [];
    return [
      for (final d in docs)
        if (d is Map) ('${d['name']}'.split('/').last, _dec(d)),
    ];
  }

  // ── 我的檔案 ─────────────────────────────────────
  Future<MyProfile?> loadMe() async {
    final uid = await _uid();
    final d = await _getDoc('users/$uid');
    if (d == null) return null;
    final p = store.prefs;
    await p.setBool('cloud_ready', true);
    await p.setString('cloud_nick', '${d['nickname'] ?? ''}');
    await p.setBool('cloud_join', d['joinLeaderboard'] != false);
    return MyProfile(
      uid: uid,
      nickname: '${d['nickname'] ?? ''}',
      code: '${d['friendCode'] ?? ''}',
      joinLeaderboard: d['joinLeaderboard'] != false,
      allowCheer: d['allowCheer'] != false,
      avatar: _avatarOf(d['avatar']),
      avatarBg: d['avatarBg'] is int ? d['avatarBg'] as int : 0,
    );
  }

  // 頭像只接受很短的字串（一個 emoji），別人亂寫太長的內容就改回預設
  String _avatarOf(Object? v) => v is String && v.isNotEmpty && v.length <= 8 ? v : '⏰';

  Future<void> setAvatar(MyProfile me, String emoji, int bg) =>
      _put('users/${me.uid}', {'avatar': emoji, 'avatarBg': bg}, mask: ['avatar', 'avatarBg']);

  String _randomCode() {
    final r = Random.secure();
    return String.fromCharCodes([for (var i = 0; i < 6; i++) _codeChars.codeUnitAt(r.nextInt(_codeChars.length))]);
  }

  Future<MyProfile> createProfile(String nickname) async {
    final uid = await _uid();
    var code = '';
    var ok = false;
    for (var i = 0; i < 5 && !ok; i++) {
      code = _randomCode();
      ok = await _create('friendCodes/$code', {'uid': uid, 'nick': nickname});
    }
    if (!ok) throw CloudException('產生好友代碼失敗，請再試一次');
    await _put('users/$uid', {
      'nickname': nickname,
      'friendCode': code,
      'joinLeaderboard': true,
      'allowCheer': true,
      'streak': store.streak,
      'todayDate': dayKey(DateTime.now()),
      'todayOk': doneTodayOf(store),
    });
    final p = store.prefs;
    await p.setBool('cloud_ready', true);
    await p.setString('cloud_nick', nickname);
    await p.setBool('cloud_join', true);
    return MyProfile(uid: uid, nickname: nickname, code: code, joinLeaderboard: true, allowCheer: true);
  }

  // 把連續天數與今天的結果同步上去（關閉排行榜時改寫成空值，好友就讀不到）
  Future<void> syncProfile() async {
    if (!configured) return;
    final p = store.prefs;
    final uid = p.getString('cloud_uid');
    if (uid == null || !(p.getBool('cloud_ready') ?? false)) return;
    final join = p.getBool('cloud_join') ?? true;
    await _put(
      'users/$uid',
      {
        'streak': join ? store.streak : null,
        'todayDate': join ? dayKey(DateTime.now()) : null,
        'todayOk': join ? doneTodayOf(store) : null,
      },
      mask: ['streak', 'todayDate', 'todayOk'],
    );
  }

  Future<void> setNickname(MyProfile me, String nick) async {
    await _put('users/${me.uid}', {'nickname': nick}, mask: ['nickname']);
    try {
      await _put('friendCodes/${me.code}', {'uid': me.uid, 'nick': nick});
    } catch (_) {}
    await store.prefs.setString('cloud_nick', nick);
  }

  Future<void> setPrivacy(MyProfile me, {required bool join, required bool cheer}) async {
    await _put('users/${me.uid}', {'joinLeaderboard': join, 'allowCheer': cheer},
        mask: ['joinLeaderboard', 'allowCheer']);
    await store.prefs.setBool('cloud_join', join);
    await syncProfile();
  }

  // ── 好友 ─────────────────────────────────────────
  Future<List<Friend>> loadFriends() async {
    final uid = await _uid();
    final rows = await _list('users/$uid/friends');
    final today = dayKey(DateTime.now());
    return Future.wait(rows.map((r) async {
      final fid = r.$1;
      final status = '${r.$2['status'] ?? ''}';
      final nick = '${r.$2['nick'] ?? '好友'}';
      if (status != 'friend') return Friend(uid: fid, status: status, nick: nick);
      try {
        final d = await _getDoc('users/$fid');
        if (d == null) return Friend(uid: fid, status: status, nick: nick);
        return Friend(
          uid: fid,
          status: status,
          nick: d['nickname'] is String ? d['nickname'] as String : nick,
          streak: d['streak'] is int ? d['streak'] as int : null,
          todayOk: d['todayDate'] == today && d['todayOk'] == true,
          allowCheer: d['allowCheer'] != false,
          avatar: _avatarOf(d['avatar']),
          avatarBg: d['avatarBg'] is int ? d['avatarBg'] as int : 0,
        );
      } on CloudException {
        return Friend(uid: fid, status: status, nick: nick);
      }
    }));
  }

  // 回傳要顯示給使用者的訊息
  Future<String> sendRequest(String rawCode) async {
    final code = rawCode.trim().toUpperCase();
    if (code.length != 6) throw CloudException('好友代碼是 6 個字母或數字');
    final uid = await _uid();
    final target = await _getDoc('friendCodes/$code');
    if (target == null) throw CloudException('找不到這個好友代碼');
    final tid = '${target['uid']}';
    if (tid == uid) throw CloudException('這是你自己的代碼');
    if (await _getDoc('users/$uid/blocks/$tid') != null) {
      throw CloudException('你已封鎖這個人，請先到好友設定的「封鎖名單」解除封鎖');
    }
    final mine = await _getDoc('users/$uid/friends/$tid');
    final status = mine?['status'];
    if (status == 'friend') throw CloudException('你們已經是好友了');
    if (status == 'outgoing') throw CloudException('已經送出過請求，等對方接受');
    if (status == 'incoming') {
      await acceptRequest(tid);
      return '對方先送了請求，你們已經成為好友';
    }
    final myNick = store.prefs.getString('cloud_nick') ?? '好友';
    try {
      await _put('users/$tid/friends/$uid', {'status': 'incoming', 'nick': myNick});
    } on CloudException catch (e) {
      // 對方封鎖了你時規則會擋下，這裡不透露原因
      if (e.message.startsWith('沒有權限')) throw CloudException('無法送出請求，請確認代碼或稍後再試');
      rethrow;
    }
    await _put('users/$uid/friends/$tid', {'status': 'outgoing', 'nick': '${target['nick'] ?? '好友'}'});
    return '已送出請求給「${target['nick'] ?? '對方'}」，等對方接受';
  }

  Future<void> acceptRequest(String fid) async {
    final uid = await _uid();
    await _put('users/$fid/friends/$uid', {'status': 'friend'}, mask: ['status']); // 先改對方那邊
    await _put('users/$uid/friends/$fid', {'status': 'friend'}, mask: ['status']);
  }

  // 拒絕、取消請求、刪除好友都是這個：兩邊的紀錄一起刪
  Future<void> removeFriend(String fid) async {
    final uid = await _uid();
    try {
      await _deleteChat(fid); // 聊天紀錄一起刪（還沒有聊天的話什麼都不會發生）
    } catch (_) {}
    await _delete('users/$uid/friends/$fid');
    try {
      await _delete('users/$fid/friends/$uid');
    } catch (_) {}
  }

  // ── 加油 ─────────────────────────────────────────
  bool cheeredToday(String toUid) {
    final today = dayKey(DateTime.now());
    return (store.prefs.getStringList('cloud_cheered') ?? []).contains('$today|$toUid');
  }

  Future<void> sendCheer(String toUid) async {
    final uid = await _uid();
    final today = dayKey(DateTime.now());
    final nick = store.prefs.getString('cloud_nick') ?? '好友';
    final ok = await _create('users/$toUid/cheers/${today}_$uid', {'from': uid, 'nick': nick, 'date': today});
    if (!ok) throw CloudException('今天已經幫他加油過了，或對方關閉了加油');
    final list = [
      for (final s in store.prefs.getStringList('cloud_cheered') ?? <String>[])
        if (s.startsWith('$today|')) s,
      '$today|$toUid',
    ];
    await store.prefs.setStringList('cloud_cheered', list);
  }

  Future<int> cheersToday() async {
    final uid = await _uid();
    final today = dayKey(DateTime.now());
    final rows = await _list('users/$uid/cheers');
    return rows.where((r) => r.$2['date'] == today).length;
  }

  // ── 聊天（一對一純文字）────────────────────────────
  String get myUid => store.prefs.getString('cloud_uid') ?? '';

  String _chatId(String a, String b) => ([a, b]..sort()).join('_');

  // 最新的 60 則，新的在前面
  Future<List<ChatMsg>> loadMessages(String friendUid) async {
    final uid = await _uid();
    final rows = await _list(
      'chats/${_chatId(uid, friendUid)}/messages',
      extra: 'pageSize=60&orderBy=ts%20desc',
    );
    return [
      for (final r in rows)
        ChatMsg(
          id: r.$1,
          from: '${r.$2['from'] ?? ''}',
          text: '${r.$2['text'] ?? ''}',
          ts: r.$2['ts'] is int ? r.$2['ts'] as int : 0,
        ),
    ];
  }

  Future<void> sendMessage(String friendUid, String text) async {
    final uid = await _uid();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final id = '${ts.toString().padLeft(13, '0')}_$uid'; // 依時間排序
    try {
      await _put('chats/${_chatId(uid, friendUid)}/messages/$id', {'from': uid, 'text': text, 'ts': ts});
    } on CloudException catch (e) {
      if (e.message.startsWith('沒有權限')) throw CloudException('傳送失敗：你們可能已經不是好友了');
      rethrow;
    }
  }

  Future<void> _deleteChat(String friendUid) async {
    final uid = await _uid();
    final base = 'chats/${_chatId(uid, friendUid)}/messages';
    for (final r in await _list(base)) {
      await _delete('$base/${r.$1}');
    }
  }

  // ── 封鎖 ─────────────────────────────────────────
  // 封鎖 = 移除好友 + 刪聊天 + 記入封鎖名單；對方之後送不出好友請求（規則擋下）
  Future<void> blockUser(String fid, String nick) async {
    final uid = await _uid();
    await removeFriend(fid);
    await _put('users/$uid/blocks/$fid', {'nick': nick});
  }

  Future<void> unblock(String fid) async {
    final uid = await _uid();
    await _delete('users/$uid/blocks/$fid');
  }

  Future<List<(String, String)>> listBlocks() async {
    final uid = await _uid();
    final rows = await _list('users/$uid/blocks');
    return [for (final r in rows) (r.$1, '${r.$2['nick'] ?? '使用者'}')];
  }
}

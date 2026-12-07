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
  });
  final String uid;
  final String nickname;
  final String code;
  final bool joinLeaderboard;
  final bool allowCheer;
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
  });
  final String uid;
  final String status;
  final String nick;
  final int? streak; // null = 對方沒有公開（或讀不到）
  final bool todayOk;
  final bool allowCheer;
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

  // ── 匿名登入 ─────────────────────────────────────
  Future<String> _token() async {
    final p = store.prefs;
    final exp = p.getInt('cloud_exp') ?? 0;
    final cached = p.getString('cloud_id');
    if (cached != null && DateTime.now().millisecondsSinceEpoch < exp - 60000) return cached;

    final refresh = p.getString('cloud_refresh');
    if (refresh == null) {
      final (sc, sb) = await _http(
        'POST',
        'https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=$kFirebaseApiKey',
        json: {'returnSecureToken': true},
      );
      if (sc != 200 || sb is! Map) {
        final m = _msgOf(sb);
        if (m.contains('OPERATION_NOT_ALLOWED')) {
          throw CloudException('請先到 Firebase 的 Authentication 開啟「匿名」登入');
        }
        if (m.contains('API key')) throw CloudException('API 金鑰不正確，請檢查 cloud_config.dart');
        throw CloudException('登入失敗 $sc $m');
      }
      await _saveSession('${sb['idToken']}', '${sb['refreshToken']}', '${sb['localId']}', sb['expiresIn']);
      return '${sb['idToken']}';
    }

    final (rc, rb) = await _http(
      'POST',
      'https://securetoken.googleapis.com/v1/token?key=$kFirebaseApiKey',
      form: 'grant_type=refresh_token&refresh_token=${Uri.encodeQueryComponent(refresh)}',
    );
    if (rc != 200 || rb is! Map) throw CloudException('登入失效（${_msgOf(rb)}），請稍後再試');
    await _saveSession('${rb['id_token']}', '${rb['refresh_token']}', '${rb['user_id']}', rb['expires_in']);
    return '${rb['id_token']}';
  }

  Future<void> _saveSession(String id, String refresh, String uid, dynamic expiresIn) async {
    final p = store.prefs;
    final secs = int.tryParse('$expiresIn') ?? 3600;
    await p.setString('cloud_id', id);
    await p.setString('cloud_refresh', refresh);
    await p.setString('cloud_uid', uid);
    await p.setInt('cloud_exp', DateTime.now().millisecondsSinceEpoch + secs * 1000);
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

  Future<List<(String, Map<String, Object?>)>> _list(String path) async {
    final (c, b) = await _fs('GET', path, extra: 'pageSize=300');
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
    );
  }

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
    final mine = await _getDoc('users/$uid/friends/$tid');
    final status = mine?['status'];
    if (status == 'friend') throw CloudException('你們已經是好友了');
    if (status == 'outgoing') throw CloudException('已經送出過請求，等對方接受');
    if (status == 'incoming') {
      await acceptRequest(tid);
      return '對方先送了請求，你們已經成為好友';
    }
    final myNick = store.prefs.getString('cloud_nick') ?? '好友';
    await _put('users/$tid/friends/$uid', {'status': 'incoming', 'nick': myNick});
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
}

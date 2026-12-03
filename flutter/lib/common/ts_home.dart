// tsconnect build: shared logic of the redesigned home screen (TS-HOME-설계.md).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import '../common.dart';
import '../models/peer_model.dart';
import '../models/platform_model.dart';

/// Redesigned home: "내 PC | 최근" tabs, tag filter row, smart search box.
const kTsHome = true;

// ---------------------------------------------------------------- 켜진 PC만
/// 'Y' while "켜진 PC만" is on (a string so it can join the peer view's filters).
final tsOnlineOnly = ''.obs;
Timer? _tsOnlineTimer;

/// The peer view only asks about the cards it shows, so a hidden offline PC
/// would never be seen coming online. While the filter is on, ask about the
/// whole address book every 6 seconds.
void tsSetOnlineOnly(bool on) {
  tsOnlineOnly.value = on ? 'Y' : '';
  _tsOnlineTimer?.cancel();
  _tsOnlineTimer = null;
  if (on) {
    _tsQueryAbOnlines();
    _tsOnlineTimer = Timer.periodic(
        const Duration(seconds: 6), (_) => _tsQueryAbOnlines());
  }
}

void _tsQueryAbOnlines() {
  final ids = gFFI.abModel.currentAbPeers.map((e) => e.id).toList();
  if (ids.isNotEmpty) bind.queryOnlines(ids: ids);
}

/// Address book order: online PCs first (keeping the chosen sort inside each
/// group), offline ones dropped while "켜진 PC만" is on.
List<Peer> tsArrangeAbPeers(List<Peer> peers) {
  final on = peers.where((p) => p.online);
  if (tsOnlineOnly.value == 'Y') return on.toList();
  return [...on, ...peers.where((p) => !p.online)];
}

// ---------------------------------------------------------------- 마지막 접속
/// peer id -> unix time of this account's last connection, from the server's
/// connection log, so it is the same on every device of the account.
final tsLastAccess = <String, int>{}.obs;
DateTime? _tsLastAccessAt;

Future<void> tsLoadLastAccess({bool force = false}) async {
  if (!gFFI.userModel.isLogin) return;
  final at = _tsLastAccessAt;
  if (!force && at != null && DateTime.now().difference(at).inMinutes < 2) {
    return;
  }
  _tsLastAccessAt = DateTime.now();
  try {
    final api = '${await bind.mainGetApiServer()}/api/ts-last-access';
    final r = await http
        .get(Uri.parse(api), headers: getHttpHeaders())
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) return;
    final j = jsonDecode(r.body);
    if (j is Map) {
      tsLastAccess.value = {
        for (final e in j.entries)
          if (e.value is int) e.key.toString(): e.value as int
      };
    }
  } catch (_) {}
}

String tsAgo(int unix) {
  final d = DateTime.now()
      .difference(DateTime.fromMillisecondsSinceEpoch(unix * 1000));
  if (d.inMinutes < 2) return '방금';
  if (d.inMinutes < 60) return '${d.inMinutes}분 전';
  if (d.inHours < 24) return '${d.inHours}시간 전';
  if (d.inDays < 2) return '어제';
  if (d.inDays < 7) return '${d.inDays}일 전';
  if (d.inDays < 30) return '${d.inDays ~/ 7}주 전';
  if (d.inDays < 365) return '${d.inDays ~/ 30}달 전';
  return '1년 넘게 전';
}

/// Small line under a "내 PC" card name: "회사 +2 · 어제 접속".
String tsCardSubtitle(Peer peer) {
  final parts = <String>[];
  if (peer.tags.isNotEmpty) {
    final first = peer.tags.first.toString();
    parts.add(
        peer.tags.length > 1 ? '$first +${peer.tags.length - 1}' : first);
  }
  final t = tsLastAccess[peer.id];
  if (t != null) parts.add('${tsAgo(t)} 접속');
  return parts.join(' · ');
}

/// Colour for a new tag. No orange: orange only means "someone is connected".
int tsTagColor(String name) {
  const palette = [
    0xFF2563EB, 0xFF16A34A, 0xFF7C3AED, 0xFF0891B2,
    0xFFDB2777, 0xFF0D9488, 0xFF4B5563, 0xFF9333EA,
  ];
  return palette[name.codeUnits.fold<int>(0, (a, b) => a + b) % palette.length];
}

/// Make a tag from a PC card's "태그 편집" (before, tags could only be picked there).
Future<bool> tsCreateTag(String name) async {
  final ok = await gFFI.abModel.current.addTags([name], {name: tsTagColor(name)});
  await gFFI.abModel.pullNonLegacyAfterChange();
  return ok;
}

// ---------------------------------------------------------------- 검색 칸 Enter
/// What the search box connects to on Enter, or null:
/// an ID (digits, or exactly a known PC's ID), else the only PC left after
/// filtering. Anything else is just a search.
String? tsConnectTarget(String text) {
  final compact = text.trim().replaceAll(' ', '');
  if (compact.isEmpty) return null;
  if (RegExp(r'^\d{6,20}$').hasMatch(compact)) return compact;
  for (final p in [
    ...gFFI.abModel.currentAbPeers,
    ...gFFI.recentPeersModel.peers
  ]) {
    if (p.id == compact) return p.id;
  }
  final shown = gFFI.peerTabModel.currentTabCachedPeers;
  if (shown.length == 1) return shown.first.id;
  return null;
}

// ---------------------------------------------------------------- 즐겨찾기 → 내 PC
const _kTsFavMigrated = 'ts-fav-migrated';

/// The favorites tab is hidden (it lives on one device only and overlaps
/// "내 PC"). Once, offer to move any favorites into "내 PC".
Future<void> tsMigrateFavoritesOnce() async {
  if (bind.mainGetLocalOption(key: _kTsFavMigrated) == 'Y') return;
  if (!gFFI.userModel.isLogin || !gFFI.abModel.current.canWrite()) return;
  final favs = await bind.mainGetFav();
  final missing =
      favs.where((id) => !gFFI.abModel.idContainByCurrent(id)).toList();
  await bind.mainSetLocalOption(key: _kTsFavMigrated, value: 'Y');
  if (missing.isEmpty) return;
  gFFI.dialogManager.show((setState, close, context) {
    move() async {
      close();
      final peers = <Map<String, dynamic>>[];
      for (final id in missing) {
        peers.add({
          'id': id,
          'alias': await bind.mainGetPeerOption(id: id, key: 'alias'),
          'tags': [],
        });
      }
      final err = await gFFI.abModel
          .addPeersTo(peers, gFFI.abModel.currentName.value);
      showToast(err ?? '${peers.length}대를 내 PC로 옮겼어요');
    }

    return CustomAlertDialog(
      title: const Text('즐겨찾기 옮기기'),
      content: Text('즐겨찾기에 있던 PC ${missing.length}대를 "내 PC"로 옮길까요?\n'
          '즐겨찾기 탭은 이제 보이지 않아요. "내 PC"는 계정을 따라 어느 기기에서나 보여요.'),
      actions: [
        dialogButton('그대로 두기', onPressed: close, isOutline: true),
        dialogButton('옮기기', onPressed: move),
      ],
      onCancel: close,
    );
  });
}

// tsconnect build: "서버에서 가져오기" for the address book.
//
// PCs are no longer pushed into every account automatically. The server keeps
// the list (GET /api/ts-devices, filtered by what this account may see) and the
// user picks which ones to add. Added peers have no saved password, so the
// permanent password is entered once on first connect.
import 'dart:convert';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../common.dart';
import '../../models/platform_model.dart';

class _TsDevice {
  final String id, alias, hostname, platform, username;
  _TsDevice(this.id, this.alias, this.hostname, this.platform, this.username);
  String get label => alias.isNotEmpty ? alias : (hostname.isNotEmpty ? hostname : id);
}

Future<List<_TsDevice>?> _fetchTsDevices() async {
  try {
    final api = '${await bind.mainGetApiServer()}/api/ts-devices';
    final r = await http
        .get(Uri.parse(api), headers: getHttpHeaders())
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) return null;
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    final list = j['devices'];
    if (list is! List) return null;
    return list
        .whereType<Map>()
        .map((d) => _TsDevice(
              (d['id'] ?? '').toString(),
              (d['alias'] ?? '').toString(),
              (d['hostname'] ?? '').toString(),
              (d['platform'] ?? '').toString(),
              (d['username'] ?? '').toString(),
            ))
        .where((d) => d.id.isNotEmpty)
        .toList();
  } catch (_) {
    return null;
  }
}

/// The "+ PC 추가" card shown after the address book cards (and alone when the
/// address book is empty). Tall slots get a big "+", short ones a single row;
/// on a phone list it looks like the other rows (50x50 tile + text).
Widget tsAddCard(bool isPortrait, VoidCallback onTap) {
  return Builder(builder: (context) {
    final theme = Theme.of(context);
    final color = theme.textTheme.bodySmall?.color ?? Colors.grey;
    final label = Text('PC 추가',
        style: TextStyle(color: color, fontWeight: FontWeight.w600));
    if (isPortrait) {
      return InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Row(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: theme.dividerColor, width: 1.5),
              ),
              child: Icon(Icons.add, size: 28, color: color),
            ),
            const SizedBox(width: 12),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label,
                Text('서버 목록에서 고르거나 ID로 추가',
                    style: TextStyle(fontSize: 11, color: color)),
              ],
            ),
          ],
        ),
      );
    }
    return Tooltip(
      message: '서버 목록에서 고르거나 ID로 추가',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.dividerColor, width: 1.5),
            ),
            child: LayoutBuilder(
              builder: (context, c) => c.maxHeight >= 80
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add, size: 40, color: color),
                        const SizedBox(height: 4),
                        label,
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add, size: 20, color: color),
                        const SizedBox(width: 6),
                        label,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  });
}

/// Asks how to add: from the server list (usual) or by ID.
void tsShowAddChoice(
    {required VoidCallback onServer, required VoidCallback onId}) {
  gFFI.dialogManager.show((setState, close, context) {
    option(IconData icon, String title, String sub, VoidCallback go) =>
        ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(sub),
          onTap: () {
            close();
            Future.microtask(go);
          },
        );
    return CustomAlertDialog(
      title: const Text('PC 추가'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(Icons.cloud_download_outlined, '서버 목록에서 고르기',
              '등록된 PC 중에서 골라 한 번에 추가해요', onServer),
          option(Icons.keyboard_outlined, 'ID로 직접 추가',
              'PC의 ID를 알고 있을 때', onId),
        ],
      ),
      actions: [dialogButton('Cancel', onPressed: close, isOutline: true)],
      onCancel: close,
    );
  });
}

/// Fetch the server device list and let the user add the ones they pick.
void tsImportDevices(BuildContext context) async {
  if (gFFI.abModel.isCurrentAbFull(true)) {
    return;
  }
  final all = await _fetchTsDevices();
  if (all == null) {
    BotToast.showText(text: '서버에 연결할 수 없어요');
    return;
  }
  // Only ones not already in the current address book.
  final addable =
      all.where((d) => !gFFI.abModel.idContainByCurrent(d.id)).toList();
  if (addable.isEmpty) {
    BotToast.showText(text: '추가할 PC가 없어요 (이미 모두 주소록에 있어요)');
    return;
  }

  final selected = <String>{};
  var isInProgress = false;

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      if (selected.isEmpty) {
        close();
        return;
      }
      setState(() => isInProgress = true);
      // One push for all picked PCs, with hostname/platform so the cards get
      // their OS icon right away.
      final peers = addable
          .where((d) => selected.contains(d.id))
          .map((d) => <String, dynamic>{
                'id': d.id,
                'alias': d.alias,
                'hostname': d.hostname,
                'platform': d.platform,
                'username': d.username,
                'tags': [],
              })
          .toList();
      final err = await gFFI.abModel
          .addPeersTo(peers, gFFI.abModel.currentName.value);
      close();
      BotToast.showText(text: err ?? '${peers.length}대 추가했어요');
    }

    return CustomAlertDialog(
      title: Text('서버에서 가져오기'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360, minWidth: 260),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('주소록에 추가할 PC를 고르세요.',
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: addable
                      .map((d) => CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: selected.contains(d.id),
                            title: Text(d.label),
                            subtitle: (d.alias.isNotEmpty &&
                                    d.hostname.isNotEmpty)
                                ? Text(d.hostname,
                                    style:
                                        Theme.of(context).textTheme.bodySmall)
                                : null,
                            onChanged: isInProgress
                                ? null
                                : (v) => setState(() {
                                      if (v == true) {
                                        selected.add(d.id);
                                      } else {
                                        selected.remove(d.id);
                                      }
                                    }),
                          ))
                      .toList(),
                ),
              ),
            ),
            if (isInProgress)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: isInProgress ? null : submit),
      ],
      onCancel: close,
    );
  });
}

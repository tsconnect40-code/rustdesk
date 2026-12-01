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

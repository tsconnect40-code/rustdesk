// tsconnect build: screenshot several PCs at once without opening windows.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';

class _Shot {
  final Peer peer;
  final RxList<String> files = <String>[].obs;
  final RxString error = ''.obs;
  final RxBool done = false.obs;
  _Shot(this.peer);
  String get name => peer.alias.isNotEmpty ? peer.alias : peer.id;
}

String _two(int v) => v.toString().padLeft(2, '0');

String _safe(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');

void tsCapturePeers(List<Peer> peers) {
  if (peers.isEmpty) return;
  final t = DateTime.now();
  final stamp =
      '${t.year}${_two(t.month)}${_two(t.day)}_${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';
  final home = Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '.';
  final dir = [home, 'Pictures', 'TS원격 캡처', stamp]
      .join(Platform.pathSeparator);
  final shots = peers.map((p) => _Shot(p)).toList();
  for (final s in shots) {
    () async {
      try {
        final r = jsonDecode(await bind.mainTsCapture(
            id: s.peer.id, dir: dir, prefix: _safe('${s.name}_${s.peer.id}')));
        if (r['files'] is List) {
          s.files.assignAll(List<String>.from(r['files']));
        } else {
          s.error.value = (r['error'] ?? '실패').toString();
        }
      } catch (e) {
        s.error.value = e.toString();
      }
      s.done.value = true;
    }();
  }

  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text('화면 캡처 (${shots.length}대)'),
      content: SizedBox(
        width: 960,
        height: 560,
        child: SingleChildScrollView(
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: shots.map((s) => _shotCard(context, s)).toList(),
          ),
        ),
      ),
      actions: [
        dialogButton('폴더 열기', isOutline: true, onPressed: () {
          if (Directory(dir).existsSync()) launchUrl(Uri.file(dir));
        }),
        dialogButton('닫기', onPressed: close),
      ],
      onCancel: close,
    );
  });
}

Widget _shotCard(BuildContext context, _Shot s) {
  return Obx(() {
    Widget body;
    if (!s.done.value) {
      body = const SizedBox(
          height: 160,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    } else if (s.files.isEmpty) {
      body = SizedBox(
          height: 160,
          child: Center(
              child: Text(s.error.value,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red))));
    } else {
      body = Wrap(
        spacing: 6,
        runSpacing: 6,
        children: s.files
            .map((f) => InkWell(
                  onTap: () => launchUrl(Uri.file(f)),
                  child: Image.file(File(f),
                      width: s.files.length > 1 ? 147 : 300,
                      fit: BoxFit.contain),
                ))
            .toList(),
      );
    }
    return Container(
      width: 310,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${s.name}${s.files.length > 1 ? '  (모니터 ${s.files.length}개)' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis)
              .marginOnly(bottom: 4),
          body,
        ],
      ),
    );
  });
}

// tsconnect build: top bar and status bar of the redesigned desktop home
// (TS-HOME-설계.md). Shown only while logged in; the logged-out and
// receive-only screens keep the original layout (ID and password on the left).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import '../../common/ts_home.dart';
import '../../common/widgets/login.dart';
import '../../common/widgets/peers_view.dart';
import '../../mobile/ts_update.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import '../../models/state_model.dart';
import '../pages/connection_page.dart';
import '../pages/desktop_tab_page.dart';

/// Orange = "someone is connected to this PC", the same as the tray icon.
const _kTsSessionColor = Color(0xFFEA580C);

class TsHomeHeader extends StatefulWidget {
  const TsHomeHeader({Key? key}) : super(key: key);

  @override
  State<TsHomeHeader> createState() => _TsHomeHeaderState();
}

class _TsHomeHeaderState extends State<TsHomeHeader> {
  final _ctrl = TextEditingController(text: peerSearchText.value);
  final _focus = FocusNode();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    tsLoadLastAccess(force: true);
    _timer = Timer.periodic(
        const Duration(minutes: 3), (_) => tsLoadLastAccess(force: true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    final id = tsConnectTarget(text);
    if (id != null) {
      connect(context, id);
    } else {
      showToast(gFFI.peerTabModel.currentTabCachedPeers.isEmpty
          ? '찾는 PC가 없어요. ID를 넣으면 바로 연결해요'
          : '여러 대가 찾아졌어요. 하나로 좁히거나 카드를 두 번 눌러 연결하세요');
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.color;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _focus.requestFocus(),
      },
      child: LayoutBuilder(builder: (context, c) {
        final compact = c.maxWidth < 720;
        return Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset('assets/icon.png', width: 26, height: 26),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 34,
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  onChanged: (v) {
                    peerSearchText.value = v;
                    setState(() {});
                  },
                  onSubmitted: (_) => _go(),
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'PC 이름 검색 또는 ID 입력',
                    hintStyle: TextStyle(fontSize: 13, color: muted),
                    prefixIcon: Icon(Icons.search, size: 18, color: muted),
                    prefixIconConstraints:
                        const BoxConstraints(minWidth: 34, minHeight: 34),
                    suffixIcon: _ctrl.text.isEmpty
                        ? null
                        : InkWell(
                            onTap: () {
                              _ctrl.clear();
                              peerSearchText.value = '';
                              setState(() {});
                            },
                            child: Icon(Icons.close, size: 16, color: muted),
                          ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 34,
              child: ElevatedButton(
                onPressed: _go,
                child: const Text('연결'),
              ),
            ),
            const SizedBox(width: 10),
            TsThisPcChip(compact: compact),
            const SizedBox(width: 6),
            TsAccountMenu(compact: compact),
          ],
        );
      }),
    );
  }
}

/// "● 이 PC 244 352 790": ID, password and "원격 대기" in a small panel.
class TsThisPcChip extends StatelessWidget {
  final bool compact;
  const TsThisPcChip({Key? key, required this.compact}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final stopped = Get.find<RxBool>(tag: 'stop-service');
    return AnimatedBuilder(
      animation: gFFI.serverModel,
      builder: (context, _) => Obx(() {
        final n = stateGlobal.videoConnCount.value;
        final dot = n > 0
            ? _kTsSessionColor
            : (stopped.value ? Colors.grey : const Color(0xFF32BEA6));
        final id = gFFI.serverModel.serverId.text;
        final label = n > 0
            ? (compact ? '$n' : '이 PC · 접속 중 $n')
            : (compact ? '' : '이 PC $id');
        return Tooltip(
          message: n > 0
              ? '지금 $n명이 이 PC에 접속해 있어요. 누르면 연결 관리 창을 열 수 있어요'
              : '이 PC의 ID와 비밀번호',
          child: InkWell(
            borderRadius: BorderRadius.circular(99),
            onTapDown: (d) => _showPanel(context, d.globalPosition),
            onTap: () {},
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(99),
                border: Border.all(
                    color: n > 0 ? _kTsSessionColor : Theme.of(context).dividerColor),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(label, style: const TextStyle(fontSize: 12)),
                ],
                const SizedBox(width: 2),
                const Icon(Icons.expand_more, size: 16),
              ]),
            ),
          ),
        );
      }),
    );
  }

  void _showPanel(BuildContext context, Offset at) {
    showMenu(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy + 12, at.dx, at.dy),
      items: [
        PopupMenuItem(
          enabled: false,
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.bodyMedium ?? const TextStyle(),
            child: const _TsThisPcPanel(),
          ),
        ),
      ],
    );
  }
}

class _TsThisPcPanel extends StatelessWidget {
  const _TsThisPcPanel();

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.color;
    final stopped = Get.find<RxBool>(tag: 'stop-service');
    return AnimatedBuilder(
      animation: gFFI.serverModel,
      builder: (context, _) {
        final model = gFFI.serverModel;
        final showPw = model.verificationMethod != kUsePermanentPassword &&
            model.serverPasswd.text.isNotEmpty;
        row(String label, Widget value) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                SizedBox(
                    width: 64,
                    child: Text(label,
                        style: TextStyle(fontSize: 12, color: muted))),
                Expanded(child: value),
              ]),
            );
        return SizedBox(
          width: 260,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              row(
                  'ID',
                  Row(children: [
                    Expanded(
                        child: SelectableText(model.serverId.text,
                            style: const TextStyle(fontSize: 16))),
                    IconButton(
                      tooltip: '복사',
                      iconSize: 16,
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(
                            ClipboardData(text: model.serverId.text));
                        showToast('복사했어요');
                      },
                    ),
                  ])),
              if (showPw)
                row(
                    '비밀번호',
                    Row(children: [
                      Expanded(
                          child: SelectableText(model.serverPasswd.text,
                              style: const TextStyle(fontSize: 14))),
                      IconButton(
                        tooltip: '새 비밀번호',
                        iconSize: 16,
                        icon: const Icon(Icons.refresh),
                        onPressed: () => bind.mainUpdateTemporaryPassword(),
                      ),
                    ])),
              row(
                  '원격 대기',
                  Obx(() => Row(children: [
                        Text(stopped.value ? '꺼짐' : '켜짐',
                            style: const TextStyle(fontSize: 13)),
                        const Spacer(),
                        Switch(
                          value: !stopped.value,
                          onChanged: (v) => start_service(v),
                        ),
                      ]))),
              Obx(() {
                final n = stateGlobal.videoConnCount.value;
                if (n == 0) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    Text('지금 $n명 접속 중',
                        style: const TextStyle(
                            fontSize: 12, color: _kTsSessionColor)),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        bind.mainTsRequestShowCm();
                      },
                      child: const Text('연결 관리 창 열기 (끊기)',
                          style: TextStyle(fontSize: 12)),
                    ),
                  ]),
                );
              }),
            ],
          ),
        );
      },
    );
  }
}

/// "kts031 ▾" -> 설정, 로그아웃.
class TsAccountMenu extends StatelessWidget {
  final bool compact;
  const TsAccountMenu({Key? key, required this.compact}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.color;
    return PopupMenuButton<int>(
      tooltip: '계정',
      onSelected: (v) {
        if (v == 0) DesktopTabPage.onAddSetting();
        if (v == 1) logOutConfirmDialog();
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 0, child: Text('설정')),
        PopupMenuItem(value: 1, child: Text('로그아웃')),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.account_circle_outlined, size: 18, color: muted),
          if (!compact) ...[
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Obx(() => Text(gFFI.userModel.accountLabelWithHandle,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12))),
            ),
          ],
          Icon(Icons.expand_more, size: 16, color: muted),
        ]),
      ),
    );
  }
}

/// Bottom line: "● 준비 완료" (the existing status widget), a new-version link,
/// and the build on the right.
class TsHomeStatusBar extends StatelessWidget {
  const TsHomeStatusBar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.color;
    return Row(children: [
      const Expanded(child: OnlineStatusWidget()),
      Obx(() {
        final url = stateGlobal.updateUrl.value;
        if (!isTsUpdateUrl(url)) return const SizedBox.shrink();
        return TextButton(
          onPressed: () => launchUrl(Uri.parse(url)),
          child: const Text('새 버전이 있어요', style: TextStyle(fontSize: 12)),
        );
      }),
      Padding(
        padding: const EdgeInsets.only(right: 14, left: 8),
        child: Text(kTsBuild > 0 ? 'TS원격 $kTsBuildLabel' : 'TS원격',
            style: TextStyle(fontSize: 12, color: muted)),
      ),
    ]);
  }
}

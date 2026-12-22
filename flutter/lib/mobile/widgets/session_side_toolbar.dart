import 'package:flutter/material.dart';

import 'quick_keys.dart';

/// 一个右侧竖排工具条动作。
class SessionSideAction {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const SessionSideAction({
    required this.icon,
    required this.label,
    this.onTap,
  });
}

/// 手机横屏会话的右侧竖排工具条。
///
/// 横屏时顶部 44px 栏会吃掉画面高度，改成贴右边缘的竖排条（图标 + 小字），
/// 拇指可达、不占画面高度；竖屏仍用顶部栏。
class SessionSideToolbar extends StatelessWidget {
  static const railWidth = 68.0;
  final List<SessionSideAction> actions;

  const SessionSideToolbar({Key? key, required this.actions}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: SafeArea(
        left: false,
        child: SizedBox(
          width: railWidth,
          child: Column(
            children: [
              for (final action in actions)
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: action.onTap,
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                            Icon(action.icon, size: 22, color: Colors.white70),
                            const SizedBox(height: 3),
                            Text(action.label,
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 11)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class LandscapeKeys extends StatelessWidget {
  final int tab;
  final bool mac;
  final ValueChanged<int> onSelect;
  final ValueChanged<String> onKey;

  /// 「快捷键」tab 的列表；为空时回退默认列表（见 `taildeskDefaultQuickKeys`）。
  final List<String>? quickKeys;

  const LandscapeKeys(
      {super.key,
      required this.tab,
      required this.mac,
      required this.onSelect,
      required this.onKey,
      this.quickKeys});

  @override
  Widget build(BuildContext context) {
    const tabs = ['输入法', '快捷键', '电脑键盘'];
    // 与 TailDesk 会话主题一致：激活态用品牌金，不要沿用参考产品的蓝色。
    const blue = Color(0xffEFB348);
    // 「快捷键」tab 读用户配置（option 未配置时就是原来硬编码的那 12 个）。
    final quickKeys = this.quickKeys ??
        (tab == 1 ? tailDeskLoadQuickKeys(mac: mac) : const <String>[]);
    final rows = tab == 1
        ? tailDeskQuickKeyRows(quickKeys)
        : [
            ['Escape', for (var i = 1; i <= 12; i++) 'F$i'],
            [...'1234567890'.split(''), 'Back'],
            ['Tab', ...'QWERTYUIOP'.split('')],
            [...'ASDFGHJKL'.split(''), 'Enter'],
            [...'ZXCVBNM'.split(''), 'Space', 'Left', 'Up', 'Down', 'Right'],
          ];
    return Material(
      color: const Color(0xff28292e),
      child: SafeArea(
        top: false,
        bottom: tab != 0,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
              height: 44,
              child: Row(children: [
                const SizedBox(width: 48),
                for (var i = 0; i < tabs.length; i++)
                  Expanded(
                      child: InkWell(
                    onTap: i == tab ? null : () => onSelect(i),
                    child: Center(
                        child: Container(
                      alignment: Alignment.center,
                      width: 80,
                      decoration: BoxDecoration(
                          border: Border(
                              bottom: BorderSide(
                                  width: 2,
                                  color:
                                      i == tab ? blue : Colors.transparent))),
                      child: Text(tabs[i],
                          style: TextStyle(
                              fontSize: 16,
                              color: i == tab ? blue : Colors.white)),
                    )),
                  )),
                IconButton(
                    tooltip: '关闭键盘',
                    icon: const Icon(Icons.cancel, color: Colors.white),
                    onPressed: () => onSelect(-1)),
              ])),
          if (tab > 0)
            Flexible(child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .54),
              // 用户把自定义快捷键全删光时给个提示，而不是留一片空白。
              child: rows.isEmpty
                  ? const Padding(
                      padding:
                          EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                      child: Text('未设置快捷键\n设置 → 横屏快捷键 可添加',
                          textAlign: TextAlign.center,
                          style:
                              TextStyle(color: Colors.white70, fontSize: 13)),
                    )
                  : SingleChildScrollView(
                      child: Column(children: [
                        for (final row in rows)
                          Row(children: [
                            for (final key in row)
                              Expanded(
                                  child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Material(
                                    color: const Color(0xfff2f4fa),
                                    borderRadius: BorderRadius.circular(6),
                                    child: InkWell(
                                        onTap: () => onKey(key),
                                        child: SizedBox(
                                            height: 38,
                                            child: Center(
                                                child: FittedBox(
                                                    fit: BoxFit.scaleDown,
                                                    child: Text(
                                                        kTailDeskQuickKeyLabels[
                                                                key] ??
                                                            key,
                                                        style: const TextStyle(
                                                            color: Color(
                                                                0xff252831)))))))),
                              )),
                          ]),
                      ]),
                    ),
            )),
        ]),
      ),
    );
  }
}

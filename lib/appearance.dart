import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core.dart';

// 介面自訂：字體與文字大小。字體用 iOS 內建的，不需要另外下載或加套件。

class FontOption {
  const FontOption(this.id, this.label, this.family, {this.googleFamily});
  final String id;
  final String label;
  final String? family; // null = 系統預設
  final String? googleFamily; // Google Fonts 的字體名稱（第一次使用要連網下載）
}

// 內建字體的名稱在不同 iOS 版本不一定都有；沒有的話會自動退回預設字體，
// 所以每個選項的名稱都用它自己的字體顯示，看起來跟預設一樣就代表這支手機沒有。
const kFontOptions = [
  FontOption('default', '系統預設', null),
  FontOption('misans', 'MiSans（小米）', 'MiSans'), // 字型檔放在 assets/fonts/，見 pubspec.yaml
  // iOS 內建沒有宋體、楷體、圓體，所以中文字體改用 Google Fonts（第一次選會連網下載，之後會快取）
  FontOption('notoserif', '思源宋體（需下載）', null, googleFamily: 'Noto Serif TC'),
  FontOption('notosans', '思源黑體（需下載）', null, googleFamily: 'Noto Sans TC'),
  FontOption('wenkai', '霞鶩文楷（需下載）', null, googleFamily: 'LXGW WenKai TC'),
  FontOption('huninn', '粉圓體（需下載）', null, googleFamily: 'Huninn'),
  FontOption('iansui', '芫荽體（需下載）', null, googleFamily: 'Iansui'),
  FontOption('georgia', 'Georgia（襯線）', 'Georgia'),
  FontOption('palatino', 'Palatino（襯線）', 'Palatino'),
  FontOption('avenir', 'Avenir Next（圓潤）', 'Avenir Next'),
  FontOption('menlo', 'Menlo（等寬）', 'Menlo'),
  FontOption('typewriter', 'American Typewriter（打字機）', 'American Typewriter'),
  FontOption('markerfelt', 'Marker Felt（手寫）', 'Marker Felt'),
  FontOption('chalkboard', 'Chalkboard SE（粉筆）', 'Chalkboard SE'),
  FontOption('noteworthy', 'Noteworthy（手寫）', 'Noteworthy'),
];

// 英文字體沒有中文字時，中文改用蘋方
const kFontFallback = ['PingFang TC'];

class AppearanceChoice {
  const AppearanceChoice(this.fontId, this.textScale);
  final String fontId;
  final double textScale;

  FontOption get font => kFontOptions.firstWhere((o) => o.id == fontId, orElse: () => kFontOptions.first);
}

final appAppearance = ValueNotifier<AppearanceChoice>(const AppearanceChoice('default', 1.0));

const kMinTextScale = 0.85;
const kMaxTextScale = 1.3;

Future<void> loadAppearance(Store store) async {
  final scale = store.prefs.getDouble('textScale') ?? 1.0;
  appAppearance.value = AppearanceChoice(
    store.prefs.getString('fontId') ?? 'default',
    scale.clamp(kMinTextScale, kMaxTextScale).toDouble(),
  );
}

Future<void> setFont(Store store, String id) async {
  await store.prefs.setString('fontId', id);
  appAppearance.value = AppearanceChoice(id, appAppearance.value.textScale);
}

// 拖動時只更新畫面，放開才存檔
void previewTextScale(double v) {
  appAppearance.value = AppearanceChoice(appAppearance.value.fontId, v);
}

Future<void> saveTextScale(Store store) async {
  await store.prefs.setDouble('textScale', appAppearance.value.textScale);
}

Future<void> resetAppearance(Store store) async {
  await store.prefs.remove('fontId');
  await store.prefs.remove('textScale');
  appAppearance.value = const AppearanceChoice('default', 1.0);
}

// 放在「主題與深色模式」頁面裡的區塊
class AppearanceSection extends StatelessWidget {
  const AppearanceSection({super.key, required this.store});
  final Store store;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ValueListenableBuilder<AppearanceChoice>(
      valueListenable: appAppearance,
      builder: (context, look, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text('字體與文字大小', style: text.titleSmall),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('醒動鬧鐘　07:30', style: text.titleLarge),
                  const SizedBox(height: 4),
                  Text('早安，今天也要準時起床。\nThe quick brown fox 0123456789', style: text.bodyMedium),
                ],
              ),
            ),
          ),
          Row(
            children: [
              const SizedBox(width: 12),
              const Icon(Icons.text_decrease),
              Expanded(
                child: Slider(
                  value: look.textScale,
                  min: kMinTextScale,
                  max: kMaxTextScale,
                  divisions: 9,
                  label: '${(look.textScale * 100).round()}%',
                  onChanged: previewTextScale,
                  onChangeEnd: (_) => saveTextScale(store),
                ),
              ),
              const Icon(Icons.text_increase),
              const SizedBox(width: 12),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Stack(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  // 非 iOS 才用滾輪；iOS 上由蓋在上面的原生 UIMenu 按鈕接手點擊
                  onTap: defaultTargetPlatform == TargetPlatform.iOS
                      ? null
                      : () => _pickFont(context, store, look.fontId),
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: '字體',
                      border: OutlineInputBorder(),
                      suffixIcon: Icon(CupertinoIcons.chevron_up_chevron_down, size: 18),
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                    ),
                    child: Text(look.font.label, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (defaultTargetPlatform == TargetPlatform.iOS)
                  Positioned.fill(
                    child: _NativeFontMenu(
                      store: store,
                      fontId: look.fontId,
                      dark: Theme.of(context).brightness == Brightness.dark,
                    ),
                  ),
              ],
            ),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.restart_alt),
            title: const Text('還原字體與大小'),
            onTap: () => resetAppearance(store),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '標示「需下載」的中文字體，第一次選會連網下載（幾 MB），下載好會自動套用並記住，之後離線也能用。其他是 iOS 內建字體，選了沒變化代表這支手機沒有它。底部的分頁列是系統元件，不會跟著換字體。',
              style: text.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

// iOS 風格的滾輪選單：從底部滑出，取消／完成
Future<void> _pickFont(BuildContext context, Store store, String current) async {
  var selected = kFontOptions.indexWhere((o) => o.id == current);
  if (selected < 0) selected = 0;
  final ctrl = FixedExtentScrollController(initialItem: selected);
  final ok = await showCupertinoModalPopup<bool>(
    context: context,
    builder: (ctx) => Container(
      height: 300,
      color: CupertinoColors.systemBackground.resolveFrom(ctx),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CupertinoButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                CupertinoButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('完成')),
              ],
            ),
            Expanded(
              child: CupertinoPicker(
                scrollController: ctrl,
                itemExtent: 40,
                onSelectedItemChanged: (i) => selected = i,
                children: [
                  for (final o in kFontOptions)
                    Center(
                      child: Text(
                        o.label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: o.family,
                          fontFamilyFallback: o.family == null ? null : kFontFallback,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  ctrl.dispose();
  if (ok == true) await setFont(store, kFontOptions[selected].id);
}

// iOS 原生的 UIMenu：一顆透明的原生按鈕蓋在欄位上，點下去彈出系統選單（見 ios_native/WakeAlarmBridge.swift）
class _NativeFontMenu extends StatefulWidget {
  const _NativeFontMenu({required this.store, required this.fontId, required this.dark});
  final Store store;
  final String fontId;
  final bool dark;

  @override
  State<_NativeFontMenu> createState() => _NativeFontMenuState();
}

class _NativeFontMenuState extends State<_NativeFontMenu> {
  MethodChannel? _channel;

  Map<String, Object?> _args() => {
        'title': '字體',
        'selected': widget.fontId,
        'dark': widget.dark,
        'options': [
          for (final o in kFontOptions) {'id': o.id, 'label': o.label},
        ],
      };

  @override
  void didUpdateWidget(_NativeFontMenu old) {
    super.didUpdateWidget(old);
    if (old.fontId != widget.fontId || old.dark != widget.dark) {
      _channel?.invokeMethod<void>('update', _args()); // 讓選單上的勾勾跟著換
    }
  }

  @override
  Widget build(BuildContext context) {
    return UiKitView(
      viewType: 'wake_alarm/menu',
      creationParams: _args(),
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (id) {
        final ch = MethodChannel('wake_alarm/menu_$id');
        ch.setMethodCallHandler((call) async {
          if (call.method == 'selected' && call.arguments is String) {
            await setFont(widget.store, call.arguments as String);
          }
          return null;
        });
        _channel = ch;
      },
    );
  }
}

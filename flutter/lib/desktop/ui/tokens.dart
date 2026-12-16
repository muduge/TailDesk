import 'package:flutter/material.dart';

/// TailDesk 设计令牌。
///
/// 颜色走 [ThemeExtension]，浅色/深色两套挂在 ThemeData 上，
/// 组件通过 [TdPalette.of] 取色 —— 这样系统主题切换自动生效，
/// 不需要在每个页面判断 brightness。
///
/// 设计原则：画布 + 贴边纸卡。中性画布/纸卡承载内容，
/// 强调色 accent（金）只用于主按钮、激活项与浅底高亮，语义色只用于状态。
class TdPalette extends ThemeExtension<TdPalette> {
  final Color bgApp;
  final Color surface;
  final Color subtle;
  final Color hover;
  final Color line;
  final Color lineSoft;
  final Color lineStrong;
  final Color text;
  final Color text2;
  final Color muted;
  final Color disabled;
  final Color primary;
  final Color onPrimary;
  final Color primaryHover;
  final Color primaryPressed;
  final Color accent;
  final Color onAccent;
  final Color accentInk;
  final Color accentSoft;
  final Color accentLine;
  final Color danger;
  final Color dangerBg;
  final Color success;
  final Color successText;
  final Color successBg;
  final Color warn;
  final Color warnText;
  final Color warnBg;
  final Color offline;

  const TdPalette({
    required this.bgApp,
    required this.surface,
    required this.subtle,
    required this.hover,
    required this.line,
    required this.lineSoft,
    required this.lineStrong,
    required this.text,
    required this.text2,
    required this.muted,
    required this.disabled,
    required this.primary,
    required this.onPrimary,
    required this.primaryHover,
    required this.primaryPressed,
    required this.accent,
    required this.onAccent,
    required this.accentInk,
    required this.accentSoft,
    required this.accentLine,
    required this.danger,
    required this.dangerBg,
    required this.success,
    required this.successText,
    required this.successBg,
    required this.warn,
    required this.warnText,
    required this.warnBg,
    required this.offline,
  });

  static const light = TdPalette(
    bgApp: Color(0xFFF5F7FB),
    surface: Color(0xFFFFFFFF),
    subtle: Color(0xFFF3F5F9),
    hover: Color(0xFFFFF9EF),
    line: Color(0x140F172A),
    lineSoft: Color(0x0F0F172A),
    lineStrong: Color(0x1A0F172A),
    text: Color(0xFF1F2937),
    text2: Color(0xFF4B5563),
    muted: Color(0xFF6B7280),
    disabled: Color(0xFFA9AEB8),
    primary: Color(0xFFEFB348),
    onPrimary: Color(0xFF33250A),
    primaryHover: Color(0xFFC4933B),
    primaryPressed: Color(0xFFB08433),
    accent: Color(0xFFEFB348),
    onAccent: Color(0xFF33250A),
    accentInk: Color(0xFF83622A),
    accentSoft: Color(0x1AEFB348),
    accentLine: Color(0x4DEFB348),
    danger: Color(0xFFDC2626),
    dangerBg: Color(0xFFFEF2F2),
    success: Color(0xFF16A34A),
    successText: Color(0xFF15803D),
    successBg: Color(0xFFECFDF3),
    warn: Color(0xFFD97706),
    warnText: Color(0xFFB45309),
    warnBg: Color(0xFFFFFBEB),
    offline: Color(0xFFCBD5E1),
  );

  static const dark = TdPalette(
    bgApp: Color(0xFF101114),
    surface: Color(0xFF17181C),
    subtle: Color(0xFF202227),
    hover: Color(0xFF262932),
    line: Color(0x1AFFFFFF),
    lineSoft: Color(0x0FFFFFFF),
    lineStrong: Color(0x26FFFFFF),
    text: Color(0xFFF2F3F5),
    text2: Color(0xFFA6ABB5),
    muted: Color(0xFF8B919C),
    disabled: Color(0xFF5A5F68),
    primary: Color(0xFFEFB348),
    onPrimary: Color(0xFF33250A),
    primaryHover: Color(0xFFC4933B),
    primaryPressed: Color(0xFFB08433),
    accent: Color(0xFFEFB348),
    onAccent: Color(0xFF33250A),
    accentInk: Color(0xFFE2B65A),
    accentSoft: Color(0x26EFB348),
    accentLine: Color(0x4DEFB348),
    danger: Color(0xFFF87171),
    dangerBg: Color(0xFF2A1416),
    success: Color(0xFF34D399),
    successText: Color(0xFF6EE7B7),
    successBg: Color(0xFF12261C),
    warn: Color(0xFFFBBF24),
    warnText: Color(0xFFFCD34D),
    warnBg: Color(0xFF2A2011),
    offline: Color(0xFF4B5058),
  );

  /// 取当前主题的调色板。没挂 extension 时退回浅色，保证不崩。
  static TdPalette of(BuildContext context) {
    final p = Theme.of(context).extension<TdPalette>();
    if (p != null) return p;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  TdPalette copyWith({
    Color? bgApp,
    Color? surface,
    Color? subtle,
    Color? hover,
    Color? line,
    Color? lineSoft,
    Color? lineStrong,
    Color? text,
    Color? text2,
    Color? muted,
    Color? disabled,
    Color? primary,
    Color? onPrimary,
    Color? primaryHover,
    Color? primaryPressed,
    Color? accent,
    Color? onAccent,
    Color? accentInk,
    Color? accentSoft,
    Color? accentLine,
    Color? danger,
    Color? dangerBg,
    Color? success,
    Color? successText,
    Color? successBg,
    Color? warn,
    Color? warnText,
    Color? warnBg,
    Color? offline,
  }) {
    return TdPalette(
      bgApp: bgApp ?? this.bgApp,
      surface: surface ?? this.surface,
      subtle: subtle ?? this.subtle,
      hover: hover ?? this.hover,
      line: line ?? this.line,
      lineSoft: lineSoft ?? this.lineSoft,
      lineStrong: lineStrong ?? this.lineStrong,
      text: text ?? this.text,
      text2: text2 ?? this.text2,
      muted: muted ?? this.muted,
      disabled: disabled ?? this.disabled,
      primary: primary ?? this.primary,
      onPrimary: onPrimary ?? this.onPrimary,
      primaryHover: primaryHover ?? this.primaryHover,
      primaryPressed: primaryPressed ?? this.primaryPressed,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      accentInk: accentInk ?? this.accentInk,
      accentSoft: accentSoft ?? this.accentSoft,
      accentLine: accentLine ?? this.accentLine,
      danger: danger ?? this.danger,
      dangerBg: dangerBg ?? this.dangerBg,
      success: success ?? this.success,
      successText: successText ?? this.successText,
      successBg: successBg ?? this.successBg,
      warn: warn ?? this.warn,
      warnText: warnText ?? this.warnText,
      warnBg: warnBg ?? this.warnBg,
      offline: offline ?? this.offline,
    );
  }

  @override
  TdPalette lerp(ThemeExtension<TdPalette>? other, double t) {
    if (other is! TdPalette) return this;
    Color m(Color a, Color b) => Color.lerp(a, b, t)!;
    return TdPalette(
      bgApp: m(bgApp, other.bgApp),
      surface: m(surface, other.surface),
      subtle: m(subtle, other.subtle),
      hover: m(hover, other.hover),
      line: m(line, other.line),
      lineSoft: m(lineSoft, other.lineSoft),
      lineStrong: m(lineStrong, other.lineStrong),
      text: m(text, other.text),
      text2: m(text2, other.text2),
      muted: m(muted, other.muted),
      disabled: m(disabled, other.disabled),
      primary: m(primary, other.primary),
      onPrimary: m(onPrimary, other.onPrimary),
      primaryHover: m(primaryHover, other.primaryHover),
      primaryPressed: m(primaryPressed, other.primaryPressed),
      accent: m(accent, other.accent),
      onAccent: m(onAccent, other.onAccent),
      accentInk: m(accentInk, other.accentInk),
      accentSoft: m(accentSoft, other.accentSoft),
      accentLine: m(accentLine, other.accentLine),
      danger: m(danger, other.danger),
      dangerBg: m(dangerBg, other.dangerBg),
      success: m(success, other.success),
      successText: m(successText, other.successText),
      successBg: m(successBg, other.successBg),
      warn: m(warn, other.warn),
      warnText: m(warnText, other.warnText),
      warnBg: m(warnBg, other.warnBg),
      offline: m(offline, other.offline),
    );
  }
}

/// 尺寸与间距。栅格基数 4，只允许这些值。
class TdSpace {
  static const page = 32.0; // 页面左右边距
  static const pageTop = 26.0;
  static const headerH = 96.0;
  static const block = 20.0; // 卡片之间
  static const cardPad = 20.0;
  static const cardTitleGap = 12.0;
  static const rowV = 12.0;
  static const rowV2 = 14.0; // 带说明的行
  static const rowL = 20.0;
  static const gap = 8.0;
  static const formGap = 14.0;
  static const sidebarW = 208.0;
  static const navH = 38.0;
  static const deviceRowH = 56.0;
  static const bottom = 28.0;
  static const controlH = 40.0;
  static const cardRadius = 14.0;
  static const ctrlRadius = 9.0;
  static const btnRadius = 10.0;
  static const sheetRadius = 16.0; // 贴边纸卡（仅左上角）
  static const chipRadius = 12.0; // 小卡/浮标
  static const tagRadius = 5.0; // 状态标签
  static const sheetTop = 40.0; // 纸卡顶边距窗口顶（顶栏 28 + body 12）
  static const secondColW = 280.0; // 纸卡内第二栏宽度
  static const motion = Duration(milliseconds: 160);
  static const fieldH = 42.0; // 输入框 / 下拉统一高度
}

/// 字号层级。
class TdFont {
  static const pageTitle = TextStyle(
      fontSize: 22, height: 28 / 22, fontWeight: FontWeight.w700, letterSpacing: -0.2);
  static const pageSub = TextStyle(fontSize: 13.5, height: 19 / 13.5);
  static const panelTitle = TextStyle(
      fontSize: 15, height: 20 / 15, fontWeight: FontWeight.w600);
  static const cardTitle = TextStyle(
      fontSize: 15, height: 20 / 15, fontWeight: FontWeight.w600);
  static const label = TextStyle(
      fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w500);
  static const body = TextStyle(fontSize: 14, height: 20 / 14);
  static const desc = TextStyle(fontSize: 12.5, height: 17 / 12.5);
  static const small = TextStyle(fontSize: 12, height: 16 / 12);
  static const nav = TextStyle(
      fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w500);
  static const button = TextStyle(
      fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w600);
  static const pill = TextStyle(
      fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w500);
  static const idNum = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      fontWeight: FontWeight.w500,
      fontFeatures: [FontFeature.tabularFigures()]);
}

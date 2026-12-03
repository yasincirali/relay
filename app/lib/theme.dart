import 'package:flutter/material.dart';

// Görsel kılavuz s.4 paleti: Mürekkep #15172C · Nane #B5F2DF · Lavanta #C9B4FF · Karar #FFE0A4.
// Ofis "Gece Stüdyosu" (A), Akış/Yayınlar "Kontrol Odası" (C) aynı paletten; üç tema yok (§02).
// Renk yalnız anlam taşır ve hiçbir durum yalnız renkle verilmez: ikon + etiket + renk (§03).
class RC {
  static const ink = Color(0xFF15172C);
  static const inkRaised = Color(0xFF1E2140);
  static const inkLine = Color(0xFF2C3058);
  static const window = Color(0xFF2A2152); // mor gece penceresi
  static const mint = Color(0xFFB5F2DF); // rota / devir
  static const lavender = Color(0xFFC9B4FF); // danışma
  static const amber = Color(0xFFFFE0A4); // karar
  static const text = Color(0xFFF2F1F8); // ink üstünde ~15:1
  static const textMuted = Color(0xFFB4B6CC); // ink üstünde ~8.6:1
  static const danger = Color(0xFFFFB4A8); // hata (ikonla birlikte)
  static const onAccent = ink; // nane/kehribar/lavanta üstünde yazı her zaman mürekkep

  // İzometrik ofis sahnesi (yasin 2026-12-03, yön A "yumuşak izometrik vektör"): düz renk, gradyan
  // yalnız pencerede, neon yok. Yüzey tonları mürekkepten türetildi; ışık soldan, sağ yüzler koyu.
  static const floor = Color(0xFF1B1E3A);
  static const floorLine = Color(0xFF252950);
  static const wallLit = Color(0xFF262A52);
  static const wallShade = Color(0xFF1F2245);
  static const deskTop = Color(0xFF3B4078);
  static const deskLit = Color(0xFF2E3264);
  static const deskShade = Color(0xFF252852);
  static const board = Color(0xFF2F3462);
  static const laptop = Color(0xFFC9CBE0);
  static const skin = [Color(0xFFF1D3BC), Color(0xFFD9A47E), Color(0xFF9C6A4A)];
  static const hair = Color(0xFF2B2440);
  static const leaf = Color(0xFF7FC8A9);
  static const pot = Color(0xFFB98A6A);
  static const shadow = Color(0x55000000);
}

class RS {
  static const xs = 4.0, sm = 8.0, md = 12.0, lg = 16.0, xl = 24.0;
  static const radius = 14.0;
  static const minTouch = 44.0; // HIG 44 pt / Material 48 dp altına düşmez
}

/// Hareket ritmi (kılavuz s.4): basış 120 ms, panel 220–300 ms, yürüme 0,65–1,05 sn, varış 120–180 ms.
/// Hareketi Azalt açıkken süre sıfır: son konum doğrudan gösterilir.
class RM {
  RM._(this.reduce);
  final bool reduce;
  static RM of(BuildContext c) => RM._(MediaQuery.maybeDisableAnimationsOf(c) ?? false);
  Duration get press => reduce ? Duration.zero : const Duration(milliseconds: 120);
  Duration get sheet => reduce ? Duration.zero : const Duration(milliseconds: 260);
  Duration get arrive => reduce ? Duration.zero : const Duration(milliseconds: 150);
  /// Mesafeye göre 0,65–1,05 sn (0..1 koordinatta en uzun rota ~1).
  Duration walk(double distance) =>
      reduce ? Duration.zero : Duration(milliseconds: (650 + 400 * distance.clamp(0.0, 1.0)).round());
}

ThemeData relayTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme.dark(
      surface: RC.ink,
      primary: RC.mint,
      onPrimary: RC.onAccent,
      secondary: RC.lavender,
      onSecondary: RC.onAccent,
      tertiary: RC.amber,
      onTertiary: RC.onAccent,
      onSurface: RC.text,
      onSurfaceVariant: RC.textMuted,
      outline: RC.inkLine,
      outlineVariant: RC.inkLine,
      error: RC.danger,
    ),
    scaffoldBackgroundColor: RC.ink,
  );
  return base.copyWith(
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: RC.inkRaised,
      indicatorColor: RC.mint.withValues(alpha: 0.22),
      labelTextStyle: WidgetStateProperty.all(base.textTheme.labelMedium?.copyWith(color: RC.text)),
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(color: s.contains(WidgetState.selected) ? RC.mint : RC.textMuted)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(RS.minTouch, RS.minTouch)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(RS.minTouch, RS.minTouch),
        foregroundColor: RC.text,
        side: const BorderSide(color: RC.textMuted),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(minimumSize: const Size(RS.minTouch, RS.minTouch), foregroundColor: RC.mint),
    ),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: RC.inkRaised, showDragHandle: true),
    cardTheme: const CardThemeData(color: RC.inkRaised, margin: EdgeInsets.zero, elevation: 0),
    // Kapalı anahtar da mürekkep üstünde seçilir olmalı (varsayılan M3 kapalı başparmak zemine karışıyordu).
    switchTheme: SwitchThemeData(
      // Pasif anahtar soluk: açık görünüp dokunulmaz olmasın.
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? RC.ink : RC.textMuted),
      trackColor: WidgetStateProperty.resolveWith((s) => !s.contains(WidgetState.selected)
          ? RC.inkRaised
          : s.contains(WidgetState.disabled) ? RC.mint.withValues(alpha: 0.35) : RC.mint),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected)
          ? Colors.transparent
          : s.contains(WidgetState.disabled) ? RC.inkLine : RC.textMuted),
    ),
    dividerColor: RC.inkLine,
    dividerTheme: const DividerThemeData(color: RC.inkLine, thickness: 1),
  );
}

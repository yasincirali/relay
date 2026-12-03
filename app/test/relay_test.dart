import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay/main.dart';
import 'package:relay/widgets/office_stage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Örnek veriyle (assets/demo, sunucunun reducer'ından üretilmiş) ekran kabulleri:
/// 320/390/430 genişlik, %200 metin, Hareketi Azalt, karar kaydı ≠ uygulama, 44 pt hedef.
Future<void> pumpApp(WidgetTester t, {double width = 390, double text = 1, bool reduceMotion = false, int tab = 1}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = Size(width * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(ProviderScope(
    child: MediaQuery(
      data: MediaQueryData(size: Size(width, 844), textScaler: TextScaler.linear(text), disableAnimations: reduceMotion),
      child: RelayAppForTest(tab: tab),
    ),
  ));
  // Varlık ve tercih yükleme gerçek async ile sahte saat arasında gider gelir; veri gelene dek iki tarafı da ilerlet.
  for (var i = 0; i < 20 && find.text('Takım ofisi').evaluate().isEmpty && find.text('Yayınlar').evaluate().length < 2; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(milliseconds: 20));
  }
  await t.pump(const Duration(milliseconds: 50));
}

void main() {
  boardTests();
  for (final w in [320.0, 390.0, 430.0]) {
    testWidgets('Ofis $w px: karar, yeni olay ve tek ana eylem görünür, taşma yok', (t) async {
      await pumpApp(t, width: w);
      expect(find.textContaining('Karar gerekiyor'), findsOneWidget);
      expect(find.text('4 yeni olay'), findsOneWidget);
      expect(find.text('Kaçırdıklarını izle'), findsOneWidget);
      expect(find.text('Örnek veri'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('%200 metinde harita küçülür, masa listesi ve karar korunur', (t) async {
    await pumpApp(t, width: 390, text: 2);
    expect(find.textContaining('Karar gerekiyor'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Masalar'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Masalar'), findsOneWidget);
    expect(find.text('Deniz'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets('Hareketi Azalt: yürüme yok, oynatma sırayla ilerler ve görülenler düşer', (t) async {
    await pumpApp(t, reduceMotion: true);
    await t.tap(find.text('Kaçırdıklarını izle'));
    await t.pump();
    expect(find.textContaining('Kaçırdıkların · 1/4'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 1700));
    }
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('Kaçırdıklarını izle'), findsNothing);
    expect(find.text('Akışı aç'), findsOneWidget);
  });

  testWidgets('Karar: seçim kaydedilir, uygulandı iş akışı tüketmeden yanmaz', (t) async {
    await pumpApp(t);
    await t.tap(find.textContaining('Karar gerekiyor'));
    await t.pumpAndSettle();
    await t.tap(find.text('iPhone ile ilerle'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await t.pumpAndSettle();
    expect(find.text('Seçimin: iPhone ile ilerle'), findsOneWidget);
    expect(find.text('Kaydedildi'), findsWidgets);
    expect(find.text('Uygulandı (bekliyor)'), findsOneWidget);
  });

  testWidgets('Yayınlar: CI, Apple ve grup ayrı halkalar; teste hazır yalnız hepsi doğrulanınca', (t) async {
    await pumpApp(t, tab: 4);
    expect(find.text('Teste hazır'), findsOneWidget);
    expect(find.text('CI başarılı'), findsOneWidget);
    expect(find.text('Apple geçerli'), findsOneWidget);
    // Örnek zincirde Apple durumu CI beyanından; Relay'in kendi doğrulaması değil, öyle etiketlenir.
    expect(find.textContaining('CI beyanı, Apple ile doğrulanmadı'), findsOneWidget);
    expect(find.text('İç Test grubuna hazır'), findsOneWidget);
  });

  testWidgets('Dokunma hedefleri 44 pt / 48 dp kılavuzunu karşılar', (t) async {
    final handle = t.ensureSemantics();
    await pumpApp(t);
    await expectLater(t, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}

void boardTests() {
  testWidgets('Pano: projeler arası sayılar, ajanın işi ve aşaması, ofise dönüş', (t) async {
    await pumpApp(t, tab: 0);
    for (var i = 0; i < 20 && find.text('Sprint panosu').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 20));
    }
    for (var i = 0; i < 20 && find.text('Ajanlar').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Sprint panosu'), findsOneWidget);
    expect(find.textContaining('karar bekliyor'), findsWidgets);
    expect(find.textContaining('Ada · Lider'), findsOneWidget);
    // Açık karar projeden bağımsız en üstte; kartta mini ofis var.
    expect(find.textContaining('· karar bekliyor', findRichText: true), findsOneWidget);
    expect(find.byType(OfficeStage), findsWidgets);
    expect(t.takeException(), isNull);
    await t.tap(find.text('Ofise git'));
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Takım ofisi'), findsOneWidget);
  });
}

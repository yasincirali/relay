import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/connection.dart';
import 'screens/board_screen.dart';
import 'screens/connect_screen.dart';
import 'screens/office_screen.dart';
import 'screens/other_screens.dart';
import 'theme.dart';

void main() => runApp(const ProviderScope(child: RelayApp()));

class RelayApp extends StatelessWidget {
  const RelayApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Relay',
    debugShowCheckedModeBanner: false,
    theme: relayTheme(),
    home: const RelayGate(),
  );
}

/// Testte MediaQuery dışarıdan verilir (genişlik, metin ölçeği, Hareketi Azalt).
class RelayAppForTest extends StatelessWidget {
  const RelayAppForTest({super.key, this.tab = 1});
  final int tab;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: relayTheme(),
    home: RelayShell(initialTab: tab),
  );
}

/// Alt menü: Pano · Ofis · Akış · İşler · Yayınlar. Sabit; sekme durumu korunur.
/// Pano ilk sekme (yasin 2026-12-03): 2-3 proje paralel çalışırken önce "nerede ne oluyor" görünür,
/// karta dokununca o projenin ofisine girilir (§03'teki dört sekmeye beşinci olarak eklendi).
class RelayShell extends ConsumerStatefulWidget {
  const RelayShell({
    super.key,
    this.initialTab = 0,
    this.openDecisions = false,
  });
  final int initialTab;

  /// Bildirimden gelindi: kararlar filtresiyle Akış açılır (kartın kendisi orada).
  final bool openDecisions;
  @override
  ConsumerState<RelayShell> createState() => _RelayShellState();
}

class _RelayShellState extends ConsumerState<RelayShell> {
  late int _tab = widget.openDecisions ? 2 : widget.initialTab;
  late FeedFilter _filter = widget.openDecisions
      ? FeedFilter.mine
      : FeedFilter.all;

  Future<void> _select(String id) async {
    final c = ref.read(connectionProvider);
    if (c != null && !c.demo && c.projectId != id) {
      await ref.read(connectionProvider.notifier).selectProject(id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        // Geniş ekranda (web, tablet yatay) içerik telefon sütunu kadar: tam genişlikte şeritler okunmuyor.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            // Görünmeyen sekmenin saati durur: ofis karakterleri arka planda pil yakmaz.
            child: IndexedStack(
              index: _tab,
              children: [
                for (final (i, screen) in <Widget>[
                  BoardScreen(
                    onOpenProject: (id) async {
                      await _select(id);
                      setState(() => _tab = 1);
                    },
                    onOpenDecision: (id) async {
                      await _select(id);
                      setState(() {
                        _tab = 2;
                        _filter = FeedFilter.mine;
                      });
                    },
                  ),
                  OfficeScreen(
                    onOpenFeed: () => setState(() => _tab = 2),
                    onOpenDecision: () => setState(() {
                      _tab = 2;
                      _filter = FeedFilter.mine;
                    }),
                  ),
                  FeedScreen(
                    filter: _filter,
                    onFilter: (f) => setState(() => _filter = f),
                  ),
                  const WorksScreen(),
                  const ReleasesScreen(),
                ].indexed)
                  TickerMode(enabled: i == _tab, child: screen),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: 'Pano',
          ),
          NavigationDestination(
            icon: Icon(Icons.apartment_outlined),
            selectedIcon: Icon(Icons.apartment_rounded),
            label: 'Ofis',
          ),
          NavigationDestination(
            icon: Icon(Icons.view_list_outlined),
            selectedIcon: Icon(Icons.view_list_rounded),
            label: 'Akış',
          ),
          NavigationDestination(
            icon: Icon(Icons.checklist_outlined),
            selectedIcon: Icon(Icons.checklist_rounded),
            label: 'İşler',
          ),
          NavigationDestination(
            icon: Icon(Icons.rocket_launch_outlined),
            selectedIcon: Icon(Icons.rocket_launch_rounded),
            label: 'Yayınlar',
          ),
        ],
      ),
    );
  }
}

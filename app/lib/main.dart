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
  const RelayAppForTest({super.key, this.tab = 0});
  final int tab;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: relayTheme(),
    home: RelayShell(initialTab: tab),
  );
}

/// Alt menü: Ofis · Akış · İşler · Yayınlar (§03 Gezinme). Sabit; sekme durumu korunur.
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
  late int _tab = widget.openDecisions ? 1 : widget.initialTab;
  late FeedFilter _filter = widget.openDecisions
      ? FeedFilter.mine
      : FeedFilter.all;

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
                  OfficeScreen(
                    onOpenFeed: () => setState(() => _tab = 1),
                    onOpenDecision: () => setState(() {
                      _tab = 1;
                      _filter = FeedFilter.mine;
                    }),
                  ),
                  FeedScreen(
                    filter: _filter,
                    onFilter: (f) => setState(() => _filter = f),
                  ),
                  const WorksScreen(),
                  const ReleasesScreen(),
                  BoardScreen(
                    onOpenProject: (id) async {
                      final c = ref.read(connectionProvider);
                      if (c != null && !c.demo && c.projectId != id) {
                        await ref
                            .read(connectionProvider.notifier)
                            .selectProject(id);
                      }
                      setState(() => _tab = 0);
                    },
                  ),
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
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: 'Pano',
          ),
        ],
      ),
    );
  }
}

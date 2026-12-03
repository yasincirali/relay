import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/browser.dart';
import '../data/connection.dart';
import '../data/models.dart';
import '../screens/board_screen.dart';
import '../theme.dart';
import 'project_menu.dart';

/// Bağlantılar (yasin 2026-12-04, akış A): yapay zekâ istemcisi anahtar kopyalamadan bağlanır, sahip bir kez onaylar.
/// İstemci listesi çalışma alanına aittir; sunucu yolu proje kimliği istediği için sahibi olunan ilk proje kullanılır.
final clientsProvider = FutureProvider.autoDispose<({String project, List<BridgeClient> clients})?>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return null;
  final owned = (await api.projects()).where((p) => p.role == 'owner');
  if (owned.isEmpty) return null;
  final id = owned.first.id;
  return (project: id, clients: await api.clients(id));
});

void showConnectSheet(BuildContext context) =>
    showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const ConnectSheet());

/// Pano'nun üstünde: bağlanmak isteyen istemci varsa tek dokunuşla onay.
class PendingClientsBanner extends ConsumerWidget {
  const PendingClientsBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(clientsProvider).value;
    final pending = data?.clients.where((c) => c.pending).toList() ?? const <BridgeClient>[];
    if (data == null || pending.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: RS.md),
      child: Column(children: [for (final c in pending) ClientTile(project: data.project, client: c, card: true)]),
    );
  }
}

/// Bir istemci satırı: bekleyende Onayla/Reddet, onaylıda Kaldır (önce sorulur).
class ClientTile extends ConsumerStatefulWidget {
  const ClientTile({super.key, required this.project, required this.client, this.card = false});
  final String project;
  final BridgeClient client;
  final bool card;
  @override
  ConsumerState<ClientTile> createState() => _ClientTileState();
}

class _ClientTileState extends ConsumerState<ClientTile> {
  bool _busy = false;
  String? _error;

  Future<void> _act(bool approve) async {
    final c = widget.client;
    if (!approve && !c.pending) {
      final ok = await showAdaptiveDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog.adaptive(
          title: Text('${c.label} kaldırılsın mı?'),
          content: const Text('Bu hesaptaki thread\'ler ofiste görünmez. Yeniden bağlamak için yeni isteği onaylaman gerekir.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
            TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Kaldır', style: TextStyle(color: RC.danger))),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await ref.read(apiProvider)!.clientAction(widget.project, c.id, approve: approve);
      ref.invalidate(clientsProvider);
      ref.invalidate(boardProvider);
    } catch (_) {
      if (mounted) setState(() => _error = 'Kaydedilemedi. Bunu yalnız sahip yapabilir.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = widget.client;
    const btn = Size(RS.minTouch, RS.minTouch);
    final body = Padding(
      padding: const EdgeInsets.all(RS.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(c.pending ? Icons.waving_hand_outlined : Icons.smart_toy_outlined, color: c.pending ? RC.amber : RC.mint),
          const SizedBox(width: RS.sm),
          Expanded(
            child: Text(c.pending ? '${c.label} bağlanmak istiyor' : c.label, style: t.titleSmall?.copyWith(color: RC.text)),
          ),
        ]),
        if (c.repo != null)
          Padding(
            padding: const EdgeInsets.only(top: RS.xs),
            child: Text(c.pending ? 'İlk repo: ${c.repo}' : 'Son repo: ${c.repo}', style: t.bodySmall?.copyWith(color: RC.textMuted)),
          ),
        if (_error != null)
          Semantics(liveRegion: true, child: Text(_error!, style: t.bodySmall?.copyWith(color: RC.danger))),
        const SizedBox(height: RS.sm),
        Wrap(spacing: RS.sm, runSpacing: RS.xs, children: [
          if (c.pending)
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: btn),
              onPressed: _busy ? null : () => _act(true),
              child: const Text('Onayla'),
            ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: btn),
            onPressed: _busy ? null : () => _act(false),
            child: Text(c.pending ? 'Reddet' : 'Kaldır'),
          ),
        ]),
      ]),
    );
    return widget.card ? Card(margin: EdgeInsets.zero, child: body) : body;
  }
}

class ConnectSheet extends ConsumerStatefulWidget {
  const ConnectSheet({super.key});
  @override
  ConsumerState<ConnectSheet> createState() => _ConnectSheetState();
}

class _ConnectSheetState extends ConsumerState<ConnectSheet> {
  String? _app;

  @override
  void initState() {
    super.initState();
    ref.read(apiProvider)?.githubApp().then((a) => mounted ? setState(() => _app = a) : null, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final clients = ref.watch(clientsProvider);
    final data = clients.value;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, RS.lg), children: [
          Text('Bağla', style: t.titleLarge?.copyWith(color: RC.text)),
          const SizedBox(height: RS.md),
          Text('Yapay zekâ istemcileri', style: t.titleSmall?.copyWith(color: RC.text)),
          const SizedBox(height: RS.xs),
          Text('Bir Claude thread\'i repoda çalışmaya başlayınca burada onay ister. Onayladığın hesabın tüm thread\'leri ofiste görünür.',
              style: t.bodySmall?.copyWith(color: RC.textMuted)),
          const SizedBox(height: RS.sm),
          if (clients.isLoading && data == null) const LinearProgressIndicator(),
          if (clients.hasError)
            Text('İstemciler alınamadı.', style: t.bodyMedium?.copyWith(color: RC.danger)),
          if (data != null && data.clients.isEmpty)
            Text('Henüz istek yok. Yeni bir thread aç; ilk komutundan birkaç saniye sonra burada belirir.',
                style: t.bodyMedium?.copyWith(color: RC.text)),
          if (data != null)
            for (final c in data.clients) ...[
              ClientTile(project: data.project, client: c, card: true),
              const SizedBox(height: RS.sm),
            ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(minimumSize: const Size(RS.minTouch, RS.minTouch)),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Yenile'),
              onPressed: () => ref.invalidate(clientsProvider),
            ),
          ),
          const Divider(),
          Text('Projeler', style: t.titleSmall?.copyWith(color: RC.text)),
          if (_app != null && canRedirect)
            ListTile(
              contentPadding: EdgeInsets.zero,
              minTileHeight: RS.minTouch,
              leading: const Icon(Icons.add_rounded),
              title: const Text('GitHub\'dan repo ekle'),
              subtitle: const Text('Kurulum sayfasında repoyu seç; Relay projeyi kendisi açar'),
              onTap: () => redirectTo('https://github.com/apps/${Uri.encodeComponent(_app!)}/installations/new'),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            minTileHeight: RS.minTouch,
            leading: const Icon(Icons.dashboard_customize_outlined),
            title: const Text('Pano\'daki projeler'),
            subtitle: const Text('Göster, gizle ya da kaldır'),
            onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const BoardProjectsSheet()),
          ),
        ]),
      ),
    );
  }
}

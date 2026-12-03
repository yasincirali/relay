import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/browser.dart';
import '../data/connection.dart';
import '../data/models.dart';
import '../data/source.dart';
import '../labels.dart';
import '../main.dart';
import '../theme.dart';

/// Açılış kapısı: bağlantı yoksa giriş, proje seçilmemişse proje listesi, sonra ofis.
/// Web'de bildirimden gelen ?project=…&decision=… derin linki burada uygulanır.
class RelayGate extends ConsumerStatefulWidget {
  const RelayGate({super.key});
  @override
  ConsumerState<RelayGate> createState() => _RelayGateState();
}

class _RelayGateState extends ConsumerState<RelayGate> {
  final _link = Uri.base.queryParameters;
  bool _linkApplied = false;

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(connectionProvider);
    final ctl = ref.read(connectionProvider.notifier);
    if (!ctl.loaded) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (c == null) return const ConnectScreen();
    if (!c.demo) {
      final wanted = _link['project'];
      // Derin link başka projeyi gösteriyorsa önce o projeye geç; üyelik sunucuda yeniden denetlenir.
      if (!_linkApplied && wanted != null && wanted != c.projectId) {
        _linkApplied = true;
        Future.microtask(() => ctl.selectProject(wanted));
      }
      if (c.projectId == null) return const ProjectPickerScreen();
    }
    final openDecision = !_linkApplied && _link['decision'] != null;
    _linkApplied = true;
    return RelayShell(key: ValueKey(c.projectId ?? 'demo'), openDecisions: openDecision);
  }
}

class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key});
  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen> {
  late final _url = TextEditingController(text: defaultServerUrl());
  final _token = TextEditingController();
  late String? _error = ref.read(connectionProvider.notifier).loginError;
  bool _busy = false;

  /// Web'de uygulamayı servis eden sunucu GitHub ile girişi açtıysa birincil yol o (2026-12-04, akış A).
  late final Future<bool> _github = canRedirect && defaultServerUrl().isNotEmpty
      ? RelayApi(defaultServerUrl(), '').githubLogin().catchError((_) => false)
      : Future.value(false);

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final url = _url.text.trim().replaceAll(RegExp(r'/+$'), '');
    final token = _token.text.trim();
    final u = Uri.tryParse(url);
    // Anahtar düz HTTP'de gitmez; yalnız yerel geliştirme adresi istisna.
    final local = u != null && (u.host == 'localhost' || u.host == '127.0.0.1');
    if (u == null || !(u.scheme == 'https' || (local && u.scheme == 'http'))) {
      setState(() => _error = 'Sunucu adresi https:// ile başlamalı.');
      return;
    }
    if (token.isEmpty) {
      setState(() => _error = 'Erişim anahtarını yapıştır.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final projects = await RelayApi(url, token).projects();
      await ref.read(connectionProvider.notifier).set(
          Connection(baseUrl: url, token: token, projectId: projects.length == 1 ? projects.first.id : null));
    } on RelayHttpError catch (e) {
      setState(() => _error = e.status == 401 ? 'Anahtar geçersiz ya da süresi dolmuş.' : 'Sunucu yanıt vermedi (${e.status}).');
    } catch (_) {
      setState(() => _error = 'Sunucuya ulaşılamadı. Adresi ve bağlantını kontrol et.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(RS.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: AutofillGroup(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text('Relay', style: t.headlineMedium?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
                  const SizedBox(height: RS.sm),
                  Text('Ajanlarının, PR\'ların ve yayınların canlı ofisi. Sunucuna bağlan ya da örnek veriyle dene.',
                      style: t.bodyMedium?.copyWith(color: RC.textMuted)),
                  const SizedBox(height: RS.xl),
                  FutureBuilder<bool>(
                    future: _github,
                    builder: (context, snap) => snap.data != true
                        ? const SizedBox.shrink()
                        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            FilledButton.icon(
                              onPressed: _busy ? null : () => redirectTo('${defaultServerUrl()}/auth/github'),
                              icon: const Icon(Icons.login_rounded),
                              label: const Text('GitHub ile giriş yap'),
                            ),
                            const SizedBox(height: RS.lg),
                            Text('ya da erişim anahtarıyla bağlan', style: t.bodySmall?.copyWith(color: RC.textMuted)),
                            const SizedBox(height: RS.sm),
                          ]),
                  ),
                  TextField(
                    controller: _url,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    autofillHints: const [AutofillHints.url],
                    decoration: const InputDecoration(labelText: 'Sunucu adresi', hintText: 'https://relay.ornek.app'),
                  ),
                  const SizedBox(height: RS.md),
                  TextField(
                    controller: _token,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    autofillHints: const [AutofillHints.password],
                    decoration: const InputDecoration(labelText: 'Erişim anahtarı', helperText: 'Giriş sağlayıcının verdiği oturum anahtarı'),
                    onSubmitted: (_) => _connect(),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: RS.md),
                      child: Semantics(
                        liveRegion: true,
                        child: Row(children: [
                          const Icon(Icons.error_outline_rounded, color: RC.danger, size: 20),
                          const SizedBox(width: RS.sm),
                          Expanded(child: Text(_error!, style: t.bodyMedium?.copyWith(color: RC.danger))),
                        ]),
                      ),
                    ),
                  const SizedBox(height: RS.xl),
                  FilledButton(
                    onPressed: _busy ? null : _connect,
                    child: Text(_busy ? 'Bağlanıyor…' : 'Bağlan'),
                  ),
                  const SizedBox(height: RS.sm),
                  OutlinedButton(
                    onPressed: _busy ? null : () => ref.read(connectionProvider.notifier).set(const Connection.demo()),
                    child: const Text('Örnek veriyle dene'),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ProjectPickerScreen extends ConsumerWidget {
  const ProjectPickerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(apiProvider);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Proje seç'),
        actions: [
          TextButton(onPressed: () => ref.read(connectionProvider.notifier).set(null), child: const Text('Bağlantıyı kes')),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<List<ProjectSummary>>(
          future: api?.projects(),
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(RS.xl),
                  child: Text('Projeler alınamadı. Anahtarın süresi dolmuş olabilir.',
                      textAlign: TextAlign.center, style: t.bodyLarge?.copyWith(color: RC.textMuted)),
                ),
              );
            }
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            final list = snap.data!;
            if (list.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(RS.xl),
                  child: Text('Bu hesabın üye olduğu proje yok.', style: t.bodyLarge?.copyWith(color: RC.textMuted)),
                ),
              );
            }
            return ListView(children: [for (final p in list) ProjectTile(project: p)]);
          },
        ),
      ),
    );
  }
}

class ProjectTile extends ConsumerWidget {
  const ProjectTile({super.key, required this.project, this.selected = false, this.onSelected});
  final ProjectSummary project;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = project;
    return ListTile(
      minTileHeight: RS.minTouch,
      leading: Icon(selected ? Icons.check_circle_rounded : Icons.apartment_outlined, color: selected ? RC.mint : RC.textMuted),
      title: Text([p.name, if (p.sprintLabel != null) p.sprintLabel!].join(' · ')),
      subtitle: Text([
        switch (p.role) { 'owner' => 'Sahip', 'member' => 'Üye', _ => 'İzleyici' },
        if (p.openDecisions > 0) '${p.openDecisions} karar bekliyor',
        'son doğrulama ${ago(p.lastVerifiedAt, DateTime.now())}',
      ].join(' · ')),
      selected: selected,
      onTap: () async {
        await ref.read(connectionProvider.notifier).selectProject(p.id);
        onSelected?.call();
      },
    );
  }
}

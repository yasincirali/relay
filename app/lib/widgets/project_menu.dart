import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/browser.dart';
import '../data/connection.dart';
import '../data/models.dart';
import '../data/push.dart';
import '../labels.dart';
import '../screens/board_screen.dart';
import '../screens/connect_screen.dart';
import '../theme.dart';

/// Proje başlığına dokununca açılan menü: proje değiştir, bildirimler, kaynaklar, bağlantı (ProjectSwitcher, Ek A).
void showProjectMenu(BuildContext context) =>
    showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const _ProjectMenu());

class _ProjectMenu extends ConsumerWidget {
  const _ProjectMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(connectionProvider);
    final api = ref.watch(apiProvider);
    final t = Theme.of(context).textTheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.sm),
            child: Text('Projeler', style: t.titleMedium?.copyWith(color: RC.text)),
          ),
          if (api == null)
            const ListTile(
              leading: Icon(Icons.science_outlined, color: RC.lavender),
              title: Text('Örnek proje'),
              subtitle: Text('Sunucuya bağlanınca üye olduğun projeler burada listelenir'),
            )
          else
            FutureBuilder<List<ProjectSummary>>(
              future: api.projects(),
              builder: (context, snap) {
                if (snap.hasError) return const ListTile(leading: Icon(Icons.cloud_off_rounded, color: RC.amber), title: Text('Projeler alınamadı'));
                if (!snap.hasData) return const LinearProgressIndicator();
                return Column(children: [
                  for (final p in snap.data!)
                    ProjectTile(project: p, selected: p.id == c?.projectId, onSelected: () => Navigator.of(context).pop()),
                ]);
              },
            ),
          const Divider(),
          ListTile(
            minTileHeight: RS.minTouch,
            leading: const Icon(Icons.dashboard_customize_outlined),
            title: const Text('Pano\'daki projeler'),
            subtitle: const Text('Göster, gizle ya da GitHub\'dan repo ekle'),
            enabled: api != null,
            onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const BoardProjectsSheet()),
          ),
          ListTile(
            minTileHeight: RS.minTouch,
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('Ajan köprüsü'),
            subtitle: const Text('Claude oturumlarını ofiste karakter olarak göster'),
            enabled: api != null && c?.projectId != null,
            onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const BridgeTokenSheet()),
          ),
          ListTile(
            minTileHeight: RS.minTouch,
            leading: const Icon(Icons.notifications_outlined),
            title: const Text('Bildirimler'),
            subtitle: const Text('Ajan ya da karar seni bekleyince, demo, TestFlight, gün sonu özeti; isteğe bağlı CI hatası ve Apple reddi'),
            enabled: api != null && c?.projectId != null,
            onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const NotificationSheet()),
          ),
          ListTile(
            minTileHeight: RS.minTouch,
            leading: const Icon(Icons.hub_outlined),
            title: const Text('Kaynaklar ve aktarım'),
            subtitle: const Text('Bağlı kaynaklar, iptal, başarısız aktarım'),
            enabled: api != null && c?.projectId != null,
            onTap: () => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const SourcesSheet()),
          ),
          ListTile(
            minTileHeight: RS.minTouch,
            leading: Icon(api == null ? Icons.login_rounded : Icons.logout_rounded),
            title: Text(api == null ? 'Sunucuya bağlan' : 'Bağlantıyı kes'),
            onTap: () {
              Navigator.of(context).pop();
              ref.read(connectionProvider.notifier).set(null);
            },
          ),
        ]),
      ),
    );
  }
}

/// Opt-in bildirim (§08). İzin yalnız anahtar açılınca istenir; varsayılan karar + demo, kilit ekranında detay gizli.
class NotificationSheet extends ConsumerStatefulWidget {
  const NotificationSheet({super.key});
  @override
  ConsumerState<NotificationSheet> createState() => _NotificationSheetState();
}

class _NotificationSheetState extends ConsumerState<NotificationSheet> {
  NotificationPrefs? _p;
  String? _vapid, _error, _device;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = ref.read(apiProvider)!;
    final project = ref.read(connectionProvider)!.projectId!;
    try {
      _device = (await SharedPreferences.getInstance()).getString('relay.device') ?? 'device';
      final r = await Future.wait([api.prefs(project, _device!), api.vapidKey()]);
      if (mounted) {
        setState(() {
          _p = r[0] as NotificationPrefs;
          _vapid = r[1] as String?;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Bildirim ayarı alınamadı.');
    }
  }

  Future<void> _save(NotificationPrefs next, {bool subscribe = false}) async {
    final api = ref.read(apiProvider)!;
    final project = ref.read(connectionProvider)!.projectId!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      Map<String, dynamic>? sub;
      if (subscribe) {
        try {
          sub = await subscribePush(_vapid!);
        } on PushDenied {
          rethrow;
        } catch (_) {
          // Tarayıcı aboneliği açamadı (ör. gizli pencere); sunucu sorunu değil, öyle söylenir.
          setState(() => _error = 'Bu tarayıcı bildirim aboneliği açamadı. Gizli pencerede çalışmaz; normal pencerede ya da Ana Ekran uygulamasında dene.');
          return;
        }
      }
      await api.putPrefs(project, _device!, pushPlatform, next, subscription: sub);
      if (subscribe) HapticFeedback.selectionClick();
      setState(() => _p = next.copyWith(subscribed: _p!.subscribed || sub != null));
    } on PushDenied {
      setState(() => _error = 'Tarayıcı bildirim iznini reddetti. İzni tarayıcı ayarından açabilirsin.');
    } catch (_) {
      setState(() => _error = 'Kaydedilemedi. Bağlantını kontrol et.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _quiet() async {
    final p = _p!;
    if (p.quietStart != null) {
      await _save(p.copyWith(quietStart: null, quietEnd: null));
      return;
    }
    final start = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 22, minute: 0), helpText: 'Sessiz saat başlangıcı');
    if (start == null || !mounted) return;
    final end = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 8, minute: 0), helpText: 'Sessiz saat bitişi');
    if (end == null) return;
    String f(TimeOfDay x) => '${x.hour.toString().padLeft(2, '0')}:${x.minute.toString().padLeft(2, '0')}';
    await _save(p.copyWith(quietStart: f(start), quietEnd: f(end)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = _p;
    final support = pushSupport();
    final canPush = _vapid != null && support == PushSupport.supported;
    final reason = _vapid == null
        ? 'Sunucuda web bildirimi henüz açık değil.'
        : switch (support) {
            PushSupport.supported => null,
            PushSupport.needsHomeScreen => 'iPhone\'da bildirim için önce Paylaş > Ana Ekrana Ekle ile Relay\'i ekle, oradan aç.',
            PushSupport.unsupported => 'Bu cihazda bildirim şimdilik web uygulamasından gelir. Yerel uygulama bildirimi Apple anahtarından sonra.',
          };
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Bildirimler', style: t.titleMedium?.copyWith(color: RC.text)),
          const SizedBox(height: RS.xs),
          Text('Bildirim yalnız kartı açar; hiçbir şeyi kendiliğinden onaylamaz.', style: t.bodySmall?.copyWith(color: RC.textMuted)),
          const SizedBox(height: RS.md),
          if (p == null && _error == null) const LinearProgressIndicator(),
          if (p != null) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Bu cihazda bildirim'),
              subtitle: Text(reason ?? (p.enabled ? 'Açık' : 'Kapalı')),
              value: p.enabled,
              onChanged: _busy || (!p.enabled && !canPush)
                  ? null
                  : (v) => _save(p.copyWith(enabled: v), subscribe: v && !p.subscribed),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Ajan ya da karar seni bekleyince'),
              value: p.decisions,
              onChanged: _busy || !p.enabled ? null : (v) => _save(p.copyWith(decisions: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Demo, TestFlight, sabah ve gün sonu özeti'),
              value: p.demos,
              onChanged: _busy || !p.enabled ? null : (v) => _save(p.copyWith(demos: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('CI hatasında ya da Apple reddedince'),
              subtitle: const Text('İsteğe bağlı'),
              value: p.failures,
              onChanged: _busy || !p.enabled ? null : (v) => _save(p.copyWith(failures: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Kilit ekranında ayrıntıyı gizle'),
              subtitle: const Text('Proje adı ve karar metni görünmez'),
              value: p.hideDetails,
              onChanged: _busy || !p.enabled ? null : (v) => _save(p.copyWith(hideDetails: v)),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              minTileHeight: RS.minTouch,
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('Sessiz saatler'),
              subtitle: Text(p.quietStart == null ? 'Kapalı' : '${p.quietStart} – ${p.quietEnd} arası gönderilmez'),
              trailing: Text(p.quietStart == null ? 'Ayarla' : 'Kaldır',
                  style: t.labelLarge?.copyWith(color: !_busy && p.enabled ? RC.mint : RC.textMuted)),
              enabled: !_busy && p.enabled,
              onTap: _quiet,
            ),
          ],
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Row(children: [
                const Icon(Icons.error_outline_rounded, color: RC.danger, size: 20),
                const SizedBox(width: RS.sm),
                Expanded(child: Text(_error!, style: t.bodyMedium?.copyWith(color: RC.danger))),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// P3: bağlı kaynaklar, iptal (geri alınmaz, onay ister) ve başarısız aktarımı yeniden işleme.
class SourcesSheet extends ConsumerStatefulWidget {
  const SourcesSheet({super.key});
  @override
  ConsumerState<SourcesSheet> createState() => _SourcesSheetState();
}

class _SourcesSheetState extends ConsumerState<SourcesSheet> {
  List<SourceInfo>? _sources;
  bool _canManage = false;
  DeadLetters? _dead;
  String? _msg;

  String get _project => ref.read(connectionProvider)!.projectId!;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = ref.read(apiProvider)!;
    try {
      final (list, manage) = await api.sources(_project);
      final dead = await api.deadLetters(_project);
      if (mounted) {
        setState(() {
          _sources = list;
          _canManage = manage;
          _dead = dead;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _msg = 'Kaynaklar alınamadı.');
    }
  }

  static String _kind(String k) => switch (k) {
        'github' => 'GitHub',
        'claude_bridge' => 'Claude köprüsü',
        'ci_manifest' => 'CI manifesti',
        'codex_link' => 'Codex bağlantısı',
        'apple' => 'App Store Connect',
        'relay' => 'Relay (karar ve demo kaydı)',
        _ => k,
      };

  static IconData _icon(String k) => switch (k) {
        'github' => Icons.merge_type_rounded,
        'claude_bridge' || 'codex_link' => Icons.smart_toy_outlined,
        'ci_manifest' => Icons.precision_manufacturing_outlined,
        'apple' => Icons.verified_outlined,
        _ => Icons.hub_outlined,
      };

  Future<void> _revoke(SourceInfo s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${_kind(s.kind)} iptal edilsin mi?'),
        content: const Text('Bu kaynaktan yeni olay alınmaz. Geçmiş olaylar kalır. Geri almak için yeni token ya da kurulum gerekir.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            style: TextButton.styleFrom(foregroundColor: RC.danger),
            child: const Text('İptal et'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(apiProvider)!.revokeSource(_project, s.id);
      setState(() => _msg = '${_kind(s.kind)} iptal edildi.');
      await _load();
    } catch (_) {
      setState(() => _msg = 'İptal edilemedi.');
    }
  }

  Future<void> _requeue() async {
    try {
      final n = await ref.read(apiProvider)!.requeue(_project);
      setState(() => _msg = '$n aktarım yeniden kuyrukta.');
      await _load();
    } catch (_) {
      setState(() => _msg = 'Yeniden işlenemedi.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final now = DateTime.now();
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Kaynaklar ve aktarım', style: t.titleMedium?.copyWith(color: RC.text)),
          const SizedBox(height: RS.md),
          if (_sources == null && _msg == null) const LinearProgressIndicator(),
          for (final s in _sources ?? <SourceInfo>[])
            ListTile(
              contentPadding: EdgeInsets.zero,
              minTileHeight: RS.minTouch,
              leading: Icon(_icon(s.kind), color: s.active ? RC.text : RC.textMuted),
              title: Text(_kind(s.kind)),
              subtitle: Text([
                s.active ? 'Etkin' : 'İptal edildi',
                'son olay ${ago(s.lastEventAt, now)}',
              ].join(' · ')),
              trailing: s.revocable && _canManage
                  ? TextButton(
                      onPressed: () => _revoke(s),
                      style: TextButton.styleFrom(foregroundColor: RC.danger),
                      child: Text('İptal et', semanticsLabel: '${_kind(s.kind)} kaynağını iptal et'),
                    )
                  : (s.active ? null : const Icon(Icons.block_rounded, color: RC.textMuted)),
            ),
          if (_dead != null) ...[
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(_dead!.dead > 0 ? Icons.report_gmailerrorred_rounded : Icons.check_circle_outline_rounded,
                  color: _dead!.dead > 0 ? RC.amber : RC.mint),
              title: Text(_dead!.dead > 0 ? '${_dead!.dead} başarısız aktarım' : 'Başarısız aktarım yok'),
              subtitle: _dead!.dead > 0 && _dead!.lastError != null ? Text('Son hata: ${_dead!.lastError}') : null,
              trailing: _dead!.dead > 0 && _canManage ? TextButton(onPressed: _requeue, child: const Text('Yeniden işle')) : null,
            ),
          ],
          if (_msg != null)
            Semantics(liveRegion: true, child: Text(_msg!, style: t.bodyMedium?.copyWith(color: RC.textMuted))),
        ]),
      ),
    );
  }
}

/// Pano'da hangi projeler görünsün (2026-12-04, akış A). Gizlemek yalnız görünümdür; olaylar yazılmaya devam eder.
/// Yeni repo GitHub'daki kurulum sayfasından eklenir, sunucu kendiliğinden proje açar.
class BoardProjectsSheet extends ConsumerStatefulWidget {
  const BoardProjectsSheet({super.key});
  @override
  ConsumerState<BoardProjectsSheet> createState() => _BoardProjectsSheetState();
}

class _BoardProjectsSheetState extends ConsumerState<BoardProjectsSheet> {
  List<ProjectSummary>? _list;
  String? _app, _error;
  bool _removedAny = false;
  final _hidden = <String, bool>{};

  @override
  void initState() {
    super.initState();
    final api = ref.read(apiProvider);
    if (api == null) return;
    api.projects().then((l) => mounted ? setState(() => _list = l) : null, onError: (_) => mounted ? setState(() => _error = 'Projeler alınamadı.') : null);
    api.githubApp().then((a) => mounted ? setState(() => _app = a) : null, onError: (_) {});
  }

  Future<void> _toggle(ProjectSummary p, bool show) async {
    setState(() => _hidden[p.id] = !show);
    try {
      await ref.read(apiProvider)!.setHidden(p.id, !show);
      ref.invalidate(boardProvider);
    } catch (_) {
      if (mounted) setState(() { _hidden.remove(p.id); _error = 'Kaydedilemedi. Bu ayarı yalnız sahip değiştirebilir.'; });
    }
  }

  /// Kaldırma geri alınabilir (GitHub'dan repo yeniden eklenince döner) ama listeden düşürdüğü için önce sorulur.
  Future<void> _remove(ProjectSummary p) async {
    final ok = await showAdaptiveDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog.adaptive(
        title: Text('${p.name} kaldırılsın mı?'),
        content: const Text('Proje Relay\'den kalkar ve yeni olay yazılmaz. Geçmiş silinmez; repoyu GitHub\'dan yeniden eklersen geri gelir.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Vazgeç')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Kaldır', style: TextStyle(color: RC.danger))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(apiProvider)!.archiveProject(p.id);
      ref.invalidate(boardProvider);
      if (mounted) setState(() { _list = _list?.where((x) => x.id != p.id).toList(); _removedAny = true; });
    } catch (_) {
      if (mounted) setState(() => _error = 'Kaldırılamadı. Bunu yalnız sahip yapabilir.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final list = _list;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, RS.xs),
            child: Text('Pano\'daki projeler', style: t.titleMedium?.copyWith(color: RC.text)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.sm),
            child: Text('Gizlenen proje Pano\'dan kalkar; PR ve CI olayları yine kaydedilir.', style: t.bodySmall?.copyWith(color: RC.textMuted)),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: RS.lg, vertical: RS.xs),
              child: Semantics(liveRegion: true, child: Text(_error!, style: t.bodyMedium?.copyWith(color: RC.danger))),
            ),
          if (list == null && _error == null) const LinearProgressIndicator(),
          for (final p in list ?? const <ProjectSummary>[])
            SwitchListTile(
              title: Text(p.name),
              subtitle: Text(p.role == 'owner' ? 'Sahip' : 'Yalnız sahip değiştirebilir'),
              value: !(_hidden[p.id] ?? p.hidden),
              onChanged: p.role == 'owner' ? (v) => _toggle(p, v) : null,
              secondary: p.role == 'owner'
                  ? IconButton(
                      tooltip: '${p.name} reposunu kaldır',
                      constraints: const BoxConstraints(minWidth: RS.minTouch, minHeight: RS.minTouch),
                      icon: const Icon(Icons.delete_outline_rounded, color: RC.textMuted),
                      onPressed: () => _remove(p),
                    )
                  : null,
            ),
          if (_app != null && canRedirect) ...[
            const Divider(),
            if (_removedAny)
              ListTile(
                minTileHeight: RS.minTouch,
                leading: const Icon(Icons.lock_reset_rounded),
                title: const Text('GitHub erişimini de kaldır'),
                subtitle: const Text('Relay\'in kaldırdığın repoyu hiç okumaması için GitHub\'da seçimden çıkar'),
                onTap: () => redirectTo('https://github.com/apps/${Uri.encodeComponent(_app!)}/installations/new'),
              ),
            ListTile(
              minTileHeight: RS.minTouch,
              leading: const Icon(Icons.add_rounded),
              title: const Text('GitHub\'dan repo ekle'),
              subtitle: const Text('Kurulum sayfasında repoyu seç; Relay projeyi kendisi açar'),
              onTap: () => redirectTo('https://github.com/apps/${Uri.encodeComponent(_app!)}/installations/new'),
            ),
          ],
        ]),
      ),
    );
  }
}

/// Bulut ortamına girilecek tek köprü anahtarı. Anahtar sunucuda hash'lenir; burada bir kez görünür, yenileyince eskisi durur.
class BridgeTokenSheet extends ConsumerStatefulWidget {
  const BridgeTokenSheet({super.key});
  @override
  ConsumerState<BridgeTokenSheet> createState() => _BridgeTokenSheetState();
}

class _BridgeTokenSheetState extends ConsumerState<BridgeTokenSheet> {
  String? _token, _error;
  bool _busy = false;

  Future<void> _rotate() async {
    final c = ref.read(connectionProvider);
    setState(() { _busy = true; _error = null; });
    try {
      final tok = await ref.read(apiProvider)!.workspaceBridgeToken(c!.projectId!);
      if (mounted) setState(() => _token = tok);
    } catch (_) {
      if (mounted) setState(() => _error = 'Anahtar üretilemedi. Bunu yalnız sahip yapabilir.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ref.watch(connectionProvider);
    final tok = _token;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, RS.lg),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Ajan köprüsü', style: t.titleMedium?.copyWith(color: RC.text)),
          const SizedBox(height: RS.xs),
          Text('Bulut ortamına RELAY_URL ve RELAY_BRIDGE_TOKEN olarak gir. Her repodaki Claude oturumu kendi projesinde görünür.',
              style: t.bodySmall?.copyWith(color: RC.textMuted)),
          const SizedBox(height: RS.md),
          if (c != null && c.baseUrl.isNotEmpty) ...[
            Text('RELAY_URL', style: t.labelMedium?.copyWith(color: RC.textMuted)),
            SelectableText(c.baseUrl, style: t.bodyMedium?.copyWith(color: RC.text)),
            const SizedBox(height: RS.sm),
          ],
          if (tok != null) ...[
            Text('RELAY_BRIDGE_TOKEN (yalnız şimdi görünür)', style: t.labelMedium?.copyWith(color: RC.textMuted)),
            SelectableText(tok, style: t.bodyMedium?.copyWith(color: RC.text)),
            const SizedBox(height: RS.sm),
            Semantics(
              button: true,
              label: 'Anahtarı kopyala',
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(RS.minTouch, RS.minTouch)),
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Kopyala'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: tok));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Kopyalandı')));
                },
              ),
            ),
            const SizedBox(height: RS.sm),
          ],
          if (_error != null)
            Semantics(liveRegion: true, child: Text(_error!, style: t.bodyMedium?.copyWith(color: RC.danger))),
          const SizedBox(height: RS.sm),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(RS.minTouch)),
            onPressed: _busy ? null : _rotate,
            child: Text(tok == null ? 'Anahtar üret' : 'Yenile (eskisi durur)'),
          ),
          if (tok == null)
            Padding(
              padding: const EdgeInsets.only(top: RS.xs),
              child: Text('Daha önce ürettiysen yenisi eskisini durdurur.', style: t.bodySmall?.copyWith(color: RC.textMuted)),
            ),
        ]),
      ),
    );
  }
}

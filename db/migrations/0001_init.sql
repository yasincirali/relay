-- Relay 0.1 taban şema.
-- Karar kaydı (2026-12-02, şartname §05/§07):
--  * Ayrı veritabanı. SANDIK'ın veritabanına hiçbir şey yazılmaz.
--  * Tek kapı API'dir: istemci tabloya doğrudan erişmez, üyelik ve proje yetkisi her
--    uçta API'de denetlenir. Supabase'e taşınırsa bu tablolar anon/authenticated'a
--    açılmaz (yalnız API'nin service rolü).
--  * Olay düzenlenmez; düzeltme yeni olaydır. event_log yalnız INSERT alır.
--  * Sıra (seq) proje satırındaki kilitle verilir; commit sırası = seq sırası.
--    Zaman damgası cursor değildir.

create extension if not exists pgcrypto;

create table workspaces (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  created_at  timestamptz not null default now()
);

create table memberships (
  workspace_id uuid not null references workspaces(id) on delete cascade,
  user_id      uuid not null,
  -- owner karar verir; member okur ve demo kabul eder; viewer yalnız okur.
  role         text not null check (role in ('owner','member','viewer')),
  created_at   timestamptz not null default now(),
  primary key (workspace_id, user_id)
);

create table integrations (
  id           uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references workspaces(id) on delete cascade,
  kind         text not null check (kind in ('github','claude_bridge','ci_manifest','codex_link','relay')),
  -- relay: Relay'in kendi ürettiği olaylar (karar kaydı, demo kabulü) için iç kaynak.
  -- github: installation id. Köprüler için okunabilir ad.
  external_id  text not null,
  -- Köprü token'ının SHA-256'sı. Düz token hiçbir yerde saklanmaz.
  token_hash   bytea,
  status       text not null default 'active' check (status in ('active','revoked')),
  created_at   timestamptz not null default now(),
  revoked_at   timestamptz,
  unique (workspace_id, kind, external_id),
  unique (workspace_id, id)
);
create unique index integrations_token_hash on integrations(token_hash) where token_hash is not null;
create index integrations_github on integrations(external_id) where kind = 'github';

create table projects (
  id               uuid primary key default gen_random_uuid(),
  workspace_id     uuid not null references workspaces(id) on delete cascade,
  name             text not null,
  slug             text not null,
  sprint_label     text,
  last_seq         bigint not null default 0,
  -- Geç ulaşan olayı işaretlemek için projede görülen en yeni occurred_at.
  last_occurred_at timestamptz,
  -- Kaynaktan son doğrulanmış kaydın alındığı an ("Son doğrulama"). Sahte canlı nokta yok.
  last_verified_at timestamptz,
  created_at       timestamptz not null default now(),
  unique (workspace_id, slug),
  unique (workspace_id, id)
);

-- Dış kaynağı projeye bağlar. Eşleme yalnız sabit kimlikle (repo id, env id, app id);
-- PR numarası ya da benzer başlık ilişki kurmaz (§05).
create table project_sources (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null,
  project_id     uuid not null,
  integration_id uuid not null,
  source_ref     text not null,
  status         text not null default 'active' check (status in ('active','removed')),
  created_at     timestamptz not null default now(),
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  foreign key (workspace_id, integration_id) references integrations(workspace_id, id) on delete cascade,
  unique (integration_id, source_ref)
);

create table actors (
  workspace_id uuid not null,
  project_id   uuid not null,
  actor_key    text not null,
  display_name text not null,
  role         text not null check (role in ('owner','lead','developer','reviewer','qa','release','agent')),
  -- Masa yeri (0..1 koordinat ofis sahnesinde). Sahne değişirse yalnız bu sütun.
  desk         text,
  silhouette   text,
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  primary key (project_id, actor_key)
);

create table external_sessions (
  workspace_id      uuid not null,
  project_id        uuid not null,
  integration_id    uuid not null,
  source_session_id text not null,
  actor_key         text,
  url               text,
  started_at        timestamptz,
  ended_at          timestamptz,
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  primary key (integration_id, source_session_id)
);

create table sprints (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null,
  project_id    uuid not null,
  label         text not null,
  goal          text not null,
  starts_on     date not null,
  ends_on       date not null,
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade
);

-- Payda kapsam değişince tarihçe gösterilir (§03 İşler).
create table sprint_scope_changes (
  id          bigserial primary key,
  sprint_id   uuid not null references sprints(id) on delete cascade,
  changed_at  timestamptz not null default now(),
  planned     int not null,
  reason      text not null
);

create table work_items (
  workspace_id uuid not null,
  project_id   uuid not null,
  id           text not null,
  title        text not null,
  sprint_id    uuid references sprints(id) on delete set null,
  priority     int not null default 3 check (priority between 1 and 4),
  assignee     text,
  size         text,
  depends_on   text[] not null default '{}',
  status       text not null default 'backlog'
               check (status in ('backlog','planned','in_progress','review','blocked','accepted')),
  created_at   timestamptz not null default now(),
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  primary key (project_id, id)
);

create table event_log (
  id                uuid not null default gen_random_uuid(),
  workspace_id      uuid not null,
  project_id        uuid not null,
  seq               bigint not null,
  integration_id    uuid not null,
  schema_version    int not null,
  source            text not null,
  source_event_id   text not null,
  type              text not null,
  occurred_at       timestamptz not null,
  received_at       timestamptz not null default now(),
  work_item_id      text,
  source_session_id text,
  from_actor_id     text,
  to_actor_id       text,
  causation_id      text,
  correlation_id    text,
  evidence_ref      text,
  -- Geç ulaştı: olay, projede zaten daha yeni bir occurred_at varken geldi.
  late              boolean not null default false,
  metadata          jsonb not null default '{}',
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  primary key (project_id, seq),
  unique (id),
  -- Tekilleştirme (§07). Aynı teslim üç kez gelse de tek satır.
  unique (workspace_id, integration_id, source_event_id)
);
create index event_log_work_item on event_log(project_id, work_item_id, seq);
create index event_log_correlation on event_log(project_id, correlation_id);

-- Olayla aynı işlemde yazılır; worker projection + canlı sinyal üretir.
create table outbox (
  id              bigserial primary key,
  workspace_id    uuid not null,
  project_id      uuid not null,
  seq             bigint not null,
  kind            text not null check (kind in ('project','decision_forward','notify')),
  payload         jsonb not null default '{}',
  attempts        int not null default 0,
  next_attempt_at timestamptz not null default now(),
  last_error      text,
  done_at         timestamptz,
  dead_at         timestamptz,
  created_at      timestamptz not null default now()
);
create index outbox_pending on outbox(next_attempt_at) where done_at is null and dead_at is null;

-- Snapshot'ın kaynağı. high_water_seq projection'ın gerçekten işlediği son seq'tir,
-- event log'un sonu değil (Ek A).
create table project_projection (
  project_id      uuid primary key references projects(id) on delete cascade,
  workspace_id    uuid not null,
  high_water_seq  bigint not null default 0,
  state           jsonb not null default '{}',
  updated_at      timestamptz not null default now()
);

create table work_item_projection (
  workspace_id    uuid not null,
  project_id      uuid not null,
  work_item_id    text not null,
  status          text not null,
  holder_actor_id text,
  last_event_seq  bigint not null,
  primary key (project_id, work_item_id)
);

create table evidence_links (
  workspace_id uuid not null,
  project_id   uuid not null,
  ref          text not null,
  kind         text not null check (kind in ('pr','commit','ci_run','build','beta_group','session','note')),
  label        text not null,
  url          text,
  metadata     jsonb not null default '{}',
  created_at   timestamptz not null default now(),
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  primary key (project_id, ref)
);

create table decisions (
  id              uuid primary key default gen_random_uuid(),
  workspace_id    uuid not null,
  project_id      uuid not null,
  source_ref      text not null,
  work_item_id    text,
  question        text not null,
  recommendation  text not null,
  impact          text,
  pending_step    text,
  basis           text,
  options         jsonb not null,
  status          text not null default 'open'
                  check (status in ('open','recorded','forwarded','applied','expired')),
  version         int not null default 1,
  chosen_option   text,
  chosen_by       uuid,
  requested_seq   bigint not null,
  recorded_at     timestamptz,
  forwarded_at    timestamptz,
  applied_at      timestamptz,
  expires_at      timestamptz,
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  unique (project_id, source_ref)
);

-- Kararın audit'i. Aynı Idempotency-Key ikinci kez gelirse yeni satır yazılmaz,
-- ilk yanıt döner (çift dokunma, iki cihaz).
create table decision_responses (
  id              bigserial primary key,
  decision_id     uuid not null references decisions(id) on delete cascade,
  user_id         uuid not null,
  idempotency_key text not null,
  option_id       text not null,
  response_status int not null,
  response_body   jsonb not null,
  created_at      timestamptz not null default now(),
  unique (decision_id, user_id, idempotency_key)
);

create table demos (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null,
  project_id     uuid not null,
  source_ref     text not null,
  work_item_id   text,
  what_changed   text not null,
  test_steps     text not null,
  build_ref      text,
  pr_ref         text,
  -- Kabul yalnız iş durumunu değiştirir; hiçbir aşamada yayın tetiklemez (Ek A).
  status         text not null default 'ready' check (status in ('ready','accepted','revision_requested')),
  version        int not null default 1,
  decided_by     uuid,
  decided_at     timestamptz,
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  unique (project_id, source_ref)
);

create table device_subscriptions (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null,
  workspace_id     uuid not null,
  project_id       uuid not null,
  device_id        text not null,
  platform         text not null check (platform in ('ios','android','web')),
  push_token       text,
  -- Varsayılan yalnız karar ve demo (§08). Kritik hata isteğe bağlı.
  notify_decisions boolean not null default true,
  notify_demos     boolean not null default true,
  notify_failures  boolean not null default false,
  quiet_start      time,
  quiet_end        time,
  created_at       timestamptz not null default now(),
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  unique (user_id, project_id, device_id)
);

-- İki ayrı ilerleme (§08): alındı (synced) ve görüldü (viewed). Pilot cihaz bazlı.
create table user_project_playback (
  user_id         uuid not null,
  workspace_id    uuid not null,
  project_id      uuid not null,
  device_id       text not null,
  last_synced_seq bigint not null default 0,
  last_viewed_seq bigint not null default 0,
  updated_at      timestamptz not null default now(),
  foreign key (workspace_id, project_id) references projects(workspace_id, id) on delete cascade,
  primary key (user_id, project_id, device_id),
  check (last_viewed_seq <= last_synced_seq)
);

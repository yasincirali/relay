-- P2/P3 (2 Aralık 2026). Yalnız ekleme: 0001'deki sütun ve kısıtlar değişmez, yeni olanlar isteğe bağlı.

-- Apple doğrulaması Relay'in kendi okuduğu ayrı kaynaktır (CI manifesti beyandır, Apple API kanıttır, §06).
-- Codex MVP'de link + PR eşlemesi (§06) ikinci kaynak olarak codex_link köprüsüyle gelir; tür 0001'de vardı.
alter table integrations drop constraint integrations_kind_check;
alter table integrations add constraint integrations_kind_check
  check (kind in ('github','claude_bridge','ci_manifest','codex_link','relay','apple'));

-- Hangi beta grubunun "teste hazır" sayılacağı projeye bağlıdır; CI'ın söylediği grup adı kanıt değildir.
alter table projects add column apple_app_id text;
alter table projects add column apple_beta_group_id text;

-- Bildirim (§08): web push aboneliği push_token içinde JSON (endpoint + p256dh + auth) olarak durur.
-- Kilit ekranında PR/başlık varsayılan gizli; saat dilimi sessiz saatler için.
alter table device_subscriptions add column hide_details boolean not null default true;
alter table device_subscriptions add column time_zone text not null default 'Europe/Istanbul';
alter table device_subscriptions add column enabled boolean not null default false;
alter table device_subscriptions add column last_error text;
alter table device_subscriptions add column updated_at timestamptz not null default now();

-- Bildirim imleci: hangi olaya kadar bildirim kararı verildi. Sessiz saatte atlanan olay geri gelmez;
-- uygulama açılınca catch-up zaten gösterir (§08 "push gecikse de catch-up sağlam").
create table notify_cursor (
  project_id   uuid primary key references projects(id) on delete cascade,
  last_seq     bigint not null default 0,
  updated_at   timestamptz not null default now()
);

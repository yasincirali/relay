-- Onayla eşleştirme (yasin 2026-12-04, akış A): yapay zekâ istemcisi anahtar kopyalamadan bağlanır.
-- İstemci kimliği = istemcinin kendi hesap kimliğinden türeyen hash (hook gönderir, sunucu bir kez daha hash'ler).
-- Gizli bir şifre değildir: onaydan sonra bilen biri sahte karakter ekleyebilir, hiçbir veri okuyamaz (kabul edildi).
-- Onaysız istemcinin olayı yazılmaz; yalnız burada 'pending' satırı olur. Onay bir claude_bridge entegrasyonu açar.
create table bridge_clients (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null references workspaces(id) on delete cascade,
  client_hash    bytea not null,
  label          text not null,
  last_repo      text,
  status         text not null default 'pending' check (status in ('pending','approved','revoked')),
  integration_id uuid references integrations(id) on delete set null,
  first_seen     timestamptz not null default now(),
  last_seen      timestamptz not null default now(),
  unique (workspace_id, client_hash)
);

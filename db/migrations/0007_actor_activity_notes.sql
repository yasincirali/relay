-- Ofiste canlı iş ve araya girme (yasin 2026-12-04): thread'in o anki aracı/dosyası ve kendi tek satırlık notu
-- actors satırında durur (olay değildir, olay günlüğünü şişirmez; her yeni değer eskisinin yerine geçer).
-- Konuşma metni, komut metni ve dosya içeriği gelmez: yalnız araç adı, repo içi dosya yolu, komutun ilk sözcüğü,
-- son commit başlığı ve thread'in bilerek yazdığı not (seçenek B).
alter table actors add column activity jsonb;
alter table actors add column activity_at timestamptz;

-- Sahibin thread'e notu: köprü bir sonraki adımda alır, thread'e iletir. "İletildi" ≠ "uygulandı".
create table owner_notes (
  id           uuid primary key default gen_random_uuid(),
  project_id   uuid not null references projects(id) on delete cascade,
  actor_key    text not null,
  body         text not null check (length(body) between 1 and 1000),
  created_by   uuid not null,
  created_at   timestamptz not null default now(),
  delivered_at timestamptz
);
create index owner_notes_pending on owner_notes(project_id, actor_key) where delivered_at is null;

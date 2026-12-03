-- GitHub ile giriş (yasin 2026-12-04, akış A): erişim anahtarı kopyalanmaz.
-- Kimlik eşlemesi: GitHub kullanıcı id'si (sabit; login adı değişebilir) → Relay kullanıcısı.
create table user_identities (
  provider    text not null,
  external_id text not null,
  user_id     uuid not null,
  login       text,
  created_at  timestamptz not null default now(),
  primary key (provider, external_id)
);

-- Pano'da görünmesin diye gizlenen proje; olaylar yine yazılır, yalnız görünüm.
alter table projects add column hidden boolean not null default false;

-- GitHub dönüşünden uygulamaya tek kullanımlık kod: oturum anahtarı adres çubuğuna/loglara girmez.
create table login_codes (
  code_hash  bytea primary key,
  user_id    uuid not null,
  expires_at timestamptz not null
);

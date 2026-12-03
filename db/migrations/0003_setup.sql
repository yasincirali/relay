-- Tek tıkla kurulum (3 Aralık 2026, yasin: "bunları sen yap"). Yalnız ekleme.
-- Sunucunun kendi ayarları: GitHub App'in webhook secret'ı manifest akışında GitHub'dan gelir, ortam değişkenine
-- elle girilmesin diye burada durur. App özel anahtarı yalnız kurulum bitene dek tutulur, sonra silinir.
create table relay_settings (
  key         text primary key,
  value       text not null,
  updated_at  timestamptz not null default now()
);

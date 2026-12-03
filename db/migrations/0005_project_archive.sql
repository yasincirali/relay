-- Uygulamadan repo kaldırma (yasin 2026-12-04): proje silinmez, arşivlenir.
-- Olay geçmişi ekleme-yalnız kalır (olay düzenlenmez); arşivli proje listede görünmez,
-- kaynakları 'removed' olur ve yeni olay yazılmaz. Repo GitHub'dan yeniden eklenirse proje geri gelir.
alter table projects add column archived_at timestamptz;

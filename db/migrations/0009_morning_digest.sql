-- Sabah özeti (tur 10, 2026-12-07): gece çalışan ajanın işi sabah 08:00'de tek bildirim. Gün sonu özetinden ayrı işaret
-- ki biri ötekini engellemesin.
alter table device_subscriptions add column if not exists last_morning_on date;

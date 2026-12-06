-- Gün sonu özeti (tur 7, 2026-12-06): abonelik başına günde bir kez, kişinin saat diliminde 21:00'den sonra.
-- Hangi yerel gün gönderildi; aynı gün ikinci kez gitmez.
alter table device_subscriptions add column last_digest_on date;

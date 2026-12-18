-- Минимальный размер заявки для беты lbtc-usdt.
--
-- min_size задаётся в базовой валюте пары (LBTC) и проверяется триггером
-- fx_order_price_guard на каждой заявке. Поднимаем минимум с 0.0001 до 20
-- LBTC, чтобы размер минимальной заявки был не меньше минимального вывода
-- LBTC. Комиссии пары при этом не меняются:
--   taker_fees = 0.001  — 0.1% с тейкера (заявка, снимающая ликвидность);
--   maker_fees = 0.0005 — 0.05% с мейкера (лимитная заявка в стакане).
--
-- Скрипт идемпотентен.
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < ops/beta_lbtc_usdt_min_size.sql

BEGIN;

UPDATE pairs
   SET min_size = 20,
       updated_at = now()
 WHERE id = 33
   AND symbol = 'lbtc-usdt'
   AND min_size < 20;

COMMIT;

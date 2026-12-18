-- Минимальный вывод и минимальный размер заявки для LBTC = 20.
--
-- 1) coins.min для LBTC — минимальная сумма вывода LBTC (используется
--    фронтендом и /v2/coins). Поднимаем с 0.1 до 20 LBTC.
-- 2) pairs.min_size для LBTC-пар (lbtc-usdt, lbtc-rvn) задаётся в базовой
--    валюте (LBTC) и проверяется триггером fx_order_price_guard. Поднимаем
--    до 20 LBTC, чтобы минимальная заявка совпадала с минимальным выводом.
--
-- Комиссии пар не меняются: taker_fees = 0.1%, maker_fees = 0.05%.
-- Скрипт идемпотентен.
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < ops/beta_lbtc_min20.sql

BEGIN;

UPDATE coins
   SET min = 20,
       updated_at = now()
 WHERE code = 'LBTC'
   AND min < 20;

UPDATE pairs
   SET min_size = 20,
       updated_at = now()
 WHERE symbol IN ('lbtc-usdt', 'lbtc-rvn')
   AND min_size < 20;

COMMIT;

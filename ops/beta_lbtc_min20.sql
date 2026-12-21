-- Минимальный вывод LBTC = 20.
--
-- coins.min для LBTC — минимальная сумма вывода LBTC (используется
-- фронтендом и /v2/coins). Поднимаем с 0.1 до 20 LBTC.
--
-- ВНИМАНИЕ: pairs.min_size (минимальный торговый размер заявки) этим
-- скриптом НЕ меняется. Ранее он тоже поднимался до 20 LBTC, из-за чего
-- заявки ботов и пользователей стали слишком крупными; торговые минимумы
-- возвращены в ops/beta_lbtc_trade_min_size_restore.sql.
--
-- Скрипт идемпотентен.
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < ops/beta_lbtc_min20.sql

BEGIN;

UPDATE coins
   SET min = 20,
       updated_at = now()
 WHERE code = 'LBTC'
   AND min < 20;

COMMIT;

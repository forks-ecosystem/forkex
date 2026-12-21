-- Возврат рабочих размеров заявок после регрессии «большие ордера».
--
-- Минимальный вывод LBTC=20 (coins.min) остаётся без изменений — это
-- ограничение вывода, а не торговли. Ранее его ошибочно перенесли на
-- pairs.min_size, из-за чего сценарий запуска пар поднимал order_size
-- ботов до 20 LBTC, а human-заявки меньше 20 LBTC отклонялись
-- fx_order_price_guard (SIZE_BELOW_MIN).
--
-- Здесь возвращаем рабочий режим беты (как 19–20 декабря):
--   1) pairs для lbtc-usdt, lbtc-rvn, rvn-usdt:
--        min_size = 0.001, volume = 0.01;
--      для lbtc-rvn сохраняется исходный increment_size 1e-8,
--      для lbtc-usdt/rvn-usdt increment_size = 0.001 (чтобы мелкие
--      заявки 0.001–0.01 были кратны шагу);
--      evr-rvn: volume = 10 (min_size 0.1 и increment_size 1e-8 не трогаем);
--   2) активным bot_configs этих пар — небольшой order_size:
--        lbtc-usdt / lbtc-rvn / rvn-usdt: order_size = 0.01,
--          order_size_min = 0.001, order_size_max = 0.01;
--        evr-rvn: order_size = 10, order_size_min = 0.1, order_size_max = 10;
--   3) updated_at обновляется, чтобы reconciler бота перезапустил активные
--      конфигурации и снял старые крупные заявки.
--
-- Скрипт идемпотентен.
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < ops/beta_lbtc_trade_min_size_restore.sql

BEGIN;

UPDATE pairs
   SET min_size = 0.001,
       increment_size = 0.001,
       volume = 0.01,
       updated_at = now()
 WHERE symbol IN ('lbtc-usdt', 'rvn-usdt');

UPDATE pairs
   SET min_size = 0.001,
       increment_size = 1e-8,
       volume = 0.01,
       updated_at = now()
 WHERE symbol = 'lbtc-rvn';

UPDATE pairs
   SET volume = 10,
       updated_at = now()
 WHERE symbol = 'evr-rvn';

UPDATE bot_configs
   SET parameters = parameters || jsonb_build_object(
           'order_size', 0.01,
           'order_size_min', 0.001,
           'order_size_max', 0.01
       ),
       updated_at = now()
 WHERE is_active = true
   AND parameters->>'symbol' IN ('lbtc-usdt', 'lbtc-rvn', 'rvn-usdt');

UPDATE bot_configs
   SET parameters = parameters || jsonb_build_object(
           'order_size', 10,
           'order_size_min', 0.1,
           'order_size_max', 10
       ),
       updated_at = now()
 WHERE is_active = true
   AND parameters->>'symbol' = 'evr-rvn';

COMMIT;

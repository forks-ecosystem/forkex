-- FX Beta launch: суточные лимиты вывода и предупреждение по USDT.
--
-- Лимит `amount` в transaction_limits трактуется как максимум за последние
-- 24 часа (withdrawalBelowLimit), `monthly_amount = 0` — без отдельного
-- месячного ограничения. Значения подобраны под текущие ончейн-остатки:
--   lbtc — 1000 LBTC/сутки (hot ~5.8k LBTC после sweep депозитов);
--   usdt — 10 USDT/сутки   (hot ~24.8 USDT, комиссия сети 5 USDT);
--   rvn  — 100 RVN/сутки   (hot ~220 RVN).
--
-- Лимиты ставим и tier 1 (тестеры), и tier 4 (админ), чтобы веб-сессия
-- администратора тоже не могла вывести больше без отдельного решения.
--
-- USDT принимается только в Ethereum mainnet, стандарт ERC-20. BSC/BEP20
-- не поддерживается: описание монеты показывается в интерфейсе и служит
-- предупреждением тестерам.
--
-- Скрипт идемпотентен: повторный запуск не создаёт дубликаты.
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < server/db/fx_beta_launch.sql

BEGIN;

INSERT INTO transaction_limits (tier, amount, monthly_amount, currency, limit_currency, type, created_at, updated_at)
SELECT 1, 1000, 0, 'lbtc', 'lbtc', 'withdrawal', NOW(), NOW()
 WHERE NOT EXISTS (
   SELECT 1 FROM transaction_limits
    WHERE tier = 1 AND limit_currency = 'lbtc' AND type = 'withdrawal'
 );
INSERT INTO transaction_limits (tier, amount, monthly_amount, currency, limit_currency, type, created_at, updated_at)
SELECT 1, 10, 0, 'usdt', 'usdt', 'withdrawal', NOW(), NOW()
 WHERE NOT EXISTS (
   SELECT 1 FROM transaction_limits
    WHERE tier = 1 AND limit_currency = 'usdt' AND type = 'withdrawal'
 );
INSERT INTO transaction_limits (tier, amount, monthly_amount, currency, limit_currency, type, created_at, updated_at)
SELECT 1, 100, 0, 'rvn', 'rvn', 'withdrawal', NOW(), NOW()
 WHERE NOT EXISTS (
   SELECT 1 FROM transaction_limits
    WHERE tier = 1 AND limit_currency = 'rvn' AND type = 'withdrawal'
 );

INSERT INTO transaction_limits (tier, amount, monthly_amount, currency, limit_currency, type, created_at, updated_at)
SELECT 4, 1000, 0, 'lbtc', 'lbtc', 'withdrawal', NOW(), NOW()
 WHERE NOT EXISTS (
   SELECT 1 FROM transaction_limits
    WHERE tier = 4 AND limit_currency = 'lbtc' AND type = 'withdrawal'
 );
INSERT INTO transaction_limits (tier, amount, monthly_amount, currency, limit_currency, type, created_at, updated_at)
SELECT 4, 10, 0, 'usdt', 'usdt', 'withdrawal', NOW(), NOW()
 WHERE NOT EXISTS (
   SELECT 1 FROM transaction_limits
    WHERE tier = 4 AND limit_currency = 'usdt' AND type = 'withdrawal'
 );
INSERT INTO transaction_limits (tier, amount, monthly_amount, currency, limit_currency, type, created_at, updated_at)
SELECT 4, 100, 0, 'rvn', 'rvn', 'withdrawal', NOW(), NOW()
 WHERE NOT EXISTS (
   SELECT 1 FROM transaction_limits
    WHERE tier = 4 AND limit_currency = 'rvn' AND type = 'withdrawal'
 );

UPDATE coins
   SET description = 'USDT (ERC-20, Ethereum mainnet) only. BSC/BEP20 is not supported.',
       updated_at = NOW()
 WHERE symbol = 'usdt';

-- В пилоте участвуют только LBTC, RVN и USDT. По остальным монетам нет
-- ни рынков, ни мониторов депозитов, поэтому скрываем их и запрещаем
-- депозиты/выводы, чтобы тестер не отправил средства в никуда.
-- ETH оставляем в конфигурации (USDT использует сеть eth), но без
-- депозитов/выводов самого ETH.
UPDATE coins
   SET status = false, allow_deposit = false, allow_withdrawal = false, updated_at = NOW()
 WHERE symbol IN ('btc', 'gor', 'kas', 'sol', 'trump', 'trx', 'xht');

UPDATE coins
   SET allow_deposit = false, allow_withdrawal = false, updated_at = NOW()
 WHERE symbol = 'eth';

COMMIT;

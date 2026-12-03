-- FX Beta launch: суточные лимиты вывода и предупреждение по USDT.
--
-- Лимит `amount` в transaction_limits трактуется как максимум за последние
-- 24 часа (withdrawalBelowLimit), `monthly_amount = 0` — без отдельного
-- месячного ограничения. Значения подобраны под текущие ончейн-остатки:
--   lbtc — 1000 LBTC/сутки (hot ~11.3k LBTC после sweep внешнего кошелька);
--   usdt — 10 USDT/сутки   (hot 0 USDT: нужен внешний ввод 20–30 USDT);
--   rvn  — 100 RVN/сутки   (hot ~544.7 RVN после sweep майнингового адреса).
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
       standard = 'ERC20',
       network = 'eth',
       -- Сеть в БД называется `eth`, а старый конфиг HollaEx хранил тариф
       -- под ключом `erc20`. Дублируем тариф под оба имени, чтобы UI
       -- (withdrawal_fees[network]) и API (withdrawal_fees[currency])
       -- показывали и списывали одну и ту же сумму.
       withdrawal_fee = 1,
       withdrawal_fees = jsonb_set(
           jsonb_set(COALESCE(withdrawal_fees, '{}'::jsonb), '{eth}',
                     '{"value": 1, "symbol": "usdt"}'::jsonb),
           '{erc20}', '{"value": 1, "symbol": "usdt"}'::jsonb
       ),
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

-- Уровни маркет-мейкера по lbtc-usdt — 1000 LBTC, поэтому торговый лимит
-- пары должен быть не меньше уровня, иначе UI не даст тестеру взять
-- заявку целиком. Для остальных пар лимиты уже выше уровней ботов.
UPDATE pairs
   SET max_size = 1000, updated_at = NOW()
 WHERE symbol = 'lbtc-usdt' AND max_size < 1000;

COMMIT;

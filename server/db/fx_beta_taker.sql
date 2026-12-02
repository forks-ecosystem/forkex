-- fx_beta_taker.sql
-- Counter-liquidity test bot for the beta market.
--
-- This creates a bot user (beta-taker@forks.life), zero balance rows for every
-- active coin, seeded test funds and three counter_liquidity configs. The bot
-- hits the best bid/ask so the market produces real maker/taker trades and,
-- through fx_candles.sql, live candles.
--
-- Safe to re-run:
--   * the user is matched by email;
--   * balance rows use ON CONFLICT;
--   * funds are seeded only while the balance is still zero;
--   * configs are matched by name and pair id is looked up by symbol.
--
-- Test funds only. Do not point this at a database that holds customer funds
-- unless the seeded amounts are acceptable.
--
-- Apply after fx_candles.sql:
--   psql -U "$DB_USERNAME" -d "$DB_NAME" -v ON_ERROR_STOP=1 \
--        -f server/db/fx_beta_taker.sql

BEGIN;

-- 1. Bot user ---------------------------------------------------------------
-- Copy the password hash from an existing bot so the account can be managed
-- the same way as the other bot users. network_id is filled by
-- fx_users_set_network_id_trg when fx_user_bootstrap.sql is applied.
INSERT INTO users (
    email, password, full_name, username, activated, email_verified,
    verification_level, role, note, meta
)
SELECT
    'beta-taker@forks.life',
    src.password,
    'Beta Taker',
    'beta_taker',
    true,
    true,
    1,
    'bot',
    'Counter-liquidity bot for beta market. Test funds, not a customer.',
    '{"profile":"market_maker","purpose":"beta counter liquidity","role_label":"Beta Taker"}'::jsonb
FROM users src
WHERE src.id = (SELECT MIN(id) FROM users WHERE role = 'bot')
ON CONFLICT (email) DO NOTHING;

-- 2. Balance rows for every active coin -------------------------------------
INSERT INTO balances (user_id, currency, balance, available, locked)
SELECT u.id, c.symbol, 0, 0, 0
FROM users u
CROSS JOIN coins c
WHERE u.email = 'beta-taker@forks.life'
  AND c.active
ON CONFLICT (user_id, currency) DO NOTHING;

-- 3. Seed test funds only when the row is still empty -----------------------
UPDATE balances
SET balance = 10, available = 10, locked = 0, updated_at = NOW()
WHERE user_id = (SELECT id FROM users WHERE email = 'beta-taker@forks.life')
  AND currency = 'lbtc'
  AND balance = 0;

UPDATE balances
SET balance = 1000, available = 1000, locked = 0, updated_at = NOW()
WHERE user_id = (SELECT id FROM users WHERE email = 'beta-taker@forks.life')
  AND currency = 'rvn'
  AND balance = 0;

UPDATE balances
SET balance = 1000, available = 1000, locked = 0, updated_at = NOW()
WHERE user_id = (SELECT id FROM users WHERE email = 'beta-taker@forks.life')
  AND currency = 'usdt'
  AND balance = 0;

-- 4. Counter-liquidity configs ---------------------------------------------
-- order_size and target_base_balance are expressed in the pair's base coin.
INSERT INTO bot_configs (name, bot_user_id, strategy, parameters, is_active)
SELECT
    'LBTC-USDT Counter Liquidity',
    u.id,
    '{"name":"Counter Liquidity","version":"1.0","settings":{"update_rate":60},"code_name":"counter_liquidity"}'::jsonb,
    jsonb_build_object(
        'pair_id', p.id,
        'symbol', p.symbol,
        'order_size', 0.001,
        'trade_probability', 0.5,
        'min_interval_sec', 60,
        'max_interval_sec', 180,
        'buy_probability', 0.5,
        'price_aggressiveness', 0.001,
        'ttl_sec', 300,
        'target_base_balance', 10
    ),
    true
FROM users u
JOIN pairs p ON p.symbol = 'lbtc-usdt'
WHERE u.email = 'beta-taker@forks.life'
  AND NOT EXISTS (
      SELECT 1 FROM bot_configs b WHERE b.name = 'LBTC-USDT Counter Liquidity'
  );

INSERT INTO bot_configs (name, bot_user_id, strategy, parameters, is_active)
SELECT
    'LBTC-RVN Counter Liquidity',
    u.id,
    '{"name":"Counter Liquidity","version":"1.0","settings":{"update_rate":60},"code_name":"counter_liquidity"}'::jsonb,
    jsonb_build_object(
        'pair_id', p.id,
        'symbol', p.symbol,
        'order_size', 0.1,
        'trade_probability', 0.5,
        'min_interval_sec', 60,
        'max_interval_sec', 180,
        'buy_probability', 0.5,
        'price_aggressiveness', 0.001,
        'ttl_sec', 300,
        'target_base_balance', 10
    ),
    true
FROM users u
JOIN pairs p ON p.symbol = 'lbtc-rvn'
WHERE u.email = 'beta-taker@forks.life'
  AND NOT EXISTS (
      SELECT 1 FROM bot_configs b WHERE b.name = 'LBTC-RVN Counter Liquidity'
  );

INSERT INTO bot_configs (name, bot_user_id, strategy, parameters, is_active)
SELECT
    'RVN-USDT Counter Liquidity',
    u.id,
    '{"name":"Counter Liquidity","version":"1.0","settings":{"update_rate":60},"code_name":"counter_liquidity"}'::jsonb,
    jsonb_build_object(
        'pair_id', p.id,
        'symbol', p.symbol,
        'order_size', 1,
        'trade_probability', 0.5,
        'min_interval_sec', 60,
        'max_interval_sec', 180,
        'buy_probability', 0.5,
        'price_aggressiveness', 0.001,
        'ttl_sec', 300,
        'target_base_balance', 1000
    ),
    true
FROM users u
JOIN pairs p ON p.symbol = 'rvn-usdt'
WHERE u.email = 'beta-taker@forks.life'
  AND NOT EXISTS (
      SELECT 1 FROM bot_configs b WHERE b.name = 'RVN-USDT Counter Liquidity'
  );

COMMIT;

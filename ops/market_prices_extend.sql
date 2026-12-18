-- Расширение market_prices до структуры production (forks.life):
-- добавляем 24h-статистику, стакан, метку источника и время обновления
-- статистики. Скрипт идемпотентен.
--
-- Применять:
--   docker exec -i forkex-db psql -U admin -d hollaex < ops/market_prices_extend.sql
--
-- После применения статистику заполняет ops/market_stats_refresh.sql
-- (запускается по cron раз в минуту).

BEGIN;

ALTER TABLE market_prices
    ADD COLUMN IF NOT EXISTS open_24h double precision,
    ADD COLUMN IF NOT EXISTS high_24h double precision,
    ADD COLUMN IF NOT EXISTS low_24h double precision,
    ADD COLUMN IF NOT EXISTS quote_volume_24h double precision,
    ADD COLUMN IF NOT EXISTS trades_24h bigint,
    ADD COLUMN IF NOT EXISTS bid double precision,
    ADD COLUMN IF NOT EXISTS ask double precision,
    ADD COLUMN IF NOT EXISTS source_ts timestamp with time zone,
    ADD COLUMN IF NOT EXISTS stats_updated_at timestamp with time zone;

-- На forks.life volume_24h/change_24h объявлены NOT NULL DEFAULT 0.
UPDATE market_prices SET volume_24h = 0 WHERE volume_24h IS NULL;
UPDATE market_prices SET change_24h = 0 WHERE change_24h IS NULL;

ALTER TABLE market_prices
    ALTER COLUMN volume_24h SET DEFAULT 0,
    ALTER COLUMN volume_24h SET NOT NULL,
    ALTER COLUMN change_24h SET DEFAULT 0,
    ALTER COLUMN change_24h SET NOT NULL;

COMMENT ON COLUMN market_prices.volume_24h IS '24h traded volume in base asset (from price source)';
COMMENT ON COLUMN market_prices.change_24h IS '24h price change in percent (e.g. 3.79 = +3.79%)';
COMMENT ON COLUMN market_prices.open_24h IS '24h open price (first trade in window / source open)';
COMMENT ON COLUMN market_prices.high_24h IS '24h high price';
COMMENT ON COLUMN market_prices.low_24h IS '24h low price';
COMMENT ON COLUMN market_prices.quote_volume_24h IS '24h traded volume in quote asset (e.g. USDT/LBTC)';
COMMENT ON COLUMN market_prices.trades_24h IS '24h trade count when provided by source';
COMMENT ON COLUMN market_prices.bid IS 'Best bid when provided by source';
COMMENT ON COLUMN market_prices.ask IS 'Best ask when provided by source';
COMMENT ON COLUMN market_prices.source_ts IS 'Timestamp of the source ticker (last trade / provider close time)';
COMMENT ON COLUMN market_prices.stats_updated_at IS 'When 24h stats were last refreshed by market-stats-sync';

CREATE INDEX IF NOT EXISTS idx_market_prices_updated_at
    ON market_prices (updated_at DESC);

COMMIT;

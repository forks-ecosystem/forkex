-- Пересчёт 24h-статистики market_prices по локальным сделкам и стакану.
-- Аналог production-скрипта market-stats-sync: обновляет только поля
-- статистики и stats_updated_at, не трогая price/source/updated_at/pair_id,
-- чтобы не конфликтовать с price-oracle и кросс-бриджем lbtc-rvn.
--
-- Запускать по cron раз в минуту:
--   docker exec -i forkex-db psql -U admin -d hollaex < ops/market_stats_refresh.sql
--
-- change_24h хранится в процентах (3.79 = +3.79%), как на forks.life.
-- Если за 24ч сделок нет, open/high/low/bid/ask берутся по текущей цене
-- market_prices.price (свежая котировка оракула/static), а объём и изменение
-- равны нулю. Скрипт идемпотентен.

BEGIN;

WITH trades_24h AS (
    SELECT
        symbol,
        count(*)::bigint AS trades_24h,
        sum(size)::double precision AS volume_24h,
        sum(size * price)::double precision AS quote_volume_24h,
        max(price)::double precision AS high_24h,
        min(price)::double precision AS low_24h,
        (array_agg(price ORDER BY timestamp ASC, id ASC))[1]::double precision AS open_24h,
        (array_agg(price ORDER BY timestamp DESC, id DESC))[1]::double precision AS last_24h,
        max(timestamp) AS last_ts
    FROM trades
    WHERE timestamp >= now() - interval '24 hours'
    GROUP BY symbol
),
book AS (
    SELECT
        pair_id,
        max(price) FILTER (WHERE side = 'buy')::double precision AS bid,
        min(price) FILTER (WHERE side = 'sell')::double precision AS ask
    FROM orders
    WHERE status IN ('open', 'partially-filled', 'filling')
    GROUP BY pair_id
),
calc AS (
    SELECT
        mp.symbol,
        COALESCE(t.volume_24h, 0) AS volume_24h,
        CASE
            WHEN t.open_24h IS NOT NULL
             AND t.open_24h > 0
             AND t.last_24h IS NOT NULL
            THEN ((t.last_24h - t.open_24h) / t.open_24h) * 100
            ELSE 0
        END AS change_24h,
        COALESCE(t.open_24h, mp.price) AS open_24h,
        COALESCE(t.high_24h, mp.price) AS high_24h,
        COALESCE(t.low_24h, mp.price) AS low_24h,
        COALESCE(t.quote_volume_24h, 0) AS quote_volume_24h,
        COALESCE(t.trades_24h, 0) AS trades_24h,
        COALESCE(b.bid, mp.price) AS bid,
        COALESCE(b.ask, mp.price) AS ask,
        COALESCE(t.last_ts, mp.updated_at, now()) AS source_ts,
        now() AS stats_updated_at
    FROM market_prices mp
    LEFT JOIN trades_24h t ON t.symbol = mp.symbol
    LEFT JOIN pairs p ON p.symbol = mp.symbol
    LEFT JOIN book b ON b.pair_id = COALESCE(mp.pair_id, p.id)
)
UPDATE market_prices mp
   SET volume_24h = c.volume_24h,
       change_24h = c.change_24h,
       open_24h = c.open_24h,
       high_24h = c.high_24h,
       low_24h = c.low_24h,
       quote_volume_24h = c.quote_volume_24h,
       trades_24h = c.trades_24h,
       bid = c.bid,
       ask = c.ask,
       source_ts = c.source_ts,
       stats_updated_at = c.stats_updated_at
  FROM calc c
 WHERE c.symbol = mp.symbol;

COMMIT;

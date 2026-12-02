-- fx_candles.sql
-- Build OHLCV candles from every trade, for all chart resolutions.
--
-- Before this trigger the only candle writer was the bot's matching engine and
-- it only updated 5m. Trades made through the API (real users, test trades)
-- never reached the candles table, so charts stayed empty/stale.
--
-- Apply: psql -U admin -d hollaex -f fx_candles.sql
-- The backfill at the end is idempotent: it only inserts missing buckets.

BEGIN;

CREATE OR REPLACE FUNCTION fx_trades_upsert_candles() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    tf record;
    bucket bigint;
BEGIN
    IF NEW.pair_id IS NULL OR NEW.price IS NULL OR NEW.size IS NULL THEN
        RETURN NEW;
    END IF;

    FOR tf IN
        SELECT * FROM (VALUES
            ('1m',  60::bigint),
            ('5m',  300::bigint),
            ('15m', 900::bigint),
            ('30m', 1800::bigint),
            ('1h',  3600::bigint),
            ('2h',  7200::bigint),
            ('4h',  14400::bigint),
            ('1d',  86400::bigint),
            ('1w',  604800::bigint)
        ) AS v(name, secs)
    LOOP
        bucket := floor(
            extract(epoch FROM COALESCE(NEW.created_at, NEW.timestamp, NOW())) / tf.secs
        )::bigint * tf.secs;

        INSERT INTO candles (pair_id, timeframe, timestamp, open, high, low, close, volume)
        VALUES (NEW.pair_id, tf.name, bucket, NEW.price, NEW.price, NEW.price, NEW.price, NEW.size)
        ON CONFLICT (pair_id, timeframe, timestamp) DO UPDATE
            SET high   = GREATEST(candles.high, EXCLUDED.high),
                low    = LEAST(candles.low, EXCLUDED.low),
                close  = EXCLUDED.close,
                volume = candles.volume + EXCLUDED.volume;
    END LOOP;

    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS fx_trades_upsert_candles_trg ON trades;
CREATE TRIGGER fx_trades_upsert_candles_trg
    AFTER INSERT ON trades
    FOR EACH ROW
    EXECUTE FUNCTION fx_trades_upsert_candles();

-- Backfill existing trades into missing candle buckets. Existing rows are
-- left untouched to avoid counting old synthetic candles twice.
DO $$
DECLARE
    tf record;
BEGIN
    FOR tf IN
        SELECT * FROM (VALUES
            ('1m',  60::bigint),
            ('5m',  300::bigint),
            ('15m', 900::bigint),
            ('30m', 1800::bigint),
            ('1h',  3600::bigint),
            ('2h',  7200::bigint),
            ('4h',  14400::bigint),
            ('1d',  86400::bigint),
            ('1w',  604800::bigint)
        ) AS v(name, secs)
    LOOP
        INSERT INTO candles (pair_id, timeframe, timestamp, open, high, low, close, volume)
        SELECT
            t.pair_id,
            tf.name,
            floor(extract(epoch FROM COALESCE(t.created_at, t.timestamp, NOW())) / tf.secs)::bigint * tf.secs AS bucket,
            (array_agg(t.price ORDER BY COALESCE(t.created_at, t.timestamp) ASC))[1] AS open,
            MAX(t.price) AS high,
            MIN(t.price) AS low,
            (array_agg(t.price ORDER BY COALESCE(t.created_at, t.timestamp) DESC))[1] AS close,
            SUM(t.size) AS volume
        FROM trades t
        WHERE t.pair_id IS NOT NULL
          AND t.price IS NOT NULL
          AND t.size IS NOT NULL
        GROUP BY t.pair_id,
                 floor(extract(epoch FROM COALESCE(t.created_at, t.timestamp, NOW())) / tf.secs)::bigint * tf.secs
        ON CONFLICT (pair_id, timeframe, timestamp) DO NOTHING;
    END LOOP;
END $$;

COMMIT;

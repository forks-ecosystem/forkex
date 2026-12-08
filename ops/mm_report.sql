-- Отчёт по маркет-мейкеру: что бот купил/продал, сколько заплатил комиссий,
-- какая у него сейчас позиция и как она оценена по якорной цене.
-- Читает только данные, ничего не меняет. Запускается по cron раз в день.

WITH bot_trades AS (
    SELECT
        tr.pair_id,
        tr.size,
        tr.price,
        CASE
            WHEN tr.maker_id IN (100, 101, 102) THEN tr.maker_id
            ELSE tr.taker_id
        END AS bot_id,
        CASE
            WHEN tr.maker_id IN (100, 101, 102)
                THEN CASE WHEN tr.side = 'buy' THEN 'sell' ELSE 'buy' END
            ELSE tr.side
        END AS bot_side,
        CASE
            WHEN tr.maker_id IN (100, 101, 102) THEN tr.maker_fee
            ELSE tr.taker_fee
        END AS bot_fee,
        tr.timestamp
    FROM trades tr
    WHERE tr.maker_id IN (100, 101, 102) OR tr.taker_id IN (100, 101, 102)
)
SELECT
    p.symbol,
    bt.bot_id,
    round(coalesce(sum(bt.size) FILTER (WHERE bt.bot_side = 'buy'), 0)::numeric, 8)  AS bought,
    round(coalesce(sum(bt.size * bt.price) FILTER (WHERE bt.bot_side = 'buy'), 0)::numeric, 10) AS spent_quote,
    round(coalesce(sum(bt.size) FILTER (WHERE bt.bot_side = 'sell'), 0)::numeric, 8) AS sold,
    round(coalesce(sum(bt.size * bt.price) FILTER (WHERE bt.bot_side = 'sell'), 0)::numeric, 10) AS received_quote,
    round(coalesce(sum(bt.bot_fee), 0)::numeric, 10) AS fees_quote,
    round((coalesce(sum(bt.size) FILTER (WHERE bt.bot_side = 'buy'), 0)
         - coalesce(sum(bt.size) FILTER (WHERE bt.bot_side = 'sell'), 0))::numeric, 8) AS inventory_delta,
    round((coalesce(sum(bt.size * bt.price) FILTER (WHERE bt.bot_side = 'sell'), 0)
         - coalesce(sum(bt.size * bt.price) FILTER (WHERE bt.bot_side = 'buy'), 0))::numeric, 10) AS cash_delta,
    round(((coalesce(sum(bt.size * bt.price) FILTER (WHERE bt.bot_side = 'sell'), 0)
          - coalesce(sum(bt.size * bt.price) FILTER (WHERE bt.bot_side = 'buy'), 0))
         + (coalesce(sum(bt.size) FILTER (WHERE bt.bot_side = 'buy'), 0)
          - coalesce(sum(bt.size) FILTER (WHERE bt.bot_side = 'sell'), 0)) * p.price_target)::numeric, 10) AS mtm_quote,
    round(p.price_target::numeric, 10) AS anchor,
    max(bt.timestamp) AS last_bot_trade
FROM bot_trades bt
JOIN pairs p ON p.id = bt.pair_id
GROUP BY p.symbol, p.price_target, bt.bot_id
ORDER BY p.symbol, bt.bot_id;

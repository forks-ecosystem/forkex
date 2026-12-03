#!/usr/bin/env bash
# Verify the beta market after deploying the trading fix.
#
# Run from the repository root:
#   ./scripts/verify-beta-market.sh
#
# Expected:
#   * every pair has bids/asks and uncrossed = t;
#   * new trades appear within a few minutes;
#   * 1m/5m candles are fresh;
#   * the taker keeps test balances;
#   * the lock drift query returns no rows.
set -euo pipefail

COMPOSE="${COMPOSE:-docker compose}"

cd "$(dirname "$0")/.."

$COMPOSE exec -T postgres sh -c \
  'psql -U "$DB_USERNAME" -d "$DB_NAME" -v ON_ERROR_STOP=1' <<'SQL'
\pset pager off

\echo '== books =='
SELECT p.symbol,
       count(*) FILTER (WHERE o.side = 'buy')  AS bids,
       count(*) FILTER (WHERE o.side = 'sell') AS asks,
       max(o.price) FILTER (WHERE o.side = 'buy')  AS best_bid,
       min(o.price) FILTER (WHERE o.side = 'sell') AS best_ask,
       (max(o.price) FILTER (WHERE o.side = 'buy')
        < min(o.price) FILTER (WHERE o.side = 'sell')) AS uncrossed
FROM pairs p
LEFT JOIN orders o
       ON o.pair_id = p.id
      AND o.status IN ('open', 'partially-filled')
WHERE p.symbol IN ('lbtc-usdt', 'lbtc-rvn', 'rvn-usdt')
GROUP BY p.symbol
ORDER BY p.symbol;

\echo '== trades, last 30 minutes =='
SELECT symbol, count(*) AS trades, max(timestamp) AS last_trade
FROM trades
WHERE timestamp > NOW() - INTERVAL '30 minutes'
GROUP BY symbol
ORDER BY symbol;

\echo '== candles, last 15 minutes =='
SELECT p.symbol, c.timeframe, count(*) AS n,
       to_timestamp(max(c.timestamp)) AS last_candle
FROM candles c
JOIN pairs p ON p.id = c.pair_id
WHERE p.symbol IN ('lbtc-usdt', 'lbtc-rvn', 'rvn-usdt')
  AND c.timeframe IN ('1m', '5m', '15m', '1h', '1d')
  AND c.timestamp > EXTRACT(EPOCH FROM NOW() - INTERVAL '15 minutes')
GROUP BY p.symbol, c.timeframe
ORDER BY p.symbol, c.timeframe;

\echo '== taker test balances =='
SELECT b.currency, b.balance, b.available, b.locked
FROM balances b
JOIN users u ON u.id = b.user_id
WHERE u.email = 'beta-taker@forks.life'
  AND b.currency IN ('lbtc', 'rvn', 'usdt')
ORDER BY b.currency;

\echo '== lock reconciler =='
SELECT 'fx_apply_locks functions: ' || count(*) FROM pg_proc WHERE proname = 'fx_apply_locks';
SELECT 'fx_order_locks views: ' || count(*) FROM pg_views WHERE viewname = 'fx_order_locks';

\echo '== lock drift (expected: no rows) =='
SELECT b.user_id, b.currency, b.balance, b.available, b.locked,
       b.available + b.locked - b.balance AS drift
FROM balances b
WHERE abs(b.available + b.locked - b.balance) > 1e-9
ORDER BY b.user_id, b.currency
LIMIT 20;
SQL

if [ -f .env ]; then
  DOMAIN="$(grep -E '^DOMAIN=' .env | head -1 | cut -d= -f2- | tr -d '\r' || true)"
  if [ -n "${DOMAIN:-}" ]; then
    echo "== public API =="
    if curl -fsS --max-time 10 "https://${DOMAIN}/v2/health" >/dev/null; then
      echo "health: OK"
    else
      echo "health: FAILED (check nginx/DNS from this host)"
    fi
    now="$(date -u +%s)"
    from="$((now - 7200))"
    for pair in lbtc-usdt lbtc-rvn rvn-usdt; do
      points="$(curl -fsS --max-time 10 \
        "https://${DOMAIN}/v2/chart?symbol=${pair}&resolution=1m&from=${from}&to=${now}" \
        | grep -o '"time"' | wc -l || true)"
      echo "${pair} /v2/chart 1m points: ${points}"
    done
  fi
fi

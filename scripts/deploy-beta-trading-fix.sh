#!/usr/bin/env bash
# Deploy the beta trading fix on a ForkEX host.
#
# The host must already have a working ForkEX stack (compose project, .env and
# the external forkex-network) and access to the GitHub repository.
#
# Run from the repository root:
#   ./scripts/deploy-beta-trading-fix.sh
#
# The script refuses to run on a dirty working tree: back up or stash local
# changes first. Re-running is safe: the SQL scripts are idempotent and the
# containers are recreated from the freshly built images.
set -euo pipefail

BRANCH="${BRANCH:-beta-trading-fix}"
REMOTE="${REMOTE:-origin}"
COMPOSE="${COMPOSE:-docker compose}"

cd "$(dirname "$0")/.."

echo "== 1/5 repository =="
if [ -n "$(git status --porcelain)" ]; then
  echo "ERROR: working tree is dirty; commit or stash local changes first." >&2
  git status --short >&2
  exit 1
fi
git fetch "$REMOTE"
if git rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null; then
  ahead="$(git rev-list --count "$REMOTE/$BRANCH..$BRANCH")"
  if [ "$ahead" -gt 0 ]; then
    echo "ERROR: local branch $BRANCH has $ahead commit(s) not on $REMOTE/$BRANCH." >&2
    echo "       Back them up before deploying; refusing to overwrite." >&2
    exit 1
  fi
fi
git checkout -B "$BRANCH" "$REMOTE/$BRANCH"
git log --oneline -1

echo "== 2/5 database =="
for f in \
  server/db/fx_user_bootstrap.sql \
  server/db/fx_candles.sql \
  server/db/fx_beta_taker.sql
do
  echo "-- applying $f"
  $COMPOSE exec -T postgres sh -c \
    'psql -U "$DB_USERNAME" -d "$DB_NAME" -v ON_ERROR_STOP=1' < "$f"
done

echo "== lock reconciler =="
if systemctl list-unit-files 2>/dev/null | grep -q '^fx-reconcile-locks.timer'; then
  if systemctl is-active --quiet fx-reconcile-locks.timer; then
    echo "fx-reconcile-locks.timer: active"
  else
    echo "WARN: fx-reconcile-locks.timer exists but is not active" >&2
  fi
else
  echo "WARN: fx-reconcile-locks.timer is not installed;" >&2
  echo "      balances.locked will not reconcile after trades." >&2
fi

echo "== 3/5 images =="
$COMPOSE build api bot

echo "== 4/5 restart =="
$COMPOSE up -d --force-recreate api bot
if docker ps --format '{{.Names}}' | grep -qx forkex-nginx; then
  docker exec forkex-nginx nginx -s reload
fi
if docker ps --format '{{.Names}}' | grep -qx forkex-ws; then
  docker restart forkex-ws
fi

echo "== 5/5 checks =="
$COMPOSE exec -T postgres sh -c \
  'psql -U "$DB_USERNAME" -d "$DB_NAME" -v ON_ERROR_STOP=1 -At' <<'SQL'
SELECT 'beta-taker user: ' || count(*) FROM users WHERE email = 'beta-taker@forks.life';
SELECT 'taker configs: ' || count(*) FROM bot_configs WHERE strategy->>'code_name' = 'counter_liquidity';
SELECT 'candle trigger: ' || count(*) FROM pg_trigger WHERE tgname = 'fx_trades_upsert_candles_trg';
SELECT 'fx_apply_locks: ' || count(*) FROM pg_proc WHERE proname = 'fx_apply_locks';
SELECT 'fx_order_locks view: ' || count(*) FROM pg_views WHERE viewname = 'fx_order_locks';
SELECT 'pairs: ' || COALESCE(string_agg(symbol, ', ' ORDER BY symbol), '(none)') FROM pairs WHERE symbol IN ('lbtc-usdt','lbtc-rvn','rvn-usdt');

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM users WHERE email = 'beta-taker@forks.life') THEN
    RAISE EXCEPTION 'beta-taker user missing: create a bot user before running this script';
  END IF;
  IF (SELECT count(*) FROM bot_configs WHERE strategy->>'code_name' = 'counter_liquidity') < 3 THEN
    RAISE EXCEPTION 'expected 3 counter_liquidity configs';
  END IF;
  IF (SELECT count(*) FROM pairs WHERE symbol IN ('lbtc-usdt','lbtc-rvn','rvn-usdt')) < 3 THEN
    RAISE EXCEPTION 'expected pairs lbtc-usdt, lbtc-rvn and rvn-usdt';
  END IF;
END $$;
SQL

$COMPOSE ps api bot

cat <<'EOF'

Deployed. Wait 2-3 minutes for the first bot cycle and taker trades, then run:
  ./scripts/verify-beta-market.sh
EOF

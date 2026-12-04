#!/bin/sh
# Обновляет tmp/chainstate.json для дашборда legacycoin-suite.
# Suite — stratum-клиент, собственного chain state у него нет, поэтому
# высоту и хеш лучшего блока берём у локальной ноды LegacyCoin.
set -eu

CLI=${LEGACYCOIN_CLI:-/home/coin/go/bin/legacycoin-cli}
DATADIR=${LEGACYCOIN_DATADIR:-/home/coin/.legacycoin}
OUT=${SUITE_CHAINSTATE:-/var/lib/forkex/legacycoin-suite/chainstate.json}

height=$("$CLI" -datadir="$DATADIR" getblockcount \
	| python3 -c 'import json,sys; print(json.load(sys.stdin)["result"])')
hash=$("$CLI" -datadir="$DATADIR" getblockhash "$height" \
	| python3 -c 'import json,sys; print(json.load(sys.stdin)["result"])')

# Пишем атомарно: suite читает файл каждые 8 секунд и не должен увидеть
# недописанный JSON.
tmp="${OUT}.tmp.$$"
printf '{"height":%s,"hash":"%s"}\n' "$height" "$hash" > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$OUT"

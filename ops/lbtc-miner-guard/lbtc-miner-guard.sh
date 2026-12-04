#!/bin/bash
# Поднимает встроенный CPU-майнер LBTC, если он остановлен.
#
# Адрес вознаграждения LhGM1ZK7... лежит в кошельке `withdrawal`. Автостарт
# ноды (mining_auto_start) запускает майнер в контексте кошелька по умолчанию,
# который этим адресом не владеет, поэтому после перезагрузки майнер остаётся
# выключенным и блоки LBTC не производятся. Guard проверяет статус раз в
# минуту и запускает майнер с правильным кошельком.
#
# Если нода осталась без пиров или адрес не принадлежит кошельку, startminer
# вернёт ошибку. Guard не пытается обойти политику безопасности ноды: он
# просто повторит попытку на следующем тике. Все неудачи пишутся в journal с
# тегом lbtc-miner-guard.
set -u

CLI=/home/coin/go/bin/legacycoin-cli
DATADIR=/home/coin/.legacycoin
WALLET=withdrawal

log() {
  logger -t lbtc-miner-guard -- "$*" 2>/dev/null || true
}

status="$("$CLI" -datadir="$DATADIR" -wallet="$WALLET" getminerstatus 2>/dev/null)" || {
  log "getminerstatus failed; node may be starting"
  exit 0
}

parsed="$(printf '%s' "$status" | python3 -c '
import sys, json
r = json.load(sys.stdin).get("result", {})
print(str(r.get("active_mining", False)).lower())
print(r.get("miner_state", ""))
print(r.get("last_error", ""))
print(r.get("mining_blocked_reason", ""))
' 2>/dev/null)" || {
  log "cannot parse getminerstatus output"
  exit 0
}

active="$(printf '%s' "$parsed" | sed -n '1p')"
state="$(printf '%s' "$parsed" | sed -n '2p')"
last_error="$(printf '%s' "$parsed" | sed -n '3p')"
blocked="$(printf '%s' "$parsed" | sed -n '4p')"

if [ "$active" = "true" ]; then
  exit 0
fi

if out="$("$CLI" -datadir="$DATADIR" -wallet="$WALLET" startminer 2>&1)"; then
  detail="${blocked:-$last_error}"
  log "miner was stopped (${state:-unknown}); startminer issued${detail:+ (previous: $detail)}"
else
  log "startminer failed (${state:-unknown}): $(printf '%s' "$out" | tr '\n' ' ' | head -c 300)"
fi

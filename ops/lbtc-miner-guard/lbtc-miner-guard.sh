#!/bin/bash
# Поднимает встроенный CPU-майнер LBTC, если он остановлен.
#
# Почему это нужно отдельно: адрес вознаграждения лежит в кошельке `mainer`,
# а автостарт ноды (mining_auto_start) запускает майнер в контексте кошелька
# `default`. Тот адресом не владеет, поэтому после перезагрузки майнер
# остаётся выключенным и блоки LBTC не производятся. Guard проверяет статус
# раз в минуту и запускает майнер с правильным кошельком.
#
# Если нода осталась без пиров, startminer вернёт ошибку. Guard не пытается
# обойти политику безопасности ноды: он просто повторит попытку на следующем
# тике, когда пир появится. Все неудачи пишутся в journal с тегом
# lbtc-miner-guard.
set -u

CLI=/home/coin/go/bin/legacycoin-cli
DATADIR=/home/coin/.legacycoin
WALLET=mainer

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
print(r.get("last_error", ""))
' 2>/dev/null)" || {
  log "cannot parse getminerstatus output"
  exit 0
}

active="$(printf '%s' "$parsed" | sed -n '1p')"
last_error="$(printf '%s' "$parsed" | sed -n '2p')"

if [ "$active" != "true" ]; then
  if out="$("$CLI" -datadir="$DATADIR" -wallet="$WALLET" startminer 2>&1)"; then
    log "miner was stopped; startminer issued${last_error:+ (previous error: $last_error)}"
  else
    log "startminer failed: $(printf '%s' "$out" | tr '\n' ' ' | head -c 300)"
  fi
fi

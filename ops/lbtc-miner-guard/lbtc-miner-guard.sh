#!/bin/bash
# Поднимает встроенный CPU-майнер LBTC, если он остановлен.
#
# Почему это нужно отдельно: адрес вознаграждения лежит в кошельке `mainer`,
# а автостарт ноды (mining_auto_start) запускает майнер в контексте кошелька
# `default`. Тот не владеет адресом, поэтому после перезагрузки майнер
# остаётся выключенным и блоки LBTC не производятся. Guard проверяет статус
# раз в минуту и запускает майнер с правильным кошельком.
set -u

CLI=/home/coin/go/bin/legacycoin-cli
DATADIR=/home/coin/.legacycoin
WALLET=mainer

status="$("$CLI" -datadir="$DATADIR" -wallet="$WALLET" getminerstatus 2>/dev/null)" || exit 0

active="$(printf '%s' "$status" | python3 -c \
  'import sys,json; print(str(json.load(sys.stdin).get("result",{}).get("active_mining", False)).lower())' \
  2>/dev/null)" || exit 0

if [ "$active" != "true" ]; then
  "$CLI" -datadir="$DATADIR" -wallet="$WALLET" startminer >/dev/null 2>&1 || true
fi

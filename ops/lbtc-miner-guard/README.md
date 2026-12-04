# LBTC miner guard

Встроенный майнер ноды должен работать постоянно: без новых блоков не
подтверждаются депозиты и выводы LBTC. На этой площадке адрес вознаграждения
(`LdDKdfts...`) лежит в кошельке `mainer`, а `mining_auto_start` в
`legacycoin.conf` запускает майнер в контексте кошелька `default`. Тот адресом
не владеет, поэтому после перезагрузки майнер не стартует, и цепочка встаёт.

Guard проверяет `getminerstatus` раз в минуту и вызывает `startminer` с
`-wallet=mainer`, если майнер остановлен. Это не заменяет исправление
автостарта в ноде, но переживает текущие перезагрузки хоста.

Если нода осталась без пиров, `startminer` вернёт ошибку «node has no peers».
Guard не обходит политику безопасности ноды, а повторяет попытку на следующем
тике; события видны в journal с тегом `lbtc-miner-guard`:

```bash
journalctl -t lbtc-miner-guard --since '1 hour ago'
```

Отдельный контейнер `legacycoin-suite` (пул на `:3002`) держать запущенным не
нужно: его пул застрял на высоте 0 и продолжает жечь CPU на устаревшем
шаблоне, отбирая ядра у майнера ноды. Контейнер остановлен и переведён в
`restart=no`; блоки производит встроенный майнер `legacycoind`.

## Установка

```bash
install -m 755 lbtc-miner-guard.sh /usr/local/bin/lbtc-miner-guard.sh
install -m 644 lbtc-miner-guard.service /etc/systemd/system/
install -m 644 lbtc-miner-guard.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now lbtc-miner-guard.timer
```

## Проверка

```bash
systemctl list-timers lbtc-miner-guard.timer
legacycoin-cli -datadir=/home/coin/.legacycoin -wallet=mainer getminerstatus
```

В статусе должно быть `active_mining: true` и `destination_ok: true`.

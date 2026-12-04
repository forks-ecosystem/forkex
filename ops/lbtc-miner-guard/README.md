# LBTC miner guard

Встроенный майнер ноды должен работать постоянно: без новых блоков не
подтверждаются депозиты и выводы LBTC. На этой площадке адрес вознаграждения
`LhGM1ZK7adjFthXiRQjRXp3ge8w55j8994` лежит в кошельке `withdrawal`, а
`mining_auto_start` в `legacycoin.conf` запускает майнер в контексте кошелька
по умолчанию. Тот адресом не владеет, поэтому после перезагрузки майнер не
стартует, и цепочка встаёт.

Guard проверяет `getminerstatus` раз в минуту и вызывает `startminer` с
`-wallet=withdrawal`, если майнер остановлен. Это не заменяет исправление
автостарта в ноде, но переживает текущие перезагрузки хоста.

Если нода осталась без пиров или адрес не принадлежит кошельку, `startminer`
вернёт ошибку. Guard не обходит политику безопасности ноды, а повторяет
попытку на следующем тике; события видны в journal с тегом
`lbtc-miner-guard`:

```bash
journalctl -t lbtc-miner-guard --since '1 hour ago'
```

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
legacycoin-cli -datadir=/home/coin/.legacycoin -wallet=withdrawal getminerstatus
```

В статусе должно быть `miner_state: running`, `active_mining: true`,
`mining_safety_state: safe`, `destination_ok: true`, `unsafe_override: false`.

## Дашборд legacycoin-suite

`legacycoin-suite` — stratum-клиент и не хранит собственный chain state.
Дашборд на `:3002` читает высоту из `tmp/chainstate.json`. Файл обновляет
`legacycoin-suite-chainstate.timer` (каждые 10 секунд) из локальной ноды:

```bash
systemctl list-timers legacycoin-suite-chainstate.timer
cat /var/lib/forkex/legacycoin-suite/chainstate.json
```

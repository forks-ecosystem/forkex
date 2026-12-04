# legacycoin-suite chainstate

`legacycoin-suite` — stratum-клиент и не хранит собственный chain state.
Дашборд на `:3002` читает высоту из `tmp/chainstate.json`, который смонтирован
из `/var/lib/forkex/legacycoin-suite`. Если файла нет, дашборд показывает
`height: 0`, хотя нода и пиры уже синхронизированы.

Скрипт берёт `getblockcount` и `getblockhash` у локальной ноды и атомарно
обновляет `chainstate.json`. Таймер запускает его каждые 10 секунд; suite
перечитывает файл каждые 8 секунд.

## Установка

```bash
install -m 755 legacycoin-suite-chainstate.sh /usr/local/bin/
install -m 644 legacycoin-suite-chainstate.service /etc/systemd/system/
install -m 644 legacycoin-suite-chainstate.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now legacycoin-suite-chainstate.timer
```

## Проверка

```bash
systemctl list-timers legacycoin-suite-chainstate.timer
cat /var/lib/forkex/legacycoin-suite/chainstate.json
docker logs --since 30s legacycoin-suite | tail -5
```

В логе suite должно быть `height <текущая высота ноды>`, а не `height 0`.

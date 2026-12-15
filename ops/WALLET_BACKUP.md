# Бэкап кошельков legacycoind

`wallet.json` каждого кошелька `legacycoind` содержит приватные ключи, включая
случайные hybrid-ключи LBTC (ML-DSA-65 + ECDSA), которые не выводятся из seed.
Потеря `wallet.json` означает потерю доступа к средствам на hybrid-адресах,
поэтому бэкап обязателен и хранится отдельно от мнемоники seed.

## Что делает скрипт

`server/scripts/backup-lbtc-wallets.sh` запускается из cron root ежедневно в
03:17:

- копирует `wallet.json` всех кошельков из `/home/coin/.legacycoin` и
  `/home/coin/.legacycoin/wallets/*/` в `/etc/lbtc-ops/wallet-backups`
  (каталог `0700`, файлы `0600`, хранение 14 дней);
- упаковывает копии текущего запуска (и каталог `api/` с ключами
  USDT-депозитов `usdt-customer-key-*.json`, которые монтируются в
  `forkex-api` как `/var/lib/forkex/usdt-keys`, если он есть) в tar.gz,
  шифрует AES-256-CBC (`openssl enc -pbkdf2`) ключом
  `/etc/lbtc-ops/wallet-backup.key` и отправляет по SSH в
  `~/lbtc-wallet-backups` на `forks.life`
  (`0700`, файл `0600`, хранение 14 дней).

Параметры можно переопределить переменными `LBTC_WALLET_SRC`,
`LBTC_WALLET_BACKUP_DIR`, `LBTC_WALLET_BACKUP_DAYS`,
`LBTC_WALLET_OFFSITE_HOST`, `LBTC_WALLET_OFFSITE_DIR`,
`LBTC_WALLET_KEY_FILE`. Пустой `LBTC_WALLET_OFFSITE_HOST` отключает offsite.

## Хранение ключа шифрования

Ключ `/etc/lbtc-ops/wallet-backup.key` (0600) нужен для расшифровки offsite
архива. Его копию необходимо хранить у оператора отдельно от сервера и от
удалённого архива (например, в менеджере паролей или на offline-носителе).
Не пересылайте ключ и `wallet.json` в чат.

Проверка последнего offsite-архива без вывода содержимого:

```bash
LATEST=$(ssh forks.life 'ls -1t ~/lbtc-wallet-backups/lbtc-wallets-*.tar.gz.enc | head -1')
ssh forks.life "cat '$LATEST'" \
  | openssl enc -d -aes-256-cbc -pbkdf2 -pass file:/etc/lbtc-ops/wallet-backup.key \
  | tar -tzf - | sort
```

## Восстановление

1. Остановить `legacycoind` (и `legacycoreagent`, если он обращается к кошельку).
2. Взять локальный файл из `/etc/lbtc-ops/wallet-backups` либо расшифровать
   offsite-архив и распаковать нужный `*-wallet-*.json`.
3. Положить файл как `wallet.json` в соответствующий кошелёк
   `/home/coin/.legacycoin/wallets/<name>/` (или в корень datadir для
   default-wallet), выставить владельца `coin:coin` и права `0644`/`0600` по
   принятой на хосте схеме.
4. Запустить `legacycoind`, проверить `getwalletsummary`, балансы и
   `solvable` для classic/hybrid адресов.

Не удаляйте старые offsite-архивы до проверки свежего и не заменяйте
восстановление из seed: hybrid-ключи в seed не входят.

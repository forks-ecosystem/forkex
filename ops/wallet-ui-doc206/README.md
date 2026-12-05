# wallet.forkex.life: doc206

Self-custody UI `wallet.forkex.life` создаёт адреса через same-origin
`POST /v2/wallet/:symbol`. Nginx проксирует `/v2/` в `wallet-agent:8054`,
агент добавляет `X-Request-From`, `X-Forwarded-For`, `X-Request-Id` и
`X-Agent-Token`, а `server-coin:8053` принимает только локальные вызовы.

После создания адреса UI сохраняет адрес и мнемонику в своей SQLite-базе
`/srv/m-w/ixbase.db` через сниппет `w-symbol11`. Postgres
`wallet_db.system_wallets` пишет только `server-coin`.

## Изменения в SQLite-сниппетах

| Сниппет | Что изменено |
|---------|--------------|
| `w-symbol` (id 51) | В тело запроса `/v2/wallet` добавлен `reveal_mnemonic: true`. Без этого API не отдаёт мнемонику даже `wallet-cold`. |
| `w-wallet-set` (id 171) | Удалён второй writer `system_wallets` из PHP. server-coin — единственный writer. |
| `w-home` (id 4) | Null-guard для `#DD`/`#KN`: панель и drag-handle в разметке закомментированы, старый JS падал с `addEventListener`/`offsetWidth`. |

Приватные поля (`privateKey`, `publicKey`) API не возвращает никогда.
Мнемоника выдаётся только приложению `wallet-cold` и только по явному
`reveal_mnemonic: true`.

## Применение

```bash
python3 /app/forkex/ops/wallet-ui-doc206/patch-wallet-ui.py --dry-run
python3 /app/forkex/ops/wallet-ui-doc206/patch-wallet-ui.py
```

Скрипт идемпотентен, перед записью делает backup
`/srv/m-w/ixbase.db.bak-wallet-ui-<timestamp>` с правами `600`.

Резервные копии ручных правок: `/srv/m-w/ixbase.db.bak-doc206-*`,
`.bak-reveal-*`, `.bak-home-js-*`.

## Проверка

1. Открыть `https://wallet.forkex.life/`, войти, выбрать LBTC.
2. Нажать «Создать кошелёк LBTC».
3. Должна появиться мнемоника (12 слов), затем карточка кошелька с адресом.
4. В Postgres проверить контекст:

```sql
SELECT id, currency, address, user_id, external_user_id,
       server_name, server_ip, request_from, created_at
FROM system_wallets
ORDER BY id DESC
LIMIT 5;
```

Ожидаемо: `server_name = 'forkex-main'`, `request_from = 'wallet-cold'`,
`server_ip = '127.0.0.1'` (запрос пришёл от nginx/agent на этом же хосте),
`external_user_id` — строковый ID пользователя wallet UI.

5. Проверить, что снаружи порты закрыты:

```bash
curl -m 3 http://185.253.219.51:8053/v2/mnemonic   # connection refused
curl -m 3 http://185.253.219.51:8054/healthz        # connection refused
```

6. Проверить, что прямой вызов без заголовков агента отклоняется:

```bash
curl -X POST http://127.0.0.1:8053/v2/wallet/LBTC \
  -H 'Content-Type: application/json' -d '{"user_id":222}'
# 400 missing_header
```

## Замечание

Браузер не получает токен агента: nginx подставляет его из
`/etc/forkex/wallet-agent.wallet-cold.token`. Токен нельзя добавлять в
клиентский JS или отдавать пользователю.

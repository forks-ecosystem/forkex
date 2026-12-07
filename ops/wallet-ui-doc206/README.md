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
| `servercoin-tb-change` (id 904) | Пустой блок заменён на просмотр `wallet_db.system_wallets`: список записей и карточка со всеми атрибутами. Секреты не раскрываются, только флаги `P/K/M`. |
| `wallet-tb-system_wallets` (id 709) | ID записи ведёт в `servercoin-tb-change`, а не в `pgDB-EXP_change`. Значения колонок экранируются (`label` теперь принимает API), превью — 10 символов UTF-8 без разрезания, полное значение — в `title`. |

Приватные поля (`privateKey`, `publicKey`) API не возвращает никогда.
Мнемоника выдаётся только приложению `wallet-cold` и только по явному
`reveal_mnemonic: true`.

## Применение

```bash
python3 /app/forkex/ops/wallet-ui-doc206/patch-wallet-ui.py --dry-run
python3 /app/forkex/ops/wallet-ui-doc206/patch-wallet-ui.py

python3 /app/forkex/ops/wallet-ui-doc206/apply-servercoin-tb-change.py --dry-run
python3 /app/forkex/ops/wallet-ui-doc206/apply-servercoin-tb-change.py
```

Скрипты идемпотентны, перед записью делают backup
`/srv/m-w/ixbase.db.bak-wallet-ui-<timestamp>` и
`/srv/m-w/ixbase.db.bak-servercoin-tb-change-<timestamp>` с правами `600`.
Тело блока хранится в `servercoin-tb-change.php` (это код для `eval`,
без открывающего `<?php`).

## Карточка system_wallets

`servercoin-tb-change` — только чтение. Он не является вторым writer'ом:
изменения в `system_wallets` по-прежнему выполняет только `server-coin`.
Карточка показывает все поля записи (`currency`, `network`, `address`,
`user_id`, `external_user_id`, `owner_type`, `purpose`, `label`,
`server_name`, `server_ip`, `request_from`, `created_at`) и флаги наличия
секретов. Значения `public_key`, `private_key`, `mnemonic` не выводятся.

После создания кошелька через агент API отдаёт полный список несекретных
атрибутов и флаги `has_public_key` / `has_private_key` / `has_mnemonic`.
Если адрес уже существует, server-coin дозаполняет только пустые поля —
существующие значения и секреты не перезаписываются.

Таблица `wallet-tb-system_wallets` экранирует все значения через
`htmlspecialchars`, ID приводит к `int`, а превью обрезает по 10 символам
UTF-8 (`mb_substr`). Полное значение доступно в `title` ячейки. Это
защищает UI от HTML в `label`, который теперь принимает API.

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

7. Открыть карточку `https://wallet.forkex.life/v.php?ix=servercoin-tb-change`
   (нужна сессия админа). Проверить: список записей, переход по ID,
   отсутствие значений `public_key`/`private_key`/`mnemonic`, флаги `P/K/M`.

## Замечание

Браузер не получает токен агента: nginx подставляет его из
`/etc/forkex/wallet-agent.wallet-cold.token`. Токен нельзя добавлять в
клиентский JS или отдавать пользователю.

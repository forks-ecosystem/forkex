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
| `servercoin-tb-change` (id 904) | Пустой блок заменён на просмотр `wallet_db`: вкладки `system_wallets` и `wallet_requests`, списки и карточки записей. Секреты кошельков не раскрываются, только флаги `P/K/M`; журнал запросов доступен с фильтром по кошельку. |
| `wallet-tb-system_wallets` (id 709) | ID записи ведёт в `servercoin-tb-change`, а не в `pgDB-EXP_change`. Значения колонок экранируются (`label` теперь принимает API), превью — 10 символов UTF-8 без разрезания, полное значение — в `title`. |
| `wallet-tb-wallet_requests` (id 710) | ID записи ведёт в `servercoin-tb-change&tb=wallet_requests`, а не в `pgDB-EXP_change`. Значения колонок (`user_agent`, `metadata`) экранируются, ID приводится к `int`. |
| `wallet-tb` (id 705) | Добавлена проверка admin-сессии: блок показывает список таблиц и колонок `wallet_db`. |
| `wallet-tb-views` (id 713) | Добавлена проверка admin-сессии. |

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

## Карточки server-coin

`servercoin-tb-change` — только чтение. Он не является вторым writer'ом:
изменения в `system_wallets` и `wallet_requests` по-прежнему выполняет
только `server-coin`. Блок открывается с параметром `tb`:

* `tb=system_wallets` (по умолчанию) — список кошельков и карточка записи
  со всеми полями (`currency`, `network`, `address`, `user_id`,
  `external_user_id`, `owner_type`, `purpose`, `label`, `server_name`,
  `server_ip`, `request_from`, `created_at`) и флагами наличия секретов.
  Значения `public_key`, `private_key`, `mnemonic` не выводятся.
  В карточке — последние 50 запросов кошелька со ссылками.
* `tb=wallet_requests` — журнал запросов: ID, кошелёк, действие, сумма,
  `tx_hash`, IP, User-Agent, metadata. Карточка показывает все поля,
  `metadata` — в виде читаемого JSON, `wallet_id` ведёт в карточку кошелька.
  Поддерживается фильтр `wallet_id` и поиск по `id`, `wallet_id`, `action`,
  `tx_hash`, `user_agent`, `metadata`.

`wallet_requests` — журнал аудита: редактирование и удаление из UI не
предусмотрены. Если нужна управляемая правка, она должна идти отдельной
операцией server-coin с аудитом.

После создания кошелька через агент API отдаёт полный список несекретных
атрибутов и флаги `has_public_key` / `has_private_key` / `has_mnemonic`.
Если адрес уже существует, server-coin дозаполняет только пустые поля —
существующие значения и секреты не перезаписываются.

Таблицы `wallet-tb-system_wallets` и `wallet-tb-wallet_requests` экранируют
все значения через `htmlspecialchars`, ID приводят к `int`, а превью
обрезают по 10 символам UTF-8 (`mb_substr`). Полное значение доступно в
`title` ячейки. Это защищает UI от HTML в `label`, `user_agent` и `metadata`,
которые принимает API.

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
   (нужна сессия админа). Проверить вкладки:
   * «Кошельки» — список записей, переход по ID, отсутствие значений
     `public_key`/`private_key`/`mnemonic`, флаги `P/K/M`, блок запросов
     кошелька;
   * «Запросы» — список `wallet_requests`, карточка записи, читаемый
     `metadata`, переход по `wallet_id`, фильтр по кошельку.
8. Открыть `https://wallet.forkex.life/v.php?ix=wallet-tb-wallet_requests`
   и убедиться, что ID ведёт в `servercoin-tb-change&tb=wallet_requests`,
   а не в `pgDB-EXP_change`.
9. Без admin-сессии `wallet-tb-system_wallets`, `wallet-tb-wallet_requests`,
   `wallet-tb` и `wallet-tb-views` должны отдавать `302` на
   `forkcex-admin-login`, а не содержимое таблиц.

## Замечание

Браузер не получает токен агента: nginx подставляет его из
`/etc/forkex/wallet-agent.wallet-cold.token`. Токен нельзя добавлять в
клиентский JS или отдавать пользователю.

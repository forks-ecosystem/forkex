# Hybrid-ключи LBTC в `legacycoind` (аудит 2026-12-15)

LBTC-адреса `lhyb1...` — hybrid P2PKH (ECDSA + ML-DSA-65). Приватные ключи
создаёт и хранит `legacycoind` в `wallet.json`; из seed они не выводятся.
`node-coin` и `server-coin` получают только публичный адрес через
`legacycoreagent` (`getnewhybridaddress`) и не хранят приватных ключей.

## Текущее состояние кошельков `legacycoind`

| Кошелёк | Hybrid-ключей | UTXO на hybrid-адресах |
|---|---:|---|
| `exchange` | 13 | 1 LBTC на `lhyb1Zm7eR4LZhNBnH6hmzhkYF8W8r3aFxLArnB` |
| `users` | 6 | нет |
| `pool` | 1 | нет |
| `withdrawal` | 0 | нет |

- `lhyb1Zm7eR4...` в `exchange`: UTXO 1 LBTC, tx
  `9abed233cdbd1df4e5be86b8e3257f53aa81af105541cc1110567ce68c801c48`,
  block 12586 (2026-09-15), `solvable:true`, `spendable:true`. Транзакция
  внутренняя (входы с `LfSK7...`, сдача на `LSzyw...`), в
  `hollaex.deposits`/`withdrawals` не отражена. Ключ на месте, средства
  относятся к кошельку биржи; без отдельного решения не перемещать.
- Остальные hybrid-адреса без UTXO — следы прежних тестов/выдачи. В
  `legacycoind` нет RPC удаления адреса, поэтому ключи оставлены как есть.
- В `server-coin.system_wallets` hybrid-строк нет; тестовая строка user 222
  удалена вместе с `wallet_requests`. В `node_coin.addresses` hybrid-строк
  сейчас нет; они появятся при выдаче новых LBTC-адресов.

## Выдача адресов и защита от гонки

`node-coin` выдаёт hybrid-адрес через `legacycoreagent`; ключ создаёт нода.
В `src/addressRegistry.js` выдача сериализована транзакционным advisory-lock
по пользователю (`pg_advisory_xact_lock(hashtextextended(...))`) с повторной
проверкой существующего адреса под локом. Без этого два параллельных запроса
создавали в `wallet.json` два hybrid-ключа, и второй оставался orphan (RPC
удаления адресов в `legacycoind` нет).

Проверено mock-агентом: два параллельных запроса для одного пользователя
дали один вызов агента и один адрес; запрос для другого пользователя — свой
адрес. Штатный сервис перезапущен.

## E2E проверка депозита на regtest (2026-12-15)

Полный путь `scanner` → `deposits` → `outbox` → ledger проверен на
regtest-узле `legacycoind` (`/srv/node-coin/regtest/lbtc`, RPC 19756) с
временными БД, без реальных средств:

- выдан hybrid-адрес `lhyb1ZsXDQA4yfRjfiER8U6AcGvRJmUicKgad2R`, в
  `addresses` записан с `key_type='hybrid'` (account/path NULL);
- отправлено 1 LBTC, tx
  `224a46a1ce44fe575e2979e84f43ebd8d87853a8fb25dc1aa12bde132bbdb3e0`
  в блоке 122; `scan-once` создал депозит `detected` на 100000000 сатоши и
  UTXO со скриптом `00a914…88ac`;
- после 3 блоков депозит стал `confirmed` (4 подтверждения), появилось
  событие `deposit.confirmed`;
- публикация outbox в тестовый ledger начислила 1.00000000 LBTC; повторная
  публикация того же события не задвоила баланс (idempotency);
- временные БД `node_coin_rt_hybrid` и `node_coin_rt_hybrid_ledger` удалены.
  Тестовый hybrid-ключ остался только в regtest-кошельке.

## Правила

- Не редактировать `wallet.json` и не удалять hybrid-ключи вручную: это
  единственная копия ключей, а операции с адресами `node-coin` должны идти
  только через сервис/агент.
- Резервные копии `wallet.json` обязательны и хранятся отдельно от seed —
  см. `ops/WALLET_BACKUP.md` (локальный и шифрованный offsite-архив,
  включая ключи `api/`).
- Перед любым перемещением средств с hybrid-адреса проверять
  `getaddressinfo`/`listunspent` (`solvable:true`) и сверять происхождение
  транзакции с учётными таблицами.

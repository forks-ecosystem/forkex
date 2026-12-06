# Почта ForkEX через Resend

## Зачем переключили

Старый SMTP `mx.forksweb.online` (`176.104.53.213`) — локальный почтовый сервер,
который останавливается вместе с электричеством. Из-за этого перестают уходить
письма биржи: регистрация, сброс пароля, уведомления о выводе.

Почта переведена на внешний Resend. Домен `forkex.life` подтверждён в Resend,
DKIM и return-path `send.forkex.life` уже прописаны в DNS.

## Что настроено

| Параметр | Значение |
|---|---|
| SMTP | `smtp.resend.com`, порт `587`, STARTTLS |
| Пользователь | `resend` |
| Пароль | Resend API key (send-only), в git не хранится |
| Отправитель | `ForkEX Support <support@forkex.life>` |
| Audit / BCC | `admin@forkex.life` |

## Где лежит конфигурация

- `statuses.secrets` в PostgreSQL — основной источник. API читает его при
  `checkStatus()` и рассылает конфиг через Redis.
- `/app/forkex/.env` — для пересоздания контейнера и резервной копии, права `600`.
- `/app/forkex/SMTP.my` — локальная копия SMTP-блока, права `600`, добавлена в
  `.gitignore`.

Пароль SMTP нельзя коммитить и нельзя вставлять в чат/тикеты.

## Как применить изменения

После правки `statuses.secrets` или `.env`:

```bash
# штатное обновление конфигурации без перезапуска
docker exec -e REDISCLI_AUTH="$REDIS_PASSWORD" forkex-redis \
  redis-cli PUBLISH channel:init '{"type":"refreshInit"}'

# либо полный перезапуск API
docker restart forkex-api
```

Проверка в логах:

```bash
docker logs forkex-api --since 2m 2>&1 | grep -E 'init/checkStatus|activation complete'
```

## Как проверить отправку

В админке: **Settings → Email → Send test email**.

Или через API:

```http
POST /v2/admin/send-email-test
{"receiver":"support@forkex.life"}
```

Важно: не передавать в теле `smtp`. Если передать его, `From` станет
`SMTP User <resend>`, и Resend отклонит письмо. Без `smtp` используется
настроенный отправитель `support@forkex.life`.

## Ограничения

- Бесплатный тариф Resend: 100 писем в сутки, 3000 в месяц.
- Для беты этого достаточно, но при росте регистраций нужно следить за лимитом
  и при необходимости перейти на платный план.
- Resend принимает письма только с подтверждённых доменов. `forksweb.online`
  не подтверждён; отправлять с него нельзя.

## Откат

Вернуть в `statuses.secrets`:

```json
{
  "smtp": {
    "server": "mx.forksweb.online",
    "port": 587,
    "user": "support@forksweb.online"
  },
  "emails": {
    "sender": "support@forksweb.online"
  }
}
```

и выполнить `refreshInit`. Но старый сервер снова будет зависеть от электричества.

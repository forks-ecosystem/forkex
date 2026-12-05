# wallet.forkex.life: ACME и автопродление TLS

Сертификат `wallet.forkex.life` продлевается через webroot
`/var/www/html`. При этом корень сайта в nginx — `/var/www/html/m-w`.
Из-за этого certbot создавал файл проверки в `/var/www/html`, а nginx
искал его в `/var/www/html/m-w` и отвечал `404`. 5 декабря 2026 продление
упало, сертификат оставался валидным до 14 декабря.

## Что изменено

В оба server-блока `wallet.forkex.life` добавлена явная локация ACME:

```nginx
location ^~ /.well-known/acme-challenge/ {
    root /var/www/html;
    default_type text/plain;
}
```

В HTTP-блоке она стоит до `location / { return 301 ...; }`, поэтому
проверка отдаётся по HTTP без редиректа. В HTTPS-блоке та же локация
страхует клиентов, которые всё же пришли после редиректа. Префикс `^~`
не даёт SPA и PHP-локации перехватить путь.

Полный фрагмент: `wallet.forkex.life.acme.conf`.

Дополнительно установлен deploy-hook
`/etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh`: после успешного
обновления он делает `nginx -t` и `systemctl reload nginx`. Без хука
certbot обновлял файлы, но nginx продолжал отдавать старый сертификат до
ручного reload.

## Установка

```bash
install -m 755 reload-nginx.sh /etc/letsencrypt/renewal-hooks/deploy/
```

Фрагмент nginx вставляется в `/etc/nginx/sites-available/wallet.forkex.life`
в оба server-блока, затем:

```bash
nginx -t && systemctl reload nginx
```

## Проверка

```bash
# 1. ACME-путь доступен и по HTTP, и по HTTPS
mkdir -p /var/www/html/.well-known/acme-challenge
printf 'ok\n' > /var/www/html/.well-known/acme-challenge/test
curl -sS -w '\nHTTP %{http_code}\n' http://wallet.forkex.life/.well-known/acme-challenge/test
curl -sS -w '\nHTTP %{http_code}\n' https://wallet.forkex.life/.well-known/acme-challenge/test
rm -f /var/www/html/.well-known/acme-challenge/test

# 2. Пробное продление
certbot renew --cert-name wallet.forkex.life --dry-run --no-random-sleep-on-renew

# 3. Фактическая дата на проводе
echo | openssl s_client -servername wallet.forkex.life \
  -connect wallet.forkex.life:443 2>/dev/null | openssl x509 -noout -enddate
```

Ожидаемо: challenge отдаёт `200`, dry-run заканчивается
`all simulated renewals succeeded`, а `notAfter` соответствует новому
сертификату. На 5 декабря 2026 после продления — `Mar 5 15:53:58 2027 GMT`.

## Если снова упадёт

```bash
tail -100 /var/log/letsencrypt/letsencrypt.log
certbot certificates
systemctl status certbot.timer certbot.service --no-pager
```

Типовая причина — снова разошедшиеся `webroot_path` в
`/etc/letsencrypt/renewal/wallet.forkex.life.conf` и `root` в nginx.
Проверить: `grep webroot_path /etc/letsencrypt/renewal/wallet.forkex.life.conf`.

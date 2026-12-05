#!/bin/sh
# Перечитать nginx после успешного обновления сертификата.
# Без этого certbot меняет файлы в /etc/letsencrypt/live, а рабочий процесс
# продолжает отдавать старый сертификат до ручного reload/restart.
set -eu
nginx -t
systemctl reload nginx

#!/bin/bash
# Ночной бэкап wallet.json всех кошельков legacycoind, включая "users",
# "exchange", "pool" и "withdrawal". В этих файлах лежат ключи (в том числе
# hybrid-ключи LBTC) в открытом виде, поэтому доступ к ним — только root.
#
# Локальная копия остаётся в /etc/lbtc-ops/wallet-backups (0700, файлы 0600).
# Если задан LBTC_WALLET_OFFSITE_HOST (по умолчанию forks.life), архив
# дополнительно шифруется AES-256 ключом LBTC_WALLET_KEY_FILE и копируется
# по SSH в ~/LBTC_WALLET_OFFSITE_DIR на удалённом хосте. Ключ шифрования
# нужно хранить отдельно от удалённой копии (offline у оператора).
#
# Cron (root):  17 3 * * * /app/forkex/server/scripts/backup-lbtc-wallets.sh >> /var/log/lbtc-wallet-backup.log 2>&1
set -euo pipefail
umask 077

SRC=${LBTC_WALLET_SRC:-/home/coin/.legacycoin}
DST=${LBTC_WALLET_BACKUP_DIR:-/etc/lbtc-ops/wallet-backups}
STAMP=$(date +%Y%m%d-%H%M%S)
RETAIN_DAYS=${LBTC_WALLET_BACKUP_DAYS:-14}
OFFSITE_HOST=${LBTC_WALLET_OFFSITE_HOST-forks.life}
OFFSITE_DIR=${LBTC_WALLET_OFFSITE_DIR:-lbtc-wallet-backups}
KEY_FILE=${LBTC_WALLET_KEY_FILE:-/etc/lbtc-ops/wallet-backup.key}

mkdir -p "$DST"
chmod 700 "$DST"

created=()
if [ -f "$SRC/wallet.json" ]; then
	out="$DST/default-wallet-$STAMP.json"
	install -m 600 "$SRC/wallet.json" "$out"
	created+=("$out")
fi

for d in "$SRC"/wallets/*/; do
	[ -f "$d/wallet.json" ] || continue
	name=$(basename "$d")
	out="$DST/$name-wallet-$STAMP.json"
	install -m 600 "$d/wallet.json" "$out"
	created+=("$out")
done

if [ "${#created[@]}" -eq 0 ]; then
	echo "backup failed: no wallet.json found under $SRC" >&2
	exit 1
fi

chmod 600 "$DST"/*-wallet-*.json 2>/dev/null || true
find "$DST" -maxdepth 1 -name '*-wallet-*.json' -mtime +"$RETAIN_DAYS" -delete 2>/dev/null || true

if [ -n "$OFFSITE_HOST" ]; then
	if [ ! -s "$KEY_FILE" ]; then
		echo "offsite backup skipped: encryption key $KEY_FILE not found" >&2
		exit 1
	fi
	tmp=$(mktemp -d)
	trap 'rm -rf "$tmp"' EXIT
	rel=()
	for f in "${created[@]}"; do
		rel+=("$(basename "$f")")
	done
	# Ключи USDT-депозитов, которые пишет forkex-api в примонтированный
	# /var/lib/forkex/usdt-keys (локально — $DST/api), тоже уходят в
	# шифрованный offsite-архив: без них средства пользователей не вывести.
	if compgen -G "$DST/api/usdt-customer-key-*.json" >/dev/null; then
		rel+=("api")
	fi
	tar -C "$DST" -czf "$tmp/wallets-$STAMP.tar.gz" "${rel[@]}"
	openssl enc -aes-256-cbc -pbkdf2 -salt \
		-pass "file:$KEY_FILE" \
		-in "$tmp/wallets-$STAMP.tar.gz" \
		-out "$tmp/wallets-$STAMP.tar.gz.enc"
	ssh -o BatchMode=yes -o ConnectTimeout=15 "$OFFSITE_HOST" \
		"umask 077; mkdir -p \"\$HOME/$OFFSITE_DIR\"; chmod 700 \"\$HOME/$OFFSITE_DIR\"; cat > \"\$HOME/$OFFSITE_DIR/lbtc-wallets-$STAMP.tar.gz.enc\"; find \"\$HOME/$OFFSITE_DIR\" -maxdepth 1 -name 'lbtc-wallets-*.tar.gz.enc' -mtime +$RETAIN_DAYS -delete" \
		< "$tmp/wallets-$STAMP.tar.gz.enc"
fi

echo "backup complete: $STAMP (${#created[@]} files; offsite: ${OFFSITE_HOST:-disabled})"

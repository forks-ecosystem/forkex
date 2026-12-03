'use strict';

// Хранилище ключей депозитных адресов USDT/XHT (EVM).
//
// Ключ создаётся в момент генерации адреса и сразу пишется в каталог,
// доступный только процессу API и оператору (0600). В ответ клиенту ключ не
// попадает: биржа должна иметь возможность sweep'ать депозит, но приватный
// ключ не является данными пользователя.
//
// Каталог монтируется в контейнер API (см. docker-compose.yaml) и читается
// скриптом usdt-withdraw.js (sweep). Один файл на адрес — конкурентные
// генерации не перезаписывают друг друга.

const fs = require('fs');
const path = require('path');

const DEFAULT_DIR = '/var/lib/forkex/usdt-keys';

function keysDir() {
	return process.env.USDT_CUSTOMER_KEYS_DIR || DEFAULT_DIR;
}

function saveDepositKey({ userId, currency, address, privateKey, publicKey, mnemonic }) {
	if (!/^0x[0-9a-fA-F]{40}$/.test(String(address || ''))) {
		throw new Error('deposit-key-store: invalid EVM address');
	}
	if (!/^[0-9a-fA-F]{64}$/.test(String(privateKey || ''))) {
		throw new Error('deposit-key-store: invalid private key');
	}

	const dir = keysDir();
	fs.mkdirSync(dir, { recursive: true, mode: 0o700 });

	const file = path.join(dir, `${currency}-customer-key-${address.toLowerCase()}.json`);
	const tmp = `${file}.${process.pid}.tmp`;
	const body = JSON.stringify({
		created_at: new Date().toISOString(),
		user_id: userId,
		currency,
		address,
		privateKey,
		publicKey: publicKey || '',
		mnemonic: mnemonic || '',
	}, null, 2) + '\n';

	fs.writeFileSync(tmp, body, { mode: 0o600 });
	fs.renameSync(tmp, file);
	fs.chmodSync(file, 0o600);
	return file;
}

module.exports = { saveDepositKey, keysDir };

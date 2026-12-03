'use strict';

// Локальная обработка выводов USDT (Ethereum mainnet, ERC-20).
//
// Раньше вывод USDT уходил в toolsLib.wallet.performWithdrawal, а тот для
// не-LBTC монет зовёт облачный PUBLIC_API_URL — то есть биржа отправляла
// запрос сама себе. Здесь USDT, как RVN и LBTC, проводится локально:
// legacycoreagent подписывает ERC-20 transfer ключом hot-кошелька, API
// списывает баланс пользователя и пишет журнал.
//
// Возвращает { transaction_id, fee, network_fee, exchange_fee } — тот же
// контракт, что toolsLib.wallet.performWithdrawal.

const http = require('http');
const { sequelize } = require('../db/models');
const { QueryTypes } = require('sequelize');

const CURRENCY = 'usdt';
const COIN_ID = 27;
const NETWORK = 'eth';
const HOT_ADDRESS = process.env.USDT_HOT_ADDRESS || '0x0b6c49d4a579c8bdd3819bc196acf51babe4f5cd';
// Отдельный драйвер Ethereum mainnet в legacycoreagent. BSC-USDT называется
// "usdt" и имеет другие decimals/контракт — их смешивать нельзя.
const AGENT_CHAIN = process.env.USDT_AGENT_CHAIN || 'usdteth';
const AGENT_HOST = process.env.USDT_AGENT_HOST || process.env.LBTC_AGENT_HOST || 'host.docker.internal';
const AGENT_PORT = parseInt(process.env.USDT_AGENT_PORT || process.env.LBTC_AGENT_PORT || '8444', 10);
const AGENT_KEY = process.env.USDT_AGENT_API_KEY || process.env.LBTC_AGENT_API_KEY || '';

const BASE = 1e8;

function agentCall(method, path, body) {
	return new Promise((resolve, reject) => {
		const payload = body ? JSON.stringify(body) : '';
		const req = http.request({
			hostname: AGENT_HOST,
			port: AGENT_PORT,
			path,
			method,
			headers: {
				'Content-Type': 'application/json',
				'X-Api-Key': AGENT_KEY,
				'Content-Length': Buffer.byteLength(payload),
			},
		}, (res) => {
			let data = '';
			res.on('data', (c) => data += c);
			res.on('end', () => {
				let json;
				try { json = JSON.parse(data); } catch (e) {
					return reject(new Error(`agent: unparsable reply (HTTP ${res.statusCode}): ${data.slice(0, 200)}`));
				}
				if (json.error) return reject(new Error(`agent: ${json.error}`));
				resolve(json.result !== undefined ? json.result : json);
			});
		});
		req.on('error', (e) => reject(new Error(`agent unreachable: ${e.message}`)));
		if (payload) req.write(payload);
		req.end();
	});
}

async function processWithdrawal(userId, address, amount, exchangeFee = 0) {
	const amountNum = Number(amount);
	const exchangeFeeNum = Number(exchangeFee) || 0;
	if (!(amountNum > 0)) throw new Error('amount must be positive');
	if (!/^0x[0-9a-fA-F]{40}$/.test(String(address || ''))) {
		throw new Error('invalid EVM address');
	}

	// 1. Отправка через агента. tokenAmount — 8-значная шкала биржи,
	//    драйвер сам переводит её в 6 decimals контракта USDT.
	const { txid, fee: feeWei } = await agentCall('POST', `/api/chain/${AGENT_CHAIN}/send`, {
		from: HOT_ADDRESS,
		to: address,
		tokenAmount: String(Math.round(amountNum * BASE)),
	});
	if (!txid) throw new Error('agent returned no txid');
	const networkFeeEth = (Number(feeWei) || 0) / 1e18;

	// 2. Дебет баланса пользователя. Пользователь платит только тариф биржи:
	//    газ в ETH — расход биржи, как и в LBTC-ветке.
	const debit = amountNum + exchangeFeeNum;
	const upd = await sequelize.query(
		`UPDATE balances SET balance = balance - :total, available = available - :total, updated_at = NOW()
		 WHERE user_id = :userId AND currency = :currency AND (balance - :total) >= 0`,
		{ replacements: { total: debit, userId, currency: CURRENCY }, type: QueryTypes.UPDATE }
	);
	const rowCount = (typeof upd[1] === 'number') ? upd[1] : (upd[1] && upd[1].rowCount) || 0;
	if (rowCount !== 1) {
		throw new Error(`balance debit for user ${userId} touched ${rowCount} rows, expected 1 (need ${debit} USDT)`);
	}

	// 3. Журнал транзакций. Комиссия — в USDT (валюта списания).
	await sequelize.query(
		`INSERT INTO transactions (user_id, type, amount, currency, status, fee, fee_currency, description, reference_id, tx_hash, address, network, metadata, created_at, updated_at)
		 VALUES (:userId, 'withdrawal', :amount, :currency, 'completed', :fee, :currency, 'On-chain USDT (ERC-20) withdrawal', NULL, :txid, :address, :network, :metadata, NOW(), NOW())`,
		{
			replacements: {
				userId,
				amount: amountNum,
				currency: CURRENCY,
				fee: exchangeFeeNum,
				txid,
				address,
				network: NETWORK,
				metadata: JSON.stringify({ network_fee_eth: networkFeeEth }),
			},
			type: QueryTypes.INSERT,
		}
	);

	// 4. Запись в withdrawals для админ-панели. fx_withdrawal_guard уже
	//    проверял лимиты в validateWithdrawal, списание выполнено выше.
	await sequelize.query(`SET LOCAL fx.gate = 'off'`);
	await sequelize.query(
		`INSERT INTO withdrawals (user_id, coin_id, amount, status, address, tx_hash, fee, network_fee, exchange_fee, created_at, updated_at)
		 VALUES (:userId, :coinId, :amount, 'completed', :address, :txid, :fee, 0, :exchangeFee, NOW(), NOW())`,
		{ replacements: { userId, coinId: COIN_ID, amount: amountNum, address, txid, fee: exchangeFeeNum, exchangeFee: exchangeFeeNum }, type: QueryTypes.INSERT }
	);

	return {
		transaction_id: txid,
		fee: exchangeFeeNum,
		network_fee: 0,
		exchange_fee: exchangeFeeNum
	};
}

module.exports = { processWithdrawal };

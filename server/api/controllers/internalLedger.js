'use strict';

const express = require('express');
const db = require('../../db/models');
const { logger } = require('../../config/logger');

// Внутренний эндпоинт зачисления Node Coin.
// Только loopback + service token; балансы меняет исключительно этот обработчик,
// идемпотентность — по idempotency_key (coin:txid:vout).

const router = express.Router();
router.use(express.json({ limit: '64kb' }));

const TOKEN = process.env.INTERNAL_LEDGER_TOKEN || '';

const ALLOWED_IPS = (process.env.INTERNAL_LEDGER_ALLOWED_IPS || '127.0.0.1,::1,172.18.0.1')
	.split(',')
	.map((s) => s.trim())
	.filter(Boolean);

const normalizeIp = (value) => String(value || '').replace(/^::ffff:/, '');

const isAllowedRequest = (req) => {
	const candidates = [req.ip, req.socket && req.socket.remoteAddress]
		.filter(Boolean)
		.map(normalizeIp);
	return candidates.some((v) => ALLOWED_IPS.includes(v));
};

router.post('/ledger/credit', async (req, res) => {
	if (!TOKEN || req.headers['x-internal-token'] !== TOKEN) {
		return res.status(403).json({ error: 'FORBIDDEN' });
	}
	if (!isAllowedRequest(req)) {
		return res.status(403).json({
			error: 'IP_NOT_ALLOWED',
			seen: [req.ip, req.socket && req.socket.remoteAddress].filter(Boolean),
		});
	}

	const { coin, user_id, amount, txid, vout, idempotency_key, event } = req.body || {};
	if (!coin || !user_id || amount === undefined || !idempotency_key) {
		return res.status(422).json({ error: 'MISSING_FIELDS' });
	}
	const value = Number(amount);
	if (!Number.isFinite(value) || value <= 0) {
		return res.status(422).json({ error: 'INVALID_AMOUNT' });
	}

	const transaction = await db.sequelize.transaction();
	try {
		if (event === 'deposit.reverted') {
			const [rows] = await db.sequelize.query(
				`UPDATE node_coin_credits
				    SET status = 'reverted', reverted_at = now()
				  WHERE idempotency_key = $1 AND status = 'applied'
				  RETURNING user_id, coin, amount`,
				{ bind: [idempotency_key], type: db.Sequelize.QueryTypes.UPDATE, transaction }
			);
			if (!rows || !rows.length) {
				await transaction.commit();
				return res.json({ applied: false, reason: 'not_applied' });
			}
			const row = rows[0];
			await db.sequelize.query(
				`UPDATE balances
				    SET balance = balance - $3, available = available - $3, updated_at = now()
				  WHERE user_id = $1 AND currency = $2`,
				{ bind: [row.user_id, coin, Number(row.amount)], type: db.Sequelize.QueryTypes.UPDATE, transaction }
			);
			await db.sequelize.query(
				`INSERT INTO transactions (user_id, type, amount, currency, status, description, tx_hash, metadata)
				 VALUES ($1, 'deposit_revert', $2, $3, 'completed', 'Node Coin deposit reverted', $4, $5::jsonb)`,
				{
					bind: [row.user_id, Number(row.amount), coin, txid || null,
						JSON.stringify({ idempotency_key, vout: vout ?? null })],
					type: db.Sequelize.QueryTypes.INSERT,
					transaction,
				}
			);
			await transaction.commit();
			logger.info('internal ledger revert applied', { idempotency_key, user_id: row.user_id, coin });
			return res.json({ applied: true, reverted: true });
		}

		if (event === 'withdrawal.settled') {
			const [inserted] = await db.sequelize.query(
				`INSERT INTO node_coin_debits (idempotency_key, coin, user_id, amount, txid)
				 VALUES ($1, $2, $3, $4, $5)
				 ON CONFLICT (idempotency_key) DO NOTHING
				 RETURNING idempotency_key`,
				{
					bind: [idempotency_key, coin, user_id, value, txid || null],
					type: db.Sequelize.QueryTypes.INSERT,
					transaction,
				}
			);
			if (!inserted || !inserted.length) {
				await transaction.commit();
				return res.json({ applied: false, reason: 'duplicate' });
			}
			await db.sequelize.query(
				`UPDATE balances
				    SET balance = balance - $3, available = available - $3, updated_at = now()
				  WHERE user_id = $1 AND currency = $2`,
				{ bind: [user_id, coin, value], type: db.Sequelize.QueryTypes.UPDATE, transaction }
			);
			await db.sequelize.query(
				`INSERT INTO transactions (user_id, type, amount, currency, status, description, tx_hash, metadata)
				 VALUES ($1, 'withdrawal', $2, $3, 'completed', 'Node Coin withdrawal', $4, $5::jsonb)`,
				{
					bind: [user_id, value, coin, txid || null, JSON.stringify({ idempotency_key })],
					type: db.Sequelize.QueryTypes.INSERT,
					transaction,
				}
			);
			await transaction.commit();
			logger.info('internal ledger withdrawal debit applied', { idempotency_key, user_id, coin, value });
			return res.json({ applied: true, debited: true });
		}

		const [inserted] = await db.sequelize.query(
			`INSERT INTO node_coin_credits (idempotency_key, event_type, coin, user_id, amount, txid, vout)
			 VALUES ($1, 'deposit.confirmed', $2, $3, $4, $5, $6)
			 ON CONFLICT (idempotency_key) DO NOTHING
			 RETURNING idempotency_key`,
			{
				bind: [idempotency_key, coin, user_id, value, txid || null, vout ?? null],
				type: db.Sequelize.QueryTypes.INSERT,
				transaction,
			}
		);
		if (!inserted || !inserted.length) {
			await transaction.commit();
			return res.json({ applied: false, reason: 'duplicate' });
		}

		await db.sequelize.query(
			`INSERT INTO balances (user_id, currency, balance, available, updated_at)
			 VALUES ($1, $2, $3, $3, now())
			 ON CONFLICT (user_id, currency)
			 DO UPDATE SET balance = balances.balance + EXCLUDED.balance,
			               available = balances.available + EXCLUDED.available,
			               updated_at = now()`,
			{ bind: [user_id, coin, value], type: db.Sequelize.QueryTypes.INSERT, transaction }
		);

		await db.sequelize.query(
			`INSERT INTO transactions (user_id, type, amount, currency, status, description, tx_hash, metadata)
			 VALUES ($1, 'deposit', $2, $3, 'completed', 'Node Coin deposit', $4, $5::jsonb)`,
			{
				bind: [user_id, value, coin, txid || null,
					JSON.stringify({ idempotency_key, vout: vout ?? null })],
				type: db.Sequelize.QueryTypes.INSERT,
				transaction,
			}
		);

		await transaction.commit();
		logger.info('internal ledger credit applied', { idempotency_key, user_id, coin, value });
		return res.json({ applied: true });
	} catch (err) {
		await transaction.rollback();
		logger.error('internal ledger credit failed', err.message);
		return res.status(500).json({ error: 'LEDGER_ERROR', details: err.message });
	}
});

module.exports = router;

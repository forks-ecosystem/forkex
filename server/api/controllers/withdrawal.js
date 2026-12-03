'use strict';

const { loggerWithdrawals } = require('../../config/logger');
const toolsLib = require('hollaex-tools-lib');
const { all } = require('bluebird');
const { ROLES } = require('../../constants');
const { USER_NOT_FOUND, API_KEY_NOT_PERMITTED } = require('../../messages');
const { errorMessageConverter } = require('../../utils/conversion');
const { isEmail } = require('validator');
const { computeExchangeFee } = require('../../utils/withdrawalFee');

const getWithdrawalFee = (req, res) => {
	const currency = req.swagger.params.currency.value;
	const network = req.swagger.params.network?.value || null;
	const amount = Number(req.swagger.params.amount?.value || 0) || 0;

	if (!toolsLib.subscribedToCoin(currency)) {
		loggerWithdrawals.error(
			req.uuid,
			'controller/withdrawal/getWithdrawalFee err',
			`Invalid currency: "${currency}"`
		);
		return res.status(400).json({ message: `Invalid currency: "${currency}"` });
	}

	try {
		const coin = toolsLib.getKitCoin(currency);
		let fee;
		if (currency === 'lbtc') {
			// Тариф LBTC — процент от суммы с полом `min`; та же формула,
			// что и в validateWithdrawal/performWithdrawal.
			fee = computeExchangeFee({
				amount,
				withdrawalFee: coin.withdrawal_fee,
				withdrawalFees: coin.withdrawal_fees
			});
		} else if (network && coin.withdrawal_fees?.[network]) {
			fee = Number(coin.withdrawal_fees[network].value) || 0;
		} else {
			fee = Number(coin.withdrawal_fee) || 0;
		}
		// Swagger ожидает number: NUMERIC из БД приходит строкой, из-за чего
		// ответ падал на валидации.
		return res.json({ fee });
	} catch (err) {
		loggerWithdrawals.error(
			req.uuid,
			'controller/withdrawal/getWithdrawalFee err',
			err.message
		);
		const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
		return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
	}
};

const getUserWithdrawalCode = (req, res) => {
	loggerWithdrawals.verbose(req.uuid, 'controllers/user/getUserWithdrawalCode', req.auth);

	const testKey = req.headers['test-key'];

	if (!testKey) {
		throw new Error('test key is required');
	}
	if (!toolsLib?.getKitSecrets()?.test_key?.value) {
		throw new Error('invalid test key');
	}
	if (!toolsLib?.getKitSecrets()?.test_key?.active) {
		throw new Error('Inactive test environment');
	}
	if (toolsLib?.getKitSecrets()?.test_key?.value !== testKey) {
		throw new Error('Invalid test environment key');
	}

	toolsLib.wallet.getUserWithdrawalCode()
		.then((token) => {
			return res.json({ token });
		})
		.catch((err) => {
			loggerWithdrawals.error(req.uuid, 'controllers/user/getUserWithdrawalCode', err.message);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};


const requestWithdrawal = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controller/withdrawal/requestWithdrawal auth',
		req.auth.sub
	);

	const { id } = req.auth.sub;
	const {
		address,
		otp_code,
		amount,
		currency,
		network,
		version
	} = req.swagger.params.data.value;
	const domain = req.headers['x-real-origin'];
	const ip = req.headers['x-real-ip'];

	loggerWithdrawals.verbose(
		req.uuid,
		'controller/withdrawal/requestWithdrawal auth',
		'address',
		address,
		'amount',
		amount,
		'currency',
		currency,
		'network',
		network
	);

	toolsLib.wallet.sendRequestWithdrawalEmail(id, address, amount, currency, version, {
		network,
		otpCode: otp_code,
		ip,
		domain
	})
		.then(() => {
			return res.json({ message: 'Success' });
		})
		.catch((err) => {
			loggerWithdrawals.error(
				req.uuid,
				'controller/withdrawal/requestWithdrawal',
				err.message
			);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};

const performWithdrawal = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controller/withdrawal/performWithdraw body',
		req.swagger.params.data.value
	);

	const { token } = req.swagger.params.data.value;

	loggerWithdrawals.verbose(
		req.uuid,
		'controller/withdrawal/performWithdraw parsed_params',
		token
	);

	toolsLib.wallet.validateWithdrawalToken(token)
		.then((withdrawal) => {
			return all([ withdrawal, toolsLib.user.getUserByKitId(withdrawal.user_id) ]);
		})
		.then(async ([ withdrawal, user ]) => {
			if (!user) {
				throw new Error(USER_NOT_FOUND);
			}
			if (user.verification_level < 1) {
				throw new Error('User must upgrade verification level to perform a withdrawal');
			}

			return all([
				withdrawal,
				toolsLib.wallet.validateWithdrawal(user, withdrawal.address, withdrawal.amount, withdrawal.currency, withdrawal.network)
			]);
		})
		.then(async ([withdrawal]) => {
			if (isEmail(withdrawal.address)) {
				const receiver = await toolsLib.user.getUserByEmail(withdrawal.address);
				if (!receiver) {
					throw new Error(USER_NOT_FOUND);
				}

				return all([
					toolsLib.wallet.transferAssetByKitIds(withdrawal.user_id, receiver.id, withdrawal.currency, withdrawal.amount, 'Email Transfer', true, {
						additionalHeaders: {
							'x-forwarded-for': req.headers['x-forwarded-for']
						}
					}),
					withdrawal
				]);
			} else if (toolsLib.getKitCoin(withdrawal.currency).type === 'fiat') {
				// burn the asset
				return all([
					toolsLib.wallet.burnAssetByKitId(
						withdrawal.user_id,
						withdrawal.currency,
						withdrawal.amount,
						{
							transactionId: withdrawal.transaction_id,
							address: withdrawal.address,
							status: false,
							fee: withdrawal.fee
						}
					),
					withdrawal
				]);
			} else if (withdrawal.currency === 'rvn') {
				// RVN — локальная монета: вывод через агент rvn-core (node
				// подписывает), минуя облачный HollaEx API.
				const rvnWithdraw = require('../../utils/rvn-withdraw-local');
				return all([
					rvnWithdraw.processWithdrawal(
						withdrawal.user_id,
						withdrawal.address,
						withdrawal.amount,
						withdrawal.fee  // exchange fee (0.1 RVN default)
					),
					withdrawal
				]);
			} else if (withdrawal.currency === 'usdt') {
				// USDT (ERC-20, Ethereum mainnet) — локальный вывод через
				// legacycoreagent, как RVN. Облачный публичный API для USDT
				// указывал сам на себя.
				const usdtWithdraw = require('../../utils/usdt-withdraw-local');
				return all([
					usdtWithdraw.processWithdrawal(
						withdrawal.user_id,
						withdrawal.address,
						withdrawal.amount,
						withdrawal.fee  // exchange fee (1 USDT default)
					),
					withdrawal
				]);
			} else {
				// blockchain type to sent to the network
				return all([
					toolsLib.wallet.performWithdrawal(
						withdrawal.user_id,
						withdrawal.address,
						withdrawal.currency,
						withdrawal.amount,
						{
							network: withdrawal.network,
							fee_markup: withdrawal.fee_markup,
							additionalHeaders: {
								'x-forwarded-for': req.headers['x-forwarded-for']
							}
						}
					),
					withdrawal
				]);
			}
		})
		.then(([ { transaction_id }, { fee, network_fee, exchange_fee } ]) => {
			// `fee` is the total charged to the user. The split is included when the
			// coin provides it (LBTC) so the client can show network vs exchange
			// commission instead of an unexplained number.
			return res.json({
				message: 'Withdrawal successful',
				fee,
				...(network_fee !== undefined && { network_fee }),
				...(exchange_fee !== undefined && { exchange_fee }),
				transaction_id
			});
		})
		.catch((err) => {
			loggerWithdrawals.error(
				req.uuid,
				'controller/withdrawals/performWithdrawal',
				err.message
			);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};

const performDirectWithdrawal = (req, res) => {
	const { id: userId } = req.auth.sub;
	const {
		address,
		currency,
		amount,
		network
	} = req.swagger.params.data.value;

	const domain = req.headers['x-real-origin'];
	const ip = req.headers['x-real-ip'];

	loggerWithdrawals.verbose(
		req.uuid,
		'controller/withdrawal/performDirectWithdrawal auth',
		'address',
		address,
		'amount',
		amount,
		'currency',
		currency,
		'network',
		network
	);

	toolsLib.wallet.performDirectWithdrawal(
		userId,
		address,
		currency,
		amount,
		{
			network,
			additionalHeaders: {
				'x-forwarded-for': req.headers['x-forwarded-for']
			}
		})
		.then((data) => {

			loggerWithdrawals.verbose(
				req.uuid,
				'controller/withdrawal/performDirectWithdrawal done',
				'transaction_id',
				data.transaction_id,
				'fee',
				data.fee,
				data
			);
			return res.json({
				message: 'Withdrawal request is in the queue and will be processed.',
				id: data.id,
				transaction_id: data.transaction_id,
				amount: data.amount,
				currency: data.currency,
				fee: data.fee,
				fee_coin: data.fee_coin
			});
		})
		.catch((err) => {
			loggerWithdrawals.error(
				req.uuid,
				'controller/withdrawals/performWithdrawal',
				err.message
			);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};

const getWithdrawalMax = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controllers/withdrawal/getWithdrawalMax/auth',
		req.auth
	);

	const {
		currency,
		network,
	} = req.swagger.params;


	toolsLib.wallet.calculateWithdrawalMax(
		req.auth.sub.id,
		currency.value,
		network.value,
	)
		.then((data) => {
			return res.json(data);
		})
		.catch(async (err) => {
			loggerWithdrawals.error(req.uuid, 'controllers/withdrawal/getWithdrawalMax (fallback)', err.message);
			try {
				const sequelize = require('/app/db/models').sequelize;
				const result = await sequelize.query(
					'SELECT available FROM user_wallets WHERE user_id = :userId AND currency = :currency LIMIT 1',
					{ replacements: { userId: req.auth.sub.id, currency: currency.value }, type: sequelize.QueryTypes.SELECT }
				);
				const available = result.length > 0 ? Number(result[0].available) : 0;
				return res.json({ amount: available });
			} catch (e2) {
				return res.json({ amount: 0 });
			}
		});
}

const getAdminWithdrawals = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controllers/withdrawal/getWithdrawals/auth',
		req.auth
	);

	const {
		user_id,
		currency,
		limit,
		page,
		order_by,
		order,
		start_date,
		end_date,
		status,
		dismissed,
		rejected,
		processing,
		waiting,
		transaction_id,
		address,
		description
	} = req.swagger.params;



	toolsLib.wallet.getUserWithdrawalsByKitId(
		user_id.value,
		currency.value,
		status.value,
		dismissed.value,
		rejected.value,
		processing.value,
		waiting.value,
		limit.value,
		page.value,
		order_by.value,
		order.value,
		start_date.value,
		end_date.value,
		transaction_id.value,
		address.value,
		description.value,
		null,
		{
			additionalHeaders: {
				'x-forwarded-for': req.headers['x-forwarded-for']
			}
		}
	)
		.then((data) => {
			toolsLib.user.createAuditLog({ email: req?.auth?.sub?.email, session_id: req?.session_id }, req?.swagger?.apiPath, req?.swagger?.operationPath?.[2], req?.swagger?.params);
			return res.json(data);
		})
		.catch((err) => {
			loggerWithdrawals.error(
				req.uuid,
				'controllers/withdrawal/getWithdrawals',
				err.message
			);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};

const getUserWithdrawals = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controllers/withdrawal/getUserWithdrawals auth',
		req.auth.sub
	);
	const user_id = req.auth.sub.id;
	const {
		limit,
		currency,
		page,
		order_by,
		order,
		start_date,
		end_date,
		format,
		transaction_id,
		address,
		status,
		dismissed,
		rejected,
		processing,
		waiting
	} = req.swagger.params;

	toolsLib.wallet.getUserWithdrawalsByKitId(
		user_id,
		currency.value,
		status.value,
		dismissed.value,
		rejected.value,
		processing.value,
		waiting.value,
		limit.value,
		page.value,
		order_by.value,
		order.value,
		start_date.value,
		end_date.value,
		transaction_id.value,
		address.value,
		null,
		format.value,
		{
			additionalHeaders: {
				'x-forwarded-for': req.headers['x-forwarded-for']
			}
		}
	)
		.then((data) => {
			if (format.value === 'csv') {
				res.setHeader('Content-disposition', `attachment; filename=${toolsLib.getKitConfig().api_name}-withdrawals.csv`);
				res.set('Content-Type', 'text/csv');
				return res.status(202).send(data);
			} else {
				return res.json(data);
			}
		})
		.catch((err) => {
			loggerWithdrawals.error('controllers/withdrawal/getUserWithdrawals', err.message);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.json({ count: 0, data: [] });
		});
};

const cancelWithdrawal = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controllers/withdrawal/cancelWithdrawal auth',
		req.auth
	);

	const userId = req.auth.sub.id;
	const id = req.swagger.params.id.value;

	toolsLib.wallet.cancelUserWithdrawalByKitId(userId, id, {
		additionalHeaders: {
			'x-forwarded-for': req.headers['x-forwarded-for']
		}
	})
		.then((withdrawal) => {
			return res.json(withdrawal);
		})
		.catch((err) => {
			loggerWithdrawals.error(
				req.uuid,
				'controllers/withdrawal/cancelWithdrawal',
				err.message
			);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};

const downloadWithdrawalsCsv = (req, res) => {
	loggerWithdrawals.verbose(
		req.uuid,
		'controllers/withdrawal/downloadWithdrawalsCsv/auth',
		req.auth
	);

	const {
		user_id,
		currency,
		limit,
		page,
		order_by,
		order,
		start_date,
		end_date,
		status,
		dismissed,
		rejected,
		processing,
		waiting,
		transaction_id,
		address,
		description
	} = req.swagger.params;

	toolsLib.wallet.getUserWithdrawalsByKitId(
		user_id.value,
		currency.value,
		status.value,
		dismissed.value,
		rejected.value,
		processing.value,
		waiting.value,
		limit.value,
		page.value,
		order_by.value,
		order.value,
		start_date.value,
		end_date.value,
		transaction_id.value,
		address.value,
		description.value,
		'csv',
		{
			additionalHeaders: {
				'x-forwarded-for': req.headers['x-forwarded-for']
			}
		}
	)
		.then((data) => {
			toolsLib.user.createAuditLog({ email: req?.auth?.sub?.email, session_id: req?.session_id }, req?.swagger?.apiPath, req?.swagger?.operationPath?.[2], req?.swagger?.params);
			res.setHeader('Content-disposition', `attachment; filename=${toolsLib.getKitConfig().api_name}-users-deposits.csv`);
			res.set('Content-Type', 'text/csv');
			return res.status(202).send(data);
		})
		.catch((err) => {
			loggerWithdrawals.error(
				req.uuid,
				'controllers/withdrawal/downloadWithdrawalsCsv',
				err.message
			);
			const messageObj = errorMessageConverter(err, req?.auth?.sub?.lang);
			return res.status(err.statusCode || 400).json({ message: messageObj?.message, lang: messageObj?.lang, code: messageObj?.code });
		});
};

module.exports = {
	requestWithdrawal,
	getWithdrawalFee,
	performWithdrawal,
	getAdminWithdrawals,
	getUserWithdrawals,
	cancelWithdrawal,
	performDirectWithdrawal,
	getWithdrawalMax,
	downloadWithdrawalsCsv,
	getUserWithdrawalCode
};

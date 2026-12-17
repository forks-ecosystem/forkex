'use strict';

// Контракт приоритета human-заявок над бот-заявками в матчинге.
//
// Инцидент 2026-12-16 23:52-23:53 (trade 19275/19276): user 58 выставил
// sell 3 LBTC @ 9.2e-5, user 57 — buy 3 LBTC @ 9.2e-5. В стакане также стоял
// maker-ордер бота 102 на sell @ 9.10005e-5 (чуть лучше цены человека).
// Матчер выбирал заявки только по цене и исполнял human-тейкера против бота,
// хотя встречная human-заявка уже была в книге. Человек не должен ждать,
// пока бот-маркетмейкер «перехватит» его сделку.
//
// Тест фиксирует, что в обоих движках (серверный createOrder для заявок
// пользователей и bot/internal/bot/order/matching.go) встречные human-заявки
// сортируются раньше бот-заявок, а внутри группы — по цене и времени.
// Динамическая проверка сценария 57/58/102 выполняется на временной БД.

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const SERVER_MATCHER = path.join(__dirname, '..', 'utils', 'hollaex-network-lib', 'index.js');
const BOT_MATCHER = path.join(__dirname, '..', '..', 'bot', 'internal', 'bot', 'order', 'matching.go');

const HUMAN_KEY = 'CASE WHEN COALESCE(bot_user_id, 0) = 0 AND COALESCE(config_id, 0) = 0';

function section(source, startMarker, endMarker, label) {
	const start = source.indexOf(startMarker);
	assert.ok(start >= 0, `${label}: не найден маркер начала`);
	const end = source.indexOf(endMarker, start);
	assert.ok(end > start, `${label}: не найден маркер конца`);
	return source.slice(start, end);
}

function assertHumanFirstQuery(block, priceDir, label) {
	assert.ok(block.includes(HUMAN_KEY), `${label}: human-заявки должны сортироваться отдельно`);
	const orderMatch = block.match(/ORDER BY([\s\S]*?)(?:LIMIT 50|`;)/);
	assert.ok(orderMatch, `${label}: не найден ORDER BY`);
	const order = orderMatch[1];
	const humanPos = order.indexOf(HUMAN_KEY);
	const pricePos = order.indexOf(`price ${priceDir}`);
	assert.ok(humanPos >= 0, `${label}: human-приоритет пропал из ORDER BY`);
	assert.ok(pricePos > humanPos, `${label}: human-приоритет должен идти до цены`);
	assert.ok(order.includes('created_at ASC'), `${label}: внутри группы нужен time priority`);
}

describe('matching: human-заявки приоритетнее ботов', () => {
	const serverSource = fs.readFileSync(SERVER_MATCHER, 'utf8');
	const botSource = fs.readFileSync(BOT_MATCHER, 'utf8');

	it('серверный createOrder: buy-тейкер сначала берёт human sell', () => {
		const buy = section(
			serverSource,
			"if (takerSide === 'buy') {",
			'} else {',
			'server buy'
		);
		assertHumanFirstQuery(buy, 'ASC', 'server buy');
	});

	it('серверный createOrder: sell-тейкер сначала берёт human buy', () => {
		const sell = section(
			serverSource,
			'} else {\n            // Sell order crosses with buys',
			'        const crossingOrders',
			'server sell'
		);
		assertHumanFirstQuery(sell, 'DESC', 'server sell');
	});

	it('бот-матчер: human-заявки раньше бот-ликвидности на обеих сторонах', () => {
		const buy = section(
			botSource,
			'if orderData.Side == "buy" {',
			'} else {',
			'bot buy'
		);
		const sell = section(
			botSource,
			'} else {\n\t\tquery = `',
			'\trows, err := r.db.Query',
			'bot sell'
		);
		assertHumanFirstQuery(buy, 'ASC', 'bot buy');
		assertHumanFirstQuery(sell, 'DESC', 'bot sell');
	});

	it('бот-тейкер по-прежнему не может матчить другого бота', () => {
		const load = section(botSource, 'func (r *OrderRepository) loadRestingOrders', 'rows, err := r.db.Query', 'bot load');
		const guards = load.match(/AND \(\$4 = 0 OR bot_user_id IS NULL OR bot_user_id = 0\)/g) || [];
		assert.strictEqual(guards.length, 2, 'нужен запрет bot-bot на обеих сторонах');
	});
});

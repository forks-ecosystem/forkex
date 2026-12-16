// server/utils/getTickersUtils.js
'use strict';

const { Trade, Order, Pair } = require('../db/models');
const { Op } = require('sequelize');

// Тикеры для GET /v2/tickers. Считаются по реальным сделкам за последние
// 24 часа и живому стакану. Раньше выбирались 1000 самых старых сделок за
// 30 дней, поэтому "last" оказывался ценой давней сделки (0.00008182 от
// 11 декабря), а не последней, и страница Markets расходилась с графиком.
const getTickersUtils = async () => {
  const now = new Date();
  const dayAgo = new Date(now.getTime() - 24 * 60 * 60 * 1000);
  const pairs = await Pair.findAll({
    where: { active: true, is_public: true },
    raw: true,
  });

  const tickers = {};
  for (const pair of pairs) {
    const symbol = String(pair.symbol || pair.name || '')
      .toLowerCase()
      .replace(/\//g, '-');
    if (!symbol) continue;
    try {
      tickers[symbol] = await buildTicker({ pair, symbol, dayAgo, now });
    } catch (err) {
      console.error(`[tickers] ${symbol}: ${err.message}`);
      tickers[symbol] = emptyTicker(symbol, pair.estimated_price, now);
    }
  }
  return tickers;
};

async function buildTicker({ pair, symbol, dayAgo, now }) {
  const [lastTrade, trades24h, openOrders] = await Promise.all([
    Trade.findOne({
      where: { symbol },
      order: [['timestamp', 'DESC']],
      raw: true,
    }),
    Trade.findAll({
      where: { symbol, timestamp: { [Op.gte]: dayAgo } },
      order: [['timestamp', 'ASC']],
      raw: true,
    }),
    Order.findAll({
      where: {
        pair_id: pair.id,
        status: { [Op.in]: ['open', 'partially-filled', 'filling'] },
      },
      attributes: ['side', 'price'],
      raw: true,
    }),
  ]);

  let bestBid = 0;
  let bestAsk = 0;
  let askMin = Infinity;
  for (const order of openOrders) {
    const price = parseFloat(order.price);
    if (!Number.isFinite(price) || price <= 0) continue;
    if (order.side === 'buy' && price > bestBid) bestBid = price;
    if (order.side === 'sell' && price < askMin) askMin = price;
  }
  if (askMin !== Infinity) bestAsk = askMin;

  const lastPrice = lastTrade ? parseFloat(lastTrade.price) || 0 : 0;
  const estimated = parseFloat(pair.estimated_price) || 0;
  const last = lastPrice || estimated;

  let open = last;
  let high = last;
  let low = last;
  let volume = 0;
  let avgPrice = last;
  let change = 0;

  if (trades24h.length > 0) {
    open = parseFloat(trades24h[0].price) || last;
    high = 0;
    low = Infinity;
    let totalValue = 0;
    for (const trade of trades24h) {
      const price = parseFloat(trade.price) || 0;
      const size = parseFloat(trade.size) || 0;
      if (price > high) high = price;
      if (price < low) low = price;
      volume += size;
      totalValue += price * size;
    }
    if (low === Infinity) low = last;
    if (high === 0) high = last;
    if (volume > 0) avgPrice = totalValue / volume;
    if (open > 0) change = ((last - open) / open) * 100;
  }

  return {
    symbol,
    last: last.toFixed(8),
    high: high.toFixed(8),
    low: low.toFixed(8),
    open: open.toFixed(8),
    close: last.toFixed(8),
    volume: volume.toFixed(8),
    avg_price: avgPrice.toFixed(8),
    price_change: change.toFixed(2) + '%',
    bid: bestBid.toFixed(8),
    ask: bestAsk.toFixed(8),
    timestamp: lastTrade ? new Date(lastTrade.timestamp).toISOString() : now.toISOString(),
  };
}

function emptyTicker(symbol, estimatedPrice, now) {
  const price = parseFloat(estimatedPrice) || 0;
  const p = price.toFixed(8);
  return {
    symbol,
    last: p,
    high: p,
    low: p,
    open: p,
    close: p,
    volume: '0.00000000',
    avg_price: p,
    price_change: '0.00%',
    bid: '0.00000000',
    ask: '0.00000000',
    timestamp: now.toISOString(),
  };
}

module.exports = { getTickersUtils };

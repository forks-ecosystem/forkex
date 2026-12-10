'use strict';

const { Order, Pair } = require('../db/models');
const { Op } = require('sequelize');

// Статусы, при которых заявка ещё стоит в стакане и должна учитываться
// в счётчике открытых ордеров. Частично исполненная заявка остаётся
// активной: её исходный size сохраняется, а исполненный объём — в
// accepted_amount (см. matching engine в hollaex-network-lib).
const ACTIVE_ORDER_STATUSES = ['open', 'partially-filled', 'filling'];

const isOpenQuery = (open) => {
  if (open === true || open === 'true' || open === 1 || open === '1') return true;
  if (open === false || open === 'false' || open === 0 || open === '0') return false;
  return undefined;
};

const getOrdersUtils = async (params) => {
  const {
    user_id,
    symbol,
    side,
    status,
    open,
    start_date,
    end_date,
    order_by = 'created_at',
    order = 'desc',
    limit = 50,
    page = 1
  } = params.query;

  const where = {};
  if (user_id) where.user_id = user_id;
  if (symbol) where.symbol = symbol;
  if (side) where.side = side;
  if (status) where.status = status;

  const openFlag = isOpenQuery(open);
  if (openFlag === true) {
    where.status = { [Op.in]: ACTIVE_ORDER_STATUSES };
  } else if (openFlag === false) {
    where.status = { [Op.notIn]: ACTIVE_ORDER_STATUSES };
  }

  if (start_date || end_date) {
    where.created_at = {};
    if (start_date) where.created_at[Op.gte] = new Date(start_date);
    if (end_date) where.created_at[Op.lte] = new Date(end_date);
  }

  const allowedOrderBy = ['id', 'created_at', 'updated_at', 'price', 'size'];
  const orderBy = allowedOrderBy.includes(order_by) ? order_by : 'created_at';
  const orderDir = String(order).toLowerCase() === 'asc' ? 'ASC' : 'DESC';

  try {
    const orders = await Order.findAll({
      where,
      include: [{
        model: Pair,
        as: 'Pair',
        attributes: ['name']
      }],
      order: [[orderBy, orderDir]],
      limit: parseInt(limit, 10),
      offset: (parseInt(page, 10) - 1) * parseInt(limit, 10)
    });

    return {
      data: orders.map(o => ({
        id: String(o.id),
        order_id: o.order_id,
        user_id: o.user_id,
        created_by: o.user_id,
        network_id: o.user_id,
        pair: o.symbol || o.Pair?.symbol,
        symbol: o.symbol,
        side: o.side,
        price: Number(o.price),
        size: Number(o.size),
        filled: Number(o.accepted_amount) || 0,
        status: o.status,
        created_at: o.created_at,
        updated_at: o.updated_at
      }))
    };
  } catch (err) {
    console.error('GET /orders error', err);
    throw new Error('Failed to fetch orders');
  }
};

module.exports = {
  getOrdersUtils
};

/**
 * Orders API.
 *
 * Writes emit an order_created log line, which the CloudWatch
 * log metric filter turns into the ShopEase/Application
 * OrdersCreated metric. That is also what makes a disaster
 * recovery drill measurable: comparing the last order ID
 * accepted in Mumbai against the last order present in
 * Hyderabad gives the real RPO in rows rather than in
 * assumptions.
 */

import { isReadOnly, query } from '../config/database.js';
import { getInstanceIdentity } from '../lib/instance.js';
import { logger, METRIC_EVENTS } from '../lib/logger.js';
import { recordOrder } from '../lib/sessions.js';

const ORDER_COLUMNS = `id,
       customer_name AS customerName,
       product,
       quantity,
       created_at AS createdAt`;

const MAX_QUANTITY = 4294967295;
const MAX_LIMIT = 200;

function parseId(value) {
  if (typeof value !== 'string' || !/^\d+$/.test(value)) return null;
  const id = Number(value);
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}

function validateOrder(body) {
  const customerName = typeof body?.customerName === 'string' ? body.customerName.trim() : '';
  const product = typeof body?.product === 'string' ? body.product.trim() : '';
  const quantity = body?.quantity;
  const errors = [];

  if (!customerName) errors.push('customerName must be a non-empty string.');
  else if (customerName.length > 150) errors.push('customerName must be 150 characters or fewer.');

  if (!product) errors.push('product must be a non-empty string.');
  else if (product.length > 150) errors.push('product must be 150 characters or fewer.');

  if (!Number.isInteger(quantity) || quantity <= 0 || quantity > MAX_QUANTITY) {
    errors.push(`quantity must be an integer between 1 and ${MAX_QUANTITY}.`);
  }

  return { customerName, product, quantity, errors };
}

export async function createOrder(req, res, next) {
  // Fail fast with a clear message rather than letting MySQL
  // reject the write with something cryptic.
  if (isReadOnly()) {
    return res.status(503).json({
      error: 'This region is serving from a read replica, so it cannot accept new orders.',
      hint: 'Promote the replica during a failover to make this region writable.',
    });
  }

  const { customerName, product, quantity, errors } = validateOrder(req.body);
  if (errors.length) {
    return res.status(400).json({ error: 'Invalid order.', details: errors });
  }

  try {
    const result = await query(
      'INSERT INTO orders (customer_name, product, quantity) VALUES (?, ?, ?)',
      [customerName, product, quantity],
    );

    const [order] = await query(
      `SELECT ${ORDER_COLUMNS} FROM orders WHERE id = ?`,
      [result.insertId],
    );

    recordOrder();

    const identity = await getInstanceIdentity();

    // Picked up by the OrdersCreated metric filter.
    logger.info(METRIC_EVENTS.orderCreated, {
      orderId: result.insertId,
      product,
      quantity,
      instanceId: identity.instanceId,
      availabilityZone: identity.availabilityZone,
    });

    return res.status(201).json(order);
  } catch (error) {
    return next(error);
  }
}

export async function getOrders(req, res, next) {
  const requestedLimit = Number.parseInt(req.query.limit ?? '50', 10);
  const limit = Number.isInteger(requestedLimit)
    ? Math.min(Math.max(requestedLimit, 1), MAX_LIMIT)
    : 50;

  try {
    // LIMIT is interpolated rather than bound. mysql2 sends
    // prepared-statement parameters in a way MySQL rejects for
    // LIMIT on some versions ("Incorrect arguments to
    // mysqld_stmt_execute"), and the behaviour differs between
    // releases. Interpolation is safe here precisely because
    // limit has already been forced through parseInt and
    // clamped to 1..MAX_LIMIT above, so it can only ever be a
    // small integer. Every value that comes from a user stays
    // bound.
    const orders = await query(
      `SELECT ${ORDER_COLUMNS} FROM orders ORDER BY id DESC LIMIT ${limit}`,
    );

    return res.json({
      count: orders.length,
      limit,
      orders,
    });
  } catch (error) {
    return next(error);
  }
}

export async function getOrderById(req, res, next) {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'The order ID must be a positive integer.' });

  try {
    const [order] = await query(`SELECT ${ORDER_COLUMNS} FROM orders WHERE id = ?`, [id]);
    if (!order) return res.status(404).json({ error: 'Order not found.' });
    return res.json(order);
  } catch (error) {
    return next(error);
  }
}

export async function deleteOrder(req, res, next) {
  if (isReadOnly()) {
    return res.status(503).json({
      error: 'This region is serving from a read replica, so it cannot delete orders.',
    });
  }

  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'The order ID must be a positive integer.' });

  try {
    const result = await query('DELETE FROM orders WHERE id = ?', [id]);
    if (result.affectedRows === 0) return res.status(404).json({ error: 'Order not found.' });

    logger.info('order_deleted', { orderId: id });
    return res.json({ message: 'Order deleted.', id });
  } catch (error) {
    return next(error);
  }
}

/**
 * Order statistics, including the highest order ID.
 *
 * That last number is the one a disaster recovery drill needs:
 * read it in both regions and the difference is the data the
 * failover actually lost.
 */
export async function getOrderStats(_req, res, next) {
  try {
    const [stats] = await query(
      `SELECT COUNT(*)            AS totalOrders,
              COALESCE(MAX(id), 0) AS highestOrderId,
              COALESCE(SUM(quantity), 0) AS totalItems,
              MAX(created_at)      AS latestOrderAt
         FROM orders`,
    );

    const identity = await getInstanceIdentity();

    return res.json({
      totalOrders: Number(stats.totalOrders),
      highestOrderId: Number(stats.highestOrderId),
      totalItems: Number(stats.totalItems),
      latestOrderAt: stats.latestOrderAt,

      servedBy: {
        regionRole: process.env.DEPLOYMENT_ROLE || 'primary',
        region: identity.region,
        availabilityZone: identity.availabilityZone,
        instanceId: identity.instanceId,
      },

      readOnly: isReadOnly(),
      note: 'Compare highestOrderId between the two regions to measure the real RPO after a failover.',
    });
  } catch (error) {
    return next(error);
  }
}

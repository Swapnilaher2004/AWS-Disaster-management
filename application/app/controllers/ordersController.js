import { query } from '../config/database.js';

function parseId(value) {
  if (!/^\d+$/.test(value)) return null;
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
  if (!Number.isInteger(quantity) || quantity <= 0 || quantity > 4294967295) {
    errors.push('quantity must be a positive integer that fits the database column.');
  }

  return { customerName, product, quantity, errors };
}

export async function createOrder(req, res, next) {
  const { customerName, product, quantity, errors } = validateOrder(req.body);
  if (errors.length) return res.status(400).json({ error: 'Invalid order.', details: errors });

  try {
    const result = await query(
      'INSERT INTO orders (customer_name, product, quantity) VALUES (?, ?, ?)',
      [customerName, product, quantity],
    );
    const [order] = await query(
      'SELECT id, customer_name AS customerName, product, quantity, created_at AS createdAt FROM orders WHERE id = ?',
      [result.insertId],
    );
    return res.status(201).json(order);
  } catch (error) {
    return next(error);
  }
}

export async function getOrders(_req, res, next) {
  try {
    const orders = await query(
      'SELECT id, customer_name AS customerName, product, quantity, created_at AS createdAt FROM orders ORDER BY created_at DESC, id DESC',
    );
    return res.json(orders);
  } catch (error) {
    return next(error);
  }
}

export async function getOrderById(req, res, next) {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'Order ID must be a positive integer.' });

  try {
    const [order] = await query(
      'SELECT id, customer_name AS customerName, product, quantity, created_at AS createdAt FROM orders WHERE id = ?',
      [id],
    );
    if (!order) return res.status(404).json({ error: 'Order not found.' });
    return res.json(order);
  } catch (error) {
    return next(error);
  }
}

export async function deleteOrder(req, res, next) {
  const id = parseId(req.params.id);
  if (!id) return res.status(400).json({ error: 'Order ID must be a positive integer.' });

  try {
    const result = await query('DELETE FROM orders WHERE id = ?', [id]);
    if (result.affectedRows === 0) return res.status(404).json({ error: 'Order not found.' });
    return res.json({ message: 'Order deleted successfully.', id });
  } catch (error) {
    return next(error);
  }
}

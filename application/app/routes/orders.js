import { Router } from 'express';
import {
  createOrder,
  deleteOrder,
  getOrderById,
  getOrders,
  getOrderStats,
} from '../controllers/ordersController.js';

const router = Router();

router.get('/', getOrders);
router.post('/', createOrder);

// Declared before /:id so "stats" is not parsed as an order ID.
router.get('/stats', getOrderStats);

router.get('/:id', getOrderById);
router.delete('/:id', deleteOrder);

export default router;

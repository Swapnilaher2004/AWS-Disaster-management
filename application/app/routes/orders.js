import { Router } from 'express';
import { createOrder, deleteOrder, getOrderById, getOrders } from '../controllers/ordersController.js';

const router = Router();

router.post('/', createOrder);
router.get('/', getOrders);
router.get('/:id', getOrderById);
router.delete('/:id', deleteOrder);

export default router;

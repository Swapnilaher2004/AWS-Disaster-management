import { Router } from 'express';
import { liveness, readiness } from '../controllers/healthController.js';

const router = Router();

// The ALB target group checks this path.
router.get('/', liveness);

// Deeper check, including the database. For humans and drills.
router.get('/ready', readiness);

export default router;

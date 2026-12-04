import { Router } from 'express';
import { createUpload, deleteUpload, listUploads } from '../controllers/uploadsController.js';

const router = Router();

router.get('/', listUploads);
router.post('/', createUpload);
router.delete('/:filename', deleteUpload);

export default router;

import 'dotenv/config';
import http from 'node:http';
import cors from 'cors';
import express from 'express';
import helmet from 'helmet';
import ordersRouter from './routes/orders.js';
import { checkDatabaseConnection, closeDatabase, initializeDatabase } from './config/database.js';

const app = express();
const port = Number.parseInt(process.env.PORT || '3000', 10);
const allowedOrigins = (process.env.CORS_ORIGIN || '*').split(',').map((origin) => origin.trim()).filter(Boolean);

app.disable('x-powered-by');
app.use(helmet());
app.use(cors({
  origin: allowedOrigins.includes('*') ? '*' : allowedOrigins,
}));
app.use(express.json({ limit: '32kb' }));

app.get('/health', async (_req, res) => {
  const databaseConnected = await checkDatabaseConnection();
  return res.status(databaseConnected ? 200 : 503).json({
    application: 'ShopEase',
    status: databaseConnected ? 'ok' : 'unavailable',
    timestamp: new Date().toISOString(),
    database: databaseConnected ? 'connected' : 'unavailable',
  });
});

app.use('/api/orders', ordersRouter);
app.use((_req, res) => res.status(404).json({ error: 'Route not found.' }));

app.use((error, _req, res, _next) => {
  if (error instanceof SyntaxError && error.status === 400 && 'body' in error) {
    return res.status(400).json({ error: 'Request body must contain valid JSON.' });
  }
  const status = Number.isInteger(error.status) && error.status >= 400 && error.status < 600 ? error.status : 500;
  if (status === 500) console.error(`Request failed: ${error.message}`);
  return res.status(status).json({
    error: status === 500 ? 'An unexpected error occurred.' : error.message,
  });
});

const server = http.createServer(app);
let shuttingDown = false;

server.listen(port, '0.0.0.0', () => {
  console.info(`ShopEase API listening on 0.0.0.0:${port} (${process.env.NODE_ENV || 'development'}).`);
  void initializeDatabase();
});

function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  console.info(`${signal} received; shutting down ShopEase API.`);
  const forceExit = setTimeout(() => {
    console.error('Graceful shutdown timed out.');
    process.exit(1);
  }, 30000);
  forceExit.unref();

  server.close(async (error) => {
    try {
      await closeDatabase();
      if (error) throw error;
      clearTimeout(forceExit);
      console.info('ShopEase API stopped cleanly.');
      process.exitCode = 0;
    } catch (shutdownError) {
      console.error(`Shutdown encountered an error: ${shutdownError.message}`);
      process.exitCode = 1;
    }
  });
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));

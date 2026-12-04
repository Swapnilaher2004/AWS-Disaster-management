/**
 * ShopEase application server.
 *
 * Listens on an unprivileged port behind nginx, which is what
 * the load balancer actually talks to. nginx serves as the
 * reverse proxy and the load balancer target; this process
 * never needs root and never faces the internet directly.
 *
 * The server starts listening BEFORE the database is reachable,
 * on purpose. See controllers/healthController.js for why that
 * matters to both Auto Scaling and terraform apply.
 */

import 'dotenv/config';

import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import cors from 'cors';
import express from 'express';
import helmet from 'helmet';

import {
  closeDatabase,
  initializeDatabase,
} from './config/database.js';

import healthRouter from './routes/health.js';
import infoRouter from './routes/info.js';
import ordersRouter from './routes/orders.js';
import uploadsRouter from './routes/uploads.js';

import { getDeploymentRole, getInstanceIdentity } from './lib/instance.js';
import { logger } from './lib/logger.js';
import { startSessionMetrics, stopSessionMetrics, touchSession } from './lib/sessions.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const app = express();
const port = Number.parseInt(process.env.PORT || '3000', 10);
const shutdownTimeoutMs = Number.parseInt(process.env.SHUTDOWN_TIMEOUT_MS || '25000', 10);

const allowedOrigins = (process.env.CORS_ORIGIN || '*')
  .split(',')
  .map((origin) => origin.trim())
  .filter(Boolean);

// --------------------------------------------------
// Middleware
// --------------------------------------------------

// Behind an ALB and nginx, so the client address arrives in
// X-Forwarded-For. Without this every request looks like it
// came from the proxy, which would collapse the session count
// to one.
app.set('trust proxy', true);
app.disable('x-powered-by');

app.use(helmet({
  // The landing page is self-contained but uses an inline
  // script, so inline script is permitted and nothing else is.
  contentSecurityPolicy: {
    directives: {
      defaultSrc: ["'self'"],
      scriptSrc: ["'self'", "'unsafe-inline'"],
      styleSrc: ["'self'", "'unsafe-inline'"],
      imgSrc: ["'self'", 'data:'],
      connectSrc: ["'self'"],
      objectSrc: ["'none'"],
      frameAncestors: ["'none'"],
    },
  },
}));

app.use(cors({
  origin: allowedOrigins.includes('*') ? '*' : allowedOrigins,
}));

app.use(express.json({ limit: '512kb' }));

// Feeds the ActiveSessions custom metric. Health checks are
// skipped so the load balancer's own probes are not counted as
// customer sessions.
app.use((req, _res, next) => {
  if (!req.path.startsWith('/health')) touchSession(req.ip);
  next();
});

// --------------------------------------------------
// Routes
// --------------------------------------------------

app.use('/health', healthRouter);
app.use('/api/info', infoRouter);
app.use('/api/orders', ordersRouter);
app.use('/api/uploads', uploadsRouter);

// The landing page. Static, served from this process, and it
// reports which region and instance answered, which is how a
// failover drill becomes visible.
app.use(express.static(path.join(__dirname, 'public'), {
  index: 'index.html',
  maxAge: '5m',
  etag: true,
}));

app.use((req, res) => {
  res.status(404).json({
    error: 'Route not found.',
    path: req.path,
    available: ['/', '/health', '/health/ready', '/api/info', '/api/orders', '/api/orders/stats', '/api/uploads'],
  });
});

// --------------------------------------------------
// Error handler
// --------------------------------------------------

app.use((error, req, res, _next) => {
  if (error instanceof SyntaxError && error.status === 400 && 'body' in error) {
    return res.status(400).json({ error: 'The request body must contain valid JSON.' });
  }

  const status = Number.isInteger(error.status) && error.status >= 400 && error.status < 600
    ? error.status
    : 500;

  if (status >= 500) {
    logger.error('request_failed', {
      method: req.method,
      path: req.path,
      status,
      message: error.message,
    });
  }

  return res.status(status).json({
    // Internal failures must not leak a stack trace or a SQL
    // error to the client.
    error: status === 500 ? 'An unexpected error occurred.' : error.message,
  });
});

// --------------------------------------------------
// Start
// --------------------------------------------------

const server = http.createServer(app);
server.keepAliveTimeout = 65000;
server.headersTimeout = 66000;

server.listen(port, '0.0.0.0', async () => {
  const identity = await getInstanceIdentity();

  logger.info('server_started', {
    port,
    regionRole: getDeploymentRole(),
    region: identity.region,
    availabilityZone: identity.availabilityZone,
    instanceId: identity.instanceId,
    nodeVersion: process.version,
  });

  startSessionMetrics();

  // Not awaited: the server is already accepting connections
  // and answering the load balancer health check while this
  // retries in the background.
  void initializeDatabase();
});

// --------------------------------------------------
// Graceful shutdown
//
// Auto Scaling sends SIGTERM when it terminates an instance,
// during a scale-in and during an instance refresh. Draining
// in-flight requests before exiting is what keeps a routine
// scale-in from showing up as 5XX errors for real customers.
// The target group's 30 second deregistration delay covers the
// same window from the load balancer's side.
// --------------------------------------------------

let shuttingDown = false;

function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;

  logger.info('shutdown_started', { signal });
  stopSessionMetrics();

  const forceExit = setTimeout(() => {
    logger.error('shutdown_timed_out', { timeoutMs: shutdownTimeoutMs });
    process.exit(1);
  }, shutdownTimeoutMs);

  forceExit.unref();

  server.close(async (closeError) => {
    try {
      await closeDatabase();
      if (closeError) throw closeError;

      clearTimeout(forceExit);
      logger.info('shutdown_complete', { signal });
      process.exitCode = 0;
    } catch (error) {
      logger.error('shutdown_failed', { message: error.message });
      process.exitCode = 1;
    }
  });
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));

process.on('unhandledRejection', (reason) => {
  logger.error('unhandled_rejection', {
    message: reason instanceof Error ? reason.message : String(reason),
  });
});

process.on('uncaughtException', (error) => {
  logger.error('uncaught_exception', { message: error.message, stack: error.stack });
  shutdown('uncaughtException');
});

export default app;

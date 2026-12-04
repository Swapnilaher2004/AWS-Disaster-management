/**
 * Database connection.
 *
 * Credentials come from Secrets Manager, looked up by secret
 * NAME rather than ARN. That is deliberate: the secret is
 * replicated to the DR region under the same name, so one
 * golden AMI resolves the right credentials whether it boots
 * in Mumbai or Hyderabad.
 *
 * DB_HOST overrides the host stored in the secret. The DR fleet
 * uses it to point at its local read replica, because the
 * replicated secret still records the Mumbai endpoint.
 *
 * DB_READ_ONLY tells the application its database is a replica,
 * so it does not try to create tables on something that will
 * reject every write.
 */

import { SecretsManagerClient, GetSecretValueCommand } from '@aws-sdk/client-secrets-manager';
import mysql from 'mysql2/promise';
import { logger, METRIC_EVENTS } from '../lib/logger.js';

const RETRY_BASE_DELAY_MS = 2000;
const RETRY_MAX_DELAY_MS = 30000;
const TRANSIENT_ERROR_CODES = new Set([
  'ECONNREFUSED',
  'ETIMEDOUT',
  'ECONNRESET',
  'EHOSTUNREACH',
  'ENOTFOUND',
  'EPIPE',
  'PROTOCOL_CONNECTION_LOST',
  'ER_CON_COUNT_ERROR',
  'ER_TOO_MANY_USER_CONNECTIONS',
]);

let pool;
let ready = false;
let stopping = false;
let initializationPromise;
let cachedConfig;
let lastError;
let attemptCount = 0;

const readOnly = String(process.env.DB_READ_ONLY || 'false').toLowerCase() === 'true';

function getLocalConfig() {
  const { DB_HOST, DB_USER, DB_PASSWORD, DB_NAME } = process.env;

  if (!DB_HOST || !DB_USER || DB_PASSWORD === undefined || !DB_NAME) {
    throw new Error(
      'No DB_SECRET_ID is set and the local fallback is incomplete. '
      + 'Set DB_SECRET_ID for AWS, or DB_HOST, DB_USER, DB_PASSWORD and DB_NAME for local development.',
    );
  }

  return {
    host: DB_HOST,
    port: Number.parseInt(process.env.DB_PORT || '3306', 10),
    user: DB_USER,
    password: DB_PASSWORD,
    database: DB_NAME,
  };
}

async function getConfigFromSecret(secretId) {
  const client = new SecretsManagerClient({
    ...(process.env.AWS_REGION ? { region: process.env.AWS_REGION } : {}),
  });

  try {
    const response = await client.send(new GetSecretValueCommand({ SecretId: secretId }));
    if (!response.SecretString) throw new Error('The secret holds no SecretString value.');

    const secret = JSON.parse(response.SecretString);

    // A non-empty DB_HOST wins over the secret. This single line
    // is what lets the DR fleet use the replicated credentials
    // against its own local replica.
    const hostOverride = (process.env.DB_HOST || '').trim();
    const host = hostOverride || secret.host;

    const config = {
      host,
      port: Number.parseInt(String(secret.port ?? process.env.DB_PORT ?? 3306), 10),
      user: secret.username,
      password: secret.password,
      database: secret.dbname ?? secret.database ?? process.env.DB_NAME ?? 'shopease',
    };

    if (!config.host || !config.user || typeof config.password !== 'string'
        || !config.database || !Number.isInteger(config.port)) {
      throw new Error('The secret is missing a valid host, username, password, database or port.');
    }

    if (hostOverride && hostOverride !== secret.host) {
      logger.info('database_host_override', {
        secretHost: secret.host,
        usingHost: hostOverride,
        reason: 'DB_HOST is set, which is how the DR fleet targets its local replica',
      });
    }

    return config;
  } finally {
    client.destroy();
  }
}

async function getDatabaseConfig() {
  if (cachedConfig) return cachedConfig;

  const secretId = process.env.DB_SECRET_ID || process.env.DB_SECRET_ARN;
  cachedConfig = secretId ? await getConfigFromSecret(secretId) : getLocalConfig();
  return cachedConfig;
}

function createPool(config) {
  return mysql.createPool({
    ...config,
    waitForConnections: true,
    connectionLimit: Number.parseInt(process.env.DB_POOL_SIZE || '10', 10),
    maxIdle: Number.parseInt(process.env.DB_MAX_IDLE || '5', 10),
    idleTimeout: 60000,
    queueLimit: 0,
    connectTimeout: 10000,
    enableKeepAlive: true,
    keepAliveInitialDelay: 10000,
    timezone: 'Z',
    charset: 'utf8mb4_unicode_ci',
  });
}

const SCHEMA = `CREATE TABLE IF NOT EXISTS orders (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  customer_name VARCHAR(150) NOT NULL,
  product VARCHAR(150) NOT NULL,
  quantity INT UNSIGNED NOT NULL,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  INDEX idx_orders_created_at (created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`;

async function connectOnce() {
  const config = await getDatabaseConfig();
  if (!pool) pool = createPool(config);

  const connection = await pool.getConnection();

  try {
    if (readOnly) {
      // A read replica rejects DDL, so verify the table is
      // there instead of trying to create it.
      await connection.query('SELECT 1 FROM orders LIMIT 1').catch(() => {
        logger.warn('database_schema_unverified', {
          message: 'The orders table is not readable yet. Replication may still be catching up.',
        });
      });
    } else {
      await connection.query(SCHEMA);
    }
  } finally {
    connection.release();
  }

  return config;
}

/**
 * Connects, retrying with backoff until it succeeds or the
 * process is shutting down.
 *
 * Crucially this does NOT block the HTTP server from starting.
 * The load balancer health check only reports process liveness,
 * so a database that is still coming up produces an instance
 * that is in service and reporting "degraded" rather than an
 * Auto Scaling Group that cannot reach healthy capacity and a
 * terraform apply that times out waiting for it.
 */
export async function initializeDatabase() {
  if (initializationPromise) return initializationPromise;

  initializationPromise = (async () => {
    while (!ready && !stopping) {
      attemptCount += 1;

      try {
        const config = await connectOnce();
        ready = true;
        lastError = undefined;

        logger.info('database_connected', {
          host: config.host,
          database: config.database,
          readOnly,
          attempts: attemptCount,
        });
      } catch (error) {
        lastError = error.message;

        logger.error(METRIC_EVENTS.databaseError, {
          phase: 'initialization',
          attempt: attemptCount,
          code: error.code,
          message: error.message,
        });

        // Exponential backoff, capped. A tight retry loop
        // against a database that is still provisioning just
        // fills the log.
        const delay = Math.min(RETRY_BASE_DELAY_MS * 2 ** Math.min(attemptCount - 1, 4), RETRY_MAX_DELAY_MS);

        await new Promise((resolve) => {
          const timer = setTimeout(resolve, delay);
          timer.unref();
        });
      }
    }
  })();

  return initializationPromise;
}

export function isDatabaseReady() {
  return ready;
}

export function getDatabaseStatus() {
  return {
    ready,
    readOnly,
    host: cachedConfig?.host ?? null,
    database: cachedConfig?.database ?? null,
    connectionAttempts: attemptCount,
    lastError: ready ? null : (lastError ?? null),
  };
}

/** Pings the pool. Used by the readiness probe, not by the load balancer health check. */
export async function checkDatabaseConnection() {
  if (!ready || !pool) return false;

  let connection;
  try {
    connection = await pool.getConnection();
    await connection.ping();
    return true;
  } catch (error) {
    logger.warn('database_ping_failed', { code: error.code, message: error.message });
    return false;
  } finally {
    connection?.release();
  }
}

export async function query(sql, values = []) {
  if (!ready || !pool) {
    const error = new Error('The database is temporarily unavailable.');
    error.status = 503;
    throw error;
  }

  try {
    const [result] = await pool.execute(sql, values);
    return result;
  } catch (error) {
    if (TRANSIENT_ERROR_CODES.has(error.code)) {
      // The pool has lost the server. Drop back to the retry
      // loop so the instance recovers on its own, for instance
      // after a Multi-AZ failover moves the writer.
      ready = false;
      lastError = error.message;
      initializationPromise = undefined;
      void initializeDatabase();

      logger.error(METRIC_EVENTS.databaseError, {
        phase: 'query',
        code: error.code,
        message: error.message,
      });

      const unavailable = new Error('The database is temporarily unavailable.');
      unavailable.status = 503;
      throw unavailable;
    }

    if (readOnly && (error.code === 'ER_READ_ONLY_MODE' || /read[- ]only/i.test(error.message))) {
      const readOnlyError = new Error(
        'This region is serving from a read replica, so writes are not accepted. '
        + 'Promote the replica to accept writes.',
      );
      readOnlyError.status = 503;
      throw readOnlyError;
    }

    logger.error(METRIC_EVENTS.databaseError, {
      phase: 'query',
      code: error.code,
      message: error.message,
    });

    throw error;
  }
}

export function isReadOnly() {
  return readOnly;
}

export async function closeDatabase() {
  stopping = true;
  ready = false;

  if (pool) {
    await pool.end().catch(() => {});
    pool = undefined;
  }
}

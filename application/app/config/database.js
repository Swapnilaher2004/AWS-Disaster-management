import { SecretsManagerClient, GetSecretValueCommand } from '@aws-sdk/client-secrets-manager';
import mysql from 'mysql2/promise';

const retryDelayMs = 5000;
let pool;
let initialized = false;
let initializationPromise;
let cachedConfig;
let stopping = false;

function getLocalConfig() {
  const { DB_HOST, DB_USER, DB_PASSWORD, DB_NAME } = process.env;
  if (!DB_HOST || !DB_USER || DB_PASSWORD === undefined || !DB_NAME) {
    throw new Error('Local database configuration is incomplete. Set DB_HOST, DB_USER, DB_PASSWORD, and DB_NAME.');
  }

  return {
    host: DB_HOST,
    port: Number.parseInt(process.env.DB_PORT || '3306', 10),
    user: DB_USER,
    password: DB_PASSWORD,
    database: DB_NAME,
  };
}

async function getDatabaseConfig() {
  if (cachedConfig) return cachedConfig;
  const secretArn = process.env.DB_SECRET_ARN;

  if (!secretArn) {
    cachedConfig = getLocalConfig();
    return cachedConfig;
  }

  const client = new SecretsManagerClient({
    ...(process.env.AWS_REGION ? { region: process.env.AWS_REGION } : {}),
  });

  try {
    const response = await client.send(new GetSecretValueCommand({ SecretId: secretArn }));
    if (!response.SecretString) throw new Error('Secret does not contain a SecretString value.');

    const secret = JSON.parse(response.SecretString);
    const config = {
      host: secret.host,
      port: Number.parseInt(String(secret.port ?? 3306), 10),
      user: secret.username,
      password: secret.password,
      database: secret.dbname ?? secret.database ?? process.env.DB_NAME ?? 'shopease',
    };
    if (!config.host || !config.user || typeof config.password !== 'string' || !config.database || !Number.isInteger(config.port)) {
      throw new Error('Secret is missing a valid host, username, password, database, or port.');
    }
    cachedConfig = config;
    return config;
  } finally {
    client.destroy();
  }
}

function getPool() {
  if (!pool) throw new Error('Database is not initialized.');
  return pool;
}

export async function initializeDatabase() {
  if (initializationPromise) return initializationPromise;
  initializationPromise = (async () => {
    while (!initialized && !stopping) {
      try {
        const config = await getDatabaseConfig();
        if (!pool) {
          pool = mysql.createPool({
            ...config,
            waitForConnections: true,
            connectionLimit: Number.parseInt(process.env.DB_POOL_SIZE || '10', 10),
            maxIdle: 5,
            idleTimeout: 60000,
            queueLimit: 0,
            connectTimeout: 10000,
            enableKeepAlive: true,
          });
        }
        const connection = await pool.getConnection();
        try {
          await connection.query(`CREATE TABLE IF NOT EXISTS orders (
            id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
            customer_name VARCHAR(150) NOT NULL,
            product VARCHAR(150) NOT NULL,
            quantity INT UNSIGNED NOT NULL,
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
          )`);
        } finally {
          connection.release();
        }
        initialized = true;
        console.info('Database connection established and orders table is ready.');
      } catch (error) {
        console.error(`Database initialization failed; retrying in ${retryDelayMs / 1000}s: ${error.message}`);
        await new Promise((resolve) => {
          const timer = setTimeout(resolve, retryDelayMs);
          timer.unref();
        });
      }
    }
  })().finally(() => {
    initializationPromise = undefined;
  });
  return initializationPromise;
}

export function isDatabaseReady() {
  return initialized;
}

export async function checkDatabaseConnection() {
  if (!initialized || !pool) return false;
  let connection;
  try {
    connection = await pool.getConnection();
    await connection.ping();
    return true;
  } catch {
    return false;
  } finally {
    connection?.release();
  }
}

export async function query(sql, values = []) {
  if (!initialized || !pool) {
    const error = new Error('Database is temporarily unavailable.');
    error.status = 503;
    throw error;
  }
  try {
    const [result] = await getPool().execute(sql, values);
    return result;
  } catch (error) {
    if (['ECONNREFUSED', 'ETIMEDOUT', 'ECONNRESET', 'EHOSTUNREACH', 'PROTOCOL_CONNECTION_LOST'].includes(error.code)) {
      const unavailable = new Error('Database is temporarily unavailable.');
      unavailable.status = 503;
      throw unavailable;
    }
    throw error;
  }
}

export async function closeDatabase() {
  stopping = true;
  initialized = false;
  if (pool) {
    await pool.end();
    pool = undefined;
  }
}

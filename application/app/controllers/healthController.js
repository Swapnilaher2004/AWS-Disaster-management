/**
 * Health endpoints.
 *
 * There are two, and the difference between them matters a
 * great deal:
 *
 * GET /health          Liveness. Answers 200 whenever the
 *                      process can serve HTTP. This is the
 *                      path the ALB target group checks.
 *
 * GET /health/ready    Readiness. Answers 503 when the
 *                      database is unreachable. For dashboards,
 *                      drills and humans.
 *
 * Why liveness must not depend on the database: the target
 * group health check decides whether an instance is in service.
 * If it failed whenever the database was briefly unreachable,
 * one database hiccup would mark every instance unhealthy at
 * once, Auto Scaling would terminate the whole fleet and
 * replace it with instances that fail the same check, and the
 * load balancer would have nothing left to send traffic to. A
 * database problem would become a total outage.
 *
 * It also breaks deployment. terraform apply waits for the
 * Auto Scaling Group to report healthy capacity, and RDS can
 * take longer to accept connections than the instances take to
 * boot, so a database-dependent liveness check turns a normal
 * first apply into a timeout.
 *
 * The readiness endpoint still surfaces the real state, and the
 * ShopEase/Application DatabaseErrors metric alarms on it, so
 * nothing is hidden by this split.
 */

import {
  checkDatabaseConnection,
  getDatabaseStatus,
  isDatabaseReady,
} from '../config/database.js';
import { getDeploymentRole, getInstanceIdentity } from '../lib/instance.js';
import { getActiveSessionCount } from '../lib/sessions.js';

const startedAt = Date.now();

/** Liveness. The ALB target group checks this path. */
export async function liveness(_req, res) {
  const databaseReady = isDatabaseReady();

  return res.status(200).json({
    application: 'ShopEase',
    status: 'ok',
    database: databaseReady ? 'connected' : 'connecting',
    degraded: !databaseReady,
    regionRole: getDeploymentRole(),
    region: process.env.DEPLOYMENT_REGION || process.env.AWS_REGION || 'unknown',
    uptimeSeconds: Math.round((Date.now() - startedAt) / 1000),
    timestamp: new Date().toISOString(),
  });
}

/** Readiness. Reports 503 when the database cannot be reached. */
export async function readiness(_req, res) {
  const [identity, databaseConnected] = await Promise.all([
    getInstanceIdentity(),
    checkDatabaseConnection(),
  ]);

  const database = getDatabaseStatus();

  return res.status(databaseConnected ? 200 : 503).json({
    application: 'ShopEase',
    status: databaseConnected ? 'ready' : 'not-ready',
    timestamp: new Date().toISOString(),

    regionRole: getDeploymentRole(),
    region: identity.region,
    availabilityZone: identity.availabilityZone,
    instanceId: identity.instanceId,

    database: {
      connected: databaseConnected,
      readOnly: database.readOnly,
      host: database.host,
      name: database.database,
      connectionAttempts: database.connectionAttempts,
      lastError: database.lastError,
    },

    activeSessions: getActiveSessionCount(),
    uptimeSeconds: Math.round((Date.now() - startedAt) / 1000),
  });
}

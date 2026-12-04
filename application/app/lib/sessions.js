/**
 * Session counter.
 *
 * The case study asks for a custom CloudWatch metric, and
 * "sessions currently active" is the one a retailer actually
 * watches during a flash sale. Request rate and CPU are
 * already covered by the load balancer and EC2 metrics.
 *
 * Deliberately per-instance and in-memory. A shared store
 * would mean Redis, another service to run and another thing
 * to fail; summing the per-instance values in CloudWatch gives
 * the fleet total for free.
 */

import { logger, METRIC_EVENTS } from './logger.js';

const SESSION_TTL_MS = Number.parseInt(process.env.SESSION_TTL_MS || '900000', 10);
const SNAPSHOT_INTERVAL_MS = Number.parseInt(process.env.SESSION_SNAPSHOT_INTERVAL_MS || '60000', 10);

const sessions = new Map();
let snapshotTimer;
let ordersSinceLastSnapshot = 0;

/** Records activity for a session key, usually the client IP. */
export function touchSession(key) {
  if (!key) return;
  sessions.set(key, Date.now());
}

export function recordOrder() {
  ordersSinceLastSnapshot += 1;
}

function pruneExpiredSessions() {
  const cutoff = Date.now() - SESSION_TTL_MS;
  for (const [key, lastSeen] of sessions) {
    if (lastSeen < cutoff) sessions.delete(key);
  }
}

export function getActiveSessionCount() {
  pruneExpiredSessions();
  return sessions.size;
}

/**
 * Emits one session_snapshot line per interval. A CloudWatch
 * log metric filter turns these into the ActiveSessions metric,
 * so the publishing interval is also the metric resolution.
 */
export function startSessionMetrics() {
  if (snapshotTimer) return;

  snapshotTimer = setInterval(() => {
    const activeSessions = getActiveSessionCount();

    logger.info(METRIC_EVENTS.sessionSnapshot, {
      activeSessions,
      ordersInInterval: ordersSinceLastSnapshot,
      intervalMs: SNAPSHOT_INTERVAL_MS,
    });

    ordersSinceLastSnapshot = 0;
  }, SNAPSHOT_INTERVAL_MS);

  // Must not hold the event loop open during a graceful stop.
  snapshotTimer.unref();
}

export function stopSessionMetrics() {
  if (!snapshotTimer) return;
  clearInterval(snapshotTimer);
  snapshotTimer = undefined;
}

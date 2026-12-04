/**
 * Deployment information.
 *
 * The landing page polls this, which is how a failover drill
 * becomes something you can watch: the region, Availability
 * Zone and instance ID on screen change from Mumbai to
 * Hyderabad as traffic moves, and the page says plainly whether
 * the database it is talking to accepts writes.
 */

import { getDatabaseStatus } from '../config/database.js';
import { getDeploymentRole, getInstanceIdentity } from '../lib/instance.js';
import { getActiveSessionCount } from '../lib/sessions.js';

const REGION_LABELS = {
  'ap-south-1': 'Mumbai',
  'ap-south-2': 'Hyderabad',
};

const startedAt = Date.now();

export async function getInfo(_req, res, next) {
  try {
    const identity = await getInstanceIdentity();
    const database = getDatabaseStatus();
    const role = getDeploymentRole();

    return res.json({
      application: 'ShopEase',
      note: 'Simulated e-commerce workload from a cloud engineering case study.',
      appVersion: process.env.APP_VERSION || 'unknown',

      deployment: {
        regionRole: role,
        isDisasterRecoverySite: role === 'dr',
        region: identity.region,
        regionLabel: REGION_LABELS[identity.region] || identity.region,
        availabilityZone: identity.availabilityZone,
        instanceId: identity.instanceId,
        instanceType: identity.instanceType,
        hostname: identity.hostname,
        runningOnAws: identity.onAws,
      },

      database: {
        connected: database.ready,
        acceptsWrites: database.ready && !database.readOnly,
        readOnlyReplica: database.readOnly,
        host: database.host,
        name: database.database,
      },

      storage: {
        assetsBucket: process.env.ASSETS_BUCKET || null,
        uploadsBucket: process.env.UPLOADS_BUCKET || null,
        sharedUploadsDirectory: process.env.SHARED_UPLOADS_DIR || null,
      },

      activeSessions: getActiveSessionCount(),
      uptimeSeconds: Math.round((Date.now() - startedAt) / 1000),
      timestamp: new Date().toISOString(),
    });
  } catch (error) {
    return next(error);
  }
}

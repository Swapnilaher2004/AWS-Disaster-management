/**
 * Instance identity, read from the EC2 Instance Metadata
 * Service.
 *
 * This is what makes a failover drill visible: the landing page
 * and /api/info report which region, Availability Zone and
 * instance answered the request, so switching from Mumbai to
 * Hyderabad is something you can see rather than something you
 * have to take on trust.
 *
 * IMDSv2 only, because the launch templates set
 * http_tokens = "required". Uses the global fetch built into
 * Node 18 and later, so it adds no dependency.
 */

import os from 'node:os';

const IMDS_BASE = 'http://169.254.169.254';
const TOKEN_TTL_SECONDS = 21600;
const REQUEST_TIMEOUT_MS = 1000;

let cached;
let inFlight;

async function imdsRequest(path, token) {
  const response = await fetch(`${IMDS_BASE}${path}`, {
    headers: { 'X-aws-ec2-metadata-token': token },
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`IMDS ${path} returned ${response.status}`);
  return (await response.text()).trim();
}

async function fetchFromImds() {
  const tokenResponse = await fetch(`${IMDS_BASE}/latest/api/token`, {
    method: 'PUT',
    headers: { 'X-aws-ec2-metadata-token-ttl-seconds': String(TOKEN_TTL_SECONDS) },
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  if (!tokenResponse.ok) throw new Error(`IMDS token request returned ${tokenResponse.status}`);
  const token = (await tokenResponse.text()).trim();

  const [instanceId, availabilityZone, instanceType] = await Promise.all([
    imdsRequest('/latest/meta-data/instance-id', token),
    imdsRequest('/latest/meta-data/placement/availability-zone', token),
    imdsRequest('/latest/meta-data/instance-type', token).catch(() => 'unknown'),
  ]);

  return {
    onAws: true,
    instanceId,
    availabilityZone,
    instanceType,
    region: availabilityZone.replace(/[a-z]$/, ''),
    hostname: os.hostname(),
  };
}

function localFallback() {
  return {
    onAws: false,
    instanceId: 'local',
    availabilityZone: 'local',
    instanceType: 'local',
    region: process.env.AWS_REGION || process.env.DEPLOYMENT_REGION || 'local',
    hostname: os.hostname(),
  };
}

/**
 * Resolves instance identity, caching the result. Outside AWS,
 * or if metadata is unreachable, returns a local placeholder
 * rather than throwing, so the application still runs on a
 * laptop.
 */
export async function getInstanceIdentity() {
  if (cached) return cached;
  if (inFlight) return inFlight;

  inFlight = fetchFromImds()
    .then((identity) => {
      cached = identity;
      return identity;
    })
    .catch(() => {
      // Cached as well: on a laptop there is no point retrying
      // a link-local address on every request.
      cached = localFallback();
      return cached;
    })
    .finally(() => {
      inFlight = undefined;
    });

  return inFlight;
}

/** The region role this instance was deployed as: primary or dr. */
export function getDeploymentRole() {
  return process.env.DEPLOYMENT_ROLE === 'dr' ? 'dr' : 'primary';
}

/** True when this instance was told its database is a read replica. */
export function isReadOnlyDeployment() {
  return String(process.env.DB_READ_ONLY || 'false').toLowerCase() === 'true';
}

/**
 * Structured logging.
 *
 * Every line is a single JSON object. That matters for more
 * than tidiness: the CloudWatch log metric filters defined in
 * terraform/modules/monitoring extract metrics by matching
 * `{ $.event = "order_created" }` and friends, so a line that
 * is not valid one-line JSON silently produces no metric.
 *
 * Deriving the custom metrics from logs rather than calling
 * PutMetricData keeps the application free of an extra AWS SDK
 * dependency, costs nothing per request, and keeps working if
 * the instance role loses cloudwatch:PutMetricData.
 */

const LEVELS = { debug: 10, info: 20, warn: 30, error: 40 };
const configuredLevel = LEVELS[(process.env.LOG_LEVEL || 'info').toLowerCase()] ?? LEVELS.info;

const base = {
  application: 'shopease',
  region: process.env.DEPLOYMENT_REGION || process.env.AWS_REGION || 'unknown',
  regionRole: process.env.DEPLOYMENT_ROLE || 'primary',
  appVersion: process.env.APP_VERSION || 'unknown',
};

function emit(level, event, fields) {
  if (LEVELS[level] < configuredLevel) return;

  const line = {
    timestamp: new Date().toISOString(),
    level,
    event,
    ...base,
    ...fields,
  };

  let serialised;
  try {
    serialised = JSON.stringify(line);
  } catch {
    // A circular or otherwise unserialisable field must never
    // take the request down, so fall back to a safe line.
    serialised = JSON.stringify({
      timestamp: line.timestamp,
      level,
      event,
      ...base,
      message: 'log payload could not be serialised',
    });
  }

  // stdout for everything, stderr for errors, so the systemd
  // unit and the CloudWatch agent both see them in order.
  if (level === 'error') process.stderr.write(`${serialised}\n`);
  else process.stdout.write(`${serialised}\n`);
}

export const logger = {
  debug: (event, fields = {}) => emit('debug', event, fields),
  info: (event, fields = {}) => emit('info', event, fields),
  warn: (event, fields = {}) => emit('warn', event, fields),
  error: (event, fields = {}) => emit('error', event, fields),
};

/**
 * Events the CloudWatch metric filters look for. Named here so
 * that renaming one breaks at import time rather than silently
 * flat-lining a dashboard widget.
 */
export const METRIC_EVENTS = {
  orderCreated: 'order_created',
  sessionSnapshot: 'session_snapshot',
  databaseError: 'database_error',
};

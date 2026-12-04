/**
 * Shared uploads on EFS.
 *
 * This is the endpoint that demonstrates why the architecture
 * needs EFS at all. Any instance can be terminated by Auto
 * Scaling at any moment, so a file written to an instance's
 * local disk is a file that disappears. These handlers write to
 * the EFS share mounted at /mnt/efs/uploads, so a file uploaded
 * through one instance is immediately listable through every
 * other instance, and survives the fleet being replaced.
 *
 * It also makes EFS replication testable: upload here, then
 * check the file appears in the Hyderabad copy.
 */

import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { getInstanceIdentity } from '../lib/instance.js';
import { logger } from '../lib/logger.js';

const UPLOAD_DIR = process.env.SHARED_UPLOADS_DIR || '/mnt/efs/uploads';
const MAX_BYTES = Number.parseInt(process.env.MAX_UPLOAD_BYTES || '262144', 10);
const NAME_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/;

/**
 * Rejects anything that is not a plain filename. Without this a
 * name like ../../etc/passwd would escape the upload directory.
 */
function safeFilename(name) {
  if (typeof name !== 'string') return null;

  const trimmed = name.trim();
  if (!NAME_PATTERN.test(trimmed)) return null;
  if (trimmed.includes('..')) return null;

  // path.basename as a second line of defence, so the resolved
  // path cannot leave UPLOAD_DIR even if the pattern is ever
  // loosened.
  const base = path.basename(trimmed);
  return base === trimmed ? base : null;
}

async function ensureUploadDir() {
  await fs.mkdir(UPLOAD_DIR, { recursive: true });
}

function describeStorageError(error) {
  // EROFS is the expected error in the DR region while EFS
  // replication is still running: the destination file system
  // is read-only until the replication configuration is
  // deleted during a failover.
  if (error.code === 'EROFS') {
    const readOnly = new Error(
      'Shared storage is read-only here. This region is a replication destination, '
      + 'which is expected until a failover makes it writable.',
    );
    readOnly.status = 503;
    return readOnly;
  }

  if (error.code === 'ENOENT' || error.code === 'ENOTDIR') {
    const missing = new Error(
      `Shared storage is not mounted at ${UPLOAD_DIR}. Check the EFS mount on this instance.`,
    );
    missing.status = 503;
    return missing;
  }

  if (error.code === 'EACCES') {
    const denied = new Error('Shared storage is not writable by the application user.');
    denied.status = 503;
    return denied;
  }

  return error;
}

export async function listUploads(_req, res, next) {
  try {
    await ensureUploadDir().catch(() => {});
    const entries = await fs.readdir(UPLOAD_DIR, { withFileTypes: true });

    const files = await Promise.all(
      entries
        .filter((entry) => entry.isFile())
        .map(async (entry) => {
          const stats = await fs.stat(path.join(UPLOAD_DIR, entry.name));
          return {
            name: entry.name,
            bytes: stats.size,
            modifiedAt: stats.mtime.toISOString(),
          };
        }),
    );

    files.sort((a, b) => b.modifiedAt.localeCompare(a.modifiedAt));

    const identity = await getInstanceIdentity();

    return res.json({
      directory: UPLOAD_DIR,
      sharedAcrossInstances: true,
      servedBy: {
        instanceId: identity.instanceId,
        availabilityZone: identity.availabilityZone,
      },
      count: files.length,
      files,
    });
  } catch (error) {
    return next(describeStorageError(error));
  }
}

export async function createUpload(req, res, next) {
  const { filename, content } = req.body ?? {};
  const errors = [];

  const safeName = safeFilename(filename);
  if (!safeName) {
    errors.push(
      'filename must be 1 to 100 characters of letters, digits, dot, underscore or hyphen, '
      + 'start with a letter or digit, and contain no path separators.',
    );
  }

  if (typeof content !== 'string' || content.length === 0) {
    errors.push('content must be a non-empty string.');
  } else if (Buffer.byteLength(content, 'utf8') > MAX_BYTES) {
    errors.push(`content must be ${MAX_BYTES} bytes or fewer.`);
  }

  if (errors.length) {
    return res.status(400).json({ error: 'Invalid upload.', details: errors });
  }

  try {
    await ensureUploadDir();

    const target = path.join(UPLOAD_DIR, safeName);

    // Final guard: the resolved path must still be inside the
    // upload directory.
    const resolvedDir = path.resolve(UPLOAD_DIR);
    if (!path.resolve(target).startsWith(resolvedDir + path.sep)) {
      return res.status(400).json({ error: 'Invalid upload path.' });
    }

    await fs.writeFile(target, content, { encoding: 'utf8', mode: 0o644 });

    const stats = await fs.stat(target);
    const identity = await getInstanceIdentity();

    logger.info('upload_created', {
      filename: safeName,
      bytes: stats.size,
      directory: UPLOAD_DIR,
      instanceId: identity.instanceId,
    });

    return res.status(201).json({
      message: 'Uploaded to shared storage. Every instance in the fleet can see this file.',
      file: {
        name: safeName,
        bytes: stats.size,
        modifiedAt: stats.mtime.toISOString(),
        checksum: crypto.createHash('sha256').update(content).digest('hex').slice(0, 16),
      },
      writtenBy: {
        instanceId: identity.instanceId,
        availabilityZone: identity.availabilityZone,
      },
    });
  } catch (error) {
    return next(describeStorageError(error));
  }
}

export async function deleteUpload(req, res, next) {
  const safeName = safeFilename(req.params.filename);
  if (!safeName) return res.status(400).json({ error: 'Invalid filename.' });

  try {
    await fs.unlink(path.join(UPLOAD_DIR, safeName));
    logger.info('upload_deleted', { filename: safeName });
    return res.json({ message: 'File deleted from shared storage.', name: safeName });
  } catch (error) {
    if (error.code === 'ENOENT') return res.status(404).json({ error: 'File not found.' });
    return next(describeStorageError(error));
  }
}

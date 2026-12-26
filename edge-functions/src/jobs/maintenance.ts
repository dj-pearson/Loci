import { getSupabaseAdmin } from '../middleware/auth.js';
import { log } from '../lib/logger.js';

const RETENTION_DAYS = 30;
const PURGE_BATCH = 500;
const STORAGE_BATCH = 100;

interface ExpiredLocus {
  id: string;
  user_id: string;
  audio_paths: string[];
}

/**
 * Removes notes deleted more than 30 days ago, recording first. The row is the only
 * thing that names the recording, so it stays until the recording is gone and a
 * failed removal is tried again the next day.
 */
export async function purgeDeletedLoci(): Promise<{ purged: number; failed: number }> {
  const supabase = getSupabaseAdmin();
  let purged = 0;

  for (;;) {
    const { data, error } = await supabase.rpc('expired_deleted_loci', {
      p_retention_days: RETENTION_DAYS,
      p_limit: PURGE_BATCH,
    });
    if (error) throw new Error(`listing deleted notes failed: ${error.message}`);
    const expired = (data ?? []) as ExpiredLocus[];

    const stuck = new Set<string>();
    const paths = expired.flatMap((locus) => locus.audio_paths);
    for (let i = 0; i < paths.length; i += STORAGE_BATCH) {
      const chunk = paths.slice(i, i + STORAGE_BATCH);
      const { error: removeError } = await supabase.storage.from('loci-audio').remove(chunk);
      if (removeError) {
        log.error('removing deleted recordings failed', { error: removeError.message });
        chunk.forEach((path) => stuck.add(path));
      }
    }

    const ids = expired
      .filter((locus) => !locus.audio_paths.some((path) => stuck.has(path)))
      .map((locus) => locus.id);
    let batchPurged = 0;
    if (ids.length) {
      const { data: count, error: purgeError } = await supabase.rpc('purge_deleted_loci', {
        p_ids: ids,
        p_retention_days: RETENTION_DAYS,
      });
      if (purgeError) throw new Error(`purging deleted notes failed: ${purgeError.message}`);
      batchPurged = Number(count);
    }
    purged += batchPurged;

    // Stuck notes head the next listing, so stop once a batch makes no progress.
    if (expired.length < PURGE_BATCH || batchPurged === 0) {
      return { purged, failed: expired.length - ids.length };
    }
  }
}

/** GoTrue never deletes its sign-in records, which hold the email and IP address. */
export async function cleanupAuditLog(): Promise<{ recordsDeleted: number }> {
  const { data, error } = await getSupabaseAdmin().rpc('cleanup_auth_audit_log', {
    p_retention_days: RETENTION_DAYS,
  });
  if (error) throw new Error(`audit log cleanup failed: ${error.message}`);
  return { recordsDeleted: Number(data) };
}

export async function cleanupLoginAttempts(): Promise<{ recordsDeleted: number }> {
  const { data, error } = await getSupabaseAdmin().rpc('cleanup_login_attempts', {
    p_retention_days: RETENTION_DAYS,
  });
  if (error) throw new Error(`login attempt cleanup failed: ${error.message}`);
  return { recordsDeleted: Number(data) };
}

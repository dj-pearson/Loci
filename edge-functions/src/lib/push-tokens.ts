import { getSupabaseAdmin } from '../middleware/auth.js';
import { log } from './logger.js';
import {
  dispatchPush,
  type DispatchOptions,
  type PushDeliveryResult,
  type PushMessage,
  type PushRecipient,
} from './push.js';

/**
 * Sends to all of one person's phones and forgets any the platform says are gone. A
 * dead token left in place would be tried again on every later send.
 */
export async function pushAndPrune(
  recipient: PushRecipient,
  message: PushMessage,
  options: DispatchOptions = {}
): Promise<PushDeliveryResult> {
  const outcome = await dispatchPush(recipient, message, options);

  if (outcome.invalid.length) {
    const { error } = await getSupabaseAdmin()
      .from('push_devices')
      .delete()
      .in('token', outcome.invalid.map((device) => device.token));
    if (error) {
      log.error('failed to forget dead push tokens', {
        userId: recipient.userId,
        error: error.message,
      });
    }
  }

  return outcome;
}

import { getSupabaseAdmin } from '../middleware/auth.js';
import { log } from './logger.js';
import {
  dispatchPush,
  tokenColumnFor,
  type DispatchOptions,
  type PushDeliveryResult,
  type PushMessage,
  type PushRecipient,
} from './push.js';

/**
 * Sends to one person and clears any token the platform says is dead. A dead token
 * left in place would be tried again on every later send.
 */
export async function pushAndPrune(
  recipient: PushRecipient,
  message: PushMessage,
  options: DispatchOptions = {}
): Promise<PushDeliveryResult> {
  const outcome = await dispatchPush(recipient, message, options);

  for (const platform of outcome.invalid) {
    const column = tokenColumnFor(platform);
    const token = platform === 'ios' ? recipient.apnsToken : recipient.fcmToken;
    // Matching the token too: the app may have registered a new one meanwhile.
    const { error } = await getSupabaseAdmin()
      .from('users')
      .update({ [column]: null })
      .eq('id', recipient.userId)
      .eq(column, token);
    if (error) {
      log.error('failed to clear dead push token', {
        userId: recipient.userId,
        column,
        error: error.message,
      });
    }
  }

  return outcome;
}

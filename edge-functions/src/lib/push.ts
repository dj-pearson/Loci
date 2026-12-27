import { sendApnsPush, type SendApnsOptions } from './apns.js';
import { sendFcmPush, type SendFcmOptions } from './fcm.js';
import { log } from './logger.js';

/**
 * Platform-agnostic push dispatch (US-197).
 *
 * Every send goes through here, which picks the transport per phone, so a new
 * caller cannot accidentally reach iOS users only.
 */

export interface PushDevice {
  platform: 'ios' | 'android';
  token: string;
}

export interface PushRecipient {
  /** `public.users.id`, for the log. */
  userId: string;
  /** Every phone the person is signed in on. */
  devices: PushDevice[];
}

export interface PushMessage {
  title: string;
  body: string;
  /** Deep-link target: `locusId` in the APNs payload, `locus_id` in the FCM data. */
  locusId?: string;
  /** Coalesces repeat sends of the same logical notification. */
  collapseId?: string;
  threadId?: string;
}

export interface PushDeliveryResult {
  /** Phones the platform accepted the message for. */
  delivered: PushDevice[];
  /** Phones whose token is permanently dead and must be forgotten. */
  invalid: PushDevice[];
  /** Phones that failed transiently, or whose platform is not configured. */
  failed: PushDevice[];
}

export interface DispatchOptions {
  apns?: SendApnsOptions;
  fcm?: SendFcmOptions;
}

export async function dispatchPush(
  recipient: PushRecipient,
  message: PushMessage,
  options: DispatchOptions = {}
): Promise<PushDeliveryResult> {
  const result: PushDeliveryResult = { delivered: [], invalid: [], failed: [] };

  await Promise.all(
    recipient.devices.map(async (device) => {
      const outcome =
        device.platform === 'ios'
          ? await sendApnsPush(
              device.token,
              {
                title: message.title,
                body: message.body,
                threadId: message.threadId,
                collapseId: message.collapseId,
                data: message.locusId ? { locusId: message.locusId } : undefined,
              },
              options.apns ?? {}
            )
          : await sendFcmPush(
              device.token,
              {
                title: message.title,
                body: message.body,
                collapseKey: message.collapseId,
                // Android reads locus_id from the data payload; the key is snake_case to
                // match LociateMessagingService.
                data: message.locusId ? { locus_id: message.locusId } : undefined,
              },
              options.fcm ?? {}
            );

      if (outcome.ok) result.delivered.push(device);
      else if (outcome.invalidToken) result.invalid.push(device);
      else result.failed.push(device);

      if (!outcome.ok && !outcome.skipped) {
        log.warn('push delivery failed', {
          platform: device.platform,
          userId: recipient.userId,
          status: outcome.status,
          reason: outcome.reason,
        });
      }
    })
  );
  return result;
}

/**
 * Turns the two store settings into links, or into null while a listing does
 * not exist. A malformed value throws so the build fails instead of publishing
 * a dead download button.
 */
export interface StoreLinks {
  appStoreId: string | null;
  appStoreUrl: string | null;
  reviewUrl: string | null;
  playStoreUrl: string | null;
}

const PLAY_PREFIX = 'https://play.google.com/store/apps/details?id=';

export function resolveStoreLinks(
  rawAppStoreId: string | undefined,
  rawPlayUrl: string | undefined
): StoreLinks {
  const id = rawAppStoreId?.trim() || null;
  const play = rawPlayUrl?.trim() || null;

  if (id !== null && (!/^\d{6,12}$/.test(id) || /^0+$/.test(id))) {
    throw new Error(
      `PUBLIC_APP_STORE_ID must be the numeric App Store id, got "${id}"`
    );
  }
  if (play !== null && !play.startsWith(PLAY_PREFIX)) {
    throw new Error(`PUBLIC_PLAY_STORE_URL must start with ${PLAY_PREFIX}`);
  }

  const appStoreUrl = id ? `https://apps.apple.com/app/id${id}` : null;
  return {
    appStoreId: id,
    appStoreUrl,
    reviewUrl: appStoreUrl ? `${appStoreUrl}?action=write-review` : null,
    playStoreUrl: play,
  };
}

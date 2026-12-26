/// <reference path="../.astro/types.d.ts" />

interface ImportMetaEnv {
  /** Numeric App Store id, e.g. 1234567890. Unset until the listing exists. */
  readonly PUBLIC_APP_STORE_ID?: string;
  /** Full Google Play listing URL. Unset until the listing exists. */
  readonly PUBLIC_PLAY_STORE_URL?: string;
}

interface ImportMeta {
  readonly env: ImportMetaEnv;
}

/** Input validation at the API boundary. */

const UUID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const INVITE_CODE_REGEX = /^[A-Z0-9]{4,8}$/;

export function isValidUUID(value: unknown): value is string {
  return typeof value === 'string' && UUID_REGEX.test(value);
}

/** Uppercase and trimmed, or null when it cannot be an invite code. */
export function normalizeInviteCode(value: string): string | null {
  const code = value.trim().toUpperCase();
  return INVITE_CODE_REGEX.test(code) ? code : null;
}

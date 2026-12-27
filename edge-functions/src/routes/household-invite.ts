import { randomInt } from 'node:crypto';
import { Hono, type Context } from 'hono';
import type { ContentfulStatusCode } from 'hono/utils/http-status';
import { authMiddleware, getSupabaseAdmin, type AuthEnv } from '../middleware/auth.js';
import { inviteMissLimit, rateLimitInvite, rateLimitInviteIp } from '../middleware/rate-limit.js';
import { isValidUUID, normalizeInviteCode } from '../middleware/validate.js';
import { apiError, internalError, invalidRequest, readJsonObject } from '../lib/http.js';
import { log } from '../lib/logger.js';

const householdInvite = new Hono<AuthEnv>();

// By IP first, so a flood is turned away before it reaches GoTrue.
householdInvite.use('/*', rateLimitInviteIp, authMiddleware, rateLimitInvite);
householdInvite.use('/validate', inviteMissLimit);
householdInvite.use('/accept', inviteMissLimit);

const MAX_HOUSEHOLD_MEMBERS = 6;
const INVITE_CODE_LENGTH = 6;
const INVITE_EXPIRY_MS = 48 * 60 * 60 * 1000;
// No I, O, 0 or 1: people read these aloud.
const INVITE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const UNIQUE_VIOLATION = '23505';

/** Why an invite cannot be used. The keys are API: clients branch on them. */
const INVITE_ERRORS: Record<string, [ContentfulStatusCode, string]> = {
  invalid_code: [404, 'That invite code is not valid.'],
  expired: [410, 'That invite code has expired. Ask for a new one.'],
  full: [409, 'That household already has 6 members.'],
  already_in_household: [409, 'You are already in a household. Leave it before joining another.'],
  owner_plan_inactive: [409, "The household owner's Family plan is not active."],
};

function inviteError(c: Context, code: keyof typeof INVITE_ERRORS) {
  const [status, message] = INVITE_ERRORS[code];
  return apiError(c, status, code, message);
}

function failed(c: Context, action: string, error: { message: string; code?: string }) {
  log.error(`household ${action} failed`, { error: error.message, code: error.code });
  return internalError(c);
}

export function generateInviteCode(): string {
  return Array.from(
    { length: INVITE_CODE_LENGTH },
    () => INVITE_ALPHABET[randomInt(INVITE_ALPHABET.length)]
  ).join('');
}

/** The household in the body, once the caller is known to own it; else the response to send. */
async function ownedHouseholdId(c: Context<AuthEnv>): Promise<string | Response> {
  const body = await readJsonObject(c);
  if (!body) return invalidRequest(c);
  if (!isValidUUID(body.householdId)) {
    return invalidRequest(c, 'householdId must be a UUID.');
  }

  const { data: household, error } = await getSupabaseAdmin()
    .from('households')
    .select('owner_id')
    .eq('id', body.householdId)
    .maybeSingle();
  if (error) return failed(c, 'lookup', error);
  if (!household) return apiError(c, 404, 'household_not_found', 'No such household.');
  if (household.owner_id !== c.get('userId')) {
    return apiError(c, 403, 'not_owner', 'Only the household owner can manage invites.');
  }
  return body.householdId;
}

/** The normalized code in the body, else the response to send. */
async function requestedCode(c: Context<AuthEnv>): Promise<string | Response> {
  const body = await readJsonObject(c);
  if (!body) return invalidRequest(c);
  if (typeof body.code !== 'string') return invalidRequest(c, 'code must be a string.');
  return normalizeInviteCode(body.code) ?? inviteError(c, 'invalid_code');
}

// POST /api/household/invite/generate
householdInvite.post('/generate', async (c) => {
  const householdId = await ownedHouseholdId(c);
  if (householdId instanceof Response) return householdId;

  const expiresAt = new Date(Date.now() + INVITE_EXPIRY_MS).toISOString();

  // Codes are unique across households, so a collision means drawing again. Members
  // cannot read household_invites; the owner reads it through households.invite_code.
  for (let attempt = 1; ; attempt++) {
    const code = generateInviteCode();
    const { error } = await getSupabaseAdmin()
      .from('household_invites')
      .upsert(
        { household_id: householdId, code, expires_at: expiresAt },
        { onConflict: 'household_id' }
      );
    if (!error) return c.json({ code, expiresAt });
    if (error.code !== UNIQUE_VIOLATION || attempt === 5) return failed(c, 'generate', error);
  }
});

// POST /api/household/invite/revoke
householdInvite.post('/revoke', async (c) => {
  const householdId = await ownedHouseholdId(c);
  if (householdId instanceof Response) return householdId;

  const { error } = await getSupabaseAdmin()
    .from('household_invites')
    .delete()
    .eq('household_id', householdId);
  if (error) return failed(c, 'revoke', error);
  return c.json({ status: 'revoked' });
});

// POST /api/household/invite/validate
// A preview for the join screen. `accept` checks everything again under a lock.
householdInvite.post('/validate', async (c) => {
  const code = await requestedCode(c);
  if (code instanceof Response) return code;

  const supabase = getSupabaseAdmin();
  const userId = c.get('userId');

  const { data: invite, error } = await supabase
    .from('household_invites')
    .select('household_id, expires_at')
    .eq('code', code)
    .maybeSingle();
  if (error) return failed(c, 'validate', error);
  if (!invite) return inviteError(c, 'invalid_code');

  const { data: household, error: householdError } = await supabase
    .from('households')
    .select('id, name, owner_id')
    .eq('id', invite.household_id)
    .maybeSingle();
  if (householdError) return failed(c, 'validate', householdError);
  if (!household) return inviteError(c, 'invalid_code');

  const [members, mine, owner] = await Promise.all([
    supabase
      .from('household_members')
      .select('id', { count: 'exact', head: true })
      .eq('household_id', household.id),
    supabase.from('household_members').select('household_id').eq('user_id', userId),
    supabase.from('users').select('subscription_tier').eq('id', household.owner_id).maybeSingle(),
  ]);
  const queryError = members.error ?? mine.error ?? owner.error;
  if (queryError) return failed(c, 'validate', queryError);

  const memberCount = members.count ?? 0;
  const mineIds = (mine.data ?? []).map((row) => row.household_id as string);

  if (!mineIds.includes(household.id)) {
    const expiresAt = Date.parse(invite.expires_at ?? '');
    if (!(expiresAt > Date.now())) return inviteError(c, 'expired');
    if (mineIds.length) return inviteError(c, 'already_in_household');
    if (owner.data?.subscription_tier !== 'family') return inviteError(c, 'owner_plan_inactive');
    if (memberCount >= MAX_HOUSEHOLD_MEMBERS) return inviteError(c, 'full');
  }

  return c.json({
    valid: true,
    householdId: household.id,
    householdName: household.name,
    memberCount,
  });
});

// POST /api/household/invite/accept
householdInvite.post('/accept', async (c) => {
  const code = await requestedCode(c);
  if (code instanceof Response) return code;

  const { data, error } = await getSupabaseAdmin().rpc('accept_household_invite', {
    p_code: code,
    p_user_id: c.get('userId'),
  });
  if (error) return failed(c, 'accept', error);

  const result = data as {
    status: string;
    household_id?: string;
    household_name?: string;
    role?: string;
  };
  if (result.status === 'ok') {
    return c.json({
      householdId: result.household_id,
      householdName: result.household_name,
      role: result.role,
    });
  }
  if (result.status === 'profile_missing') {
    return apiError(c, 404, 'profile_not_found', 'No profile exists for this account.');
  }
  if (result.status in INVITE_ERRORS) return inviteError(c, result.status);
  return failed(c, 'accept', { message: `unexpected status ${result.status}` });
});

export default householdInvite;

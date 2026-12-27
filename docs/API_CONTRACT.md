# Lociate API contract

The one description of what the backend accepts and returns. Schema changes land in
`backend/migrations/` and here in the same commit; the iOS app, the Android app and
the edge sidecar follow this file. `backend/tests/` asserts the database half, and
`edge-functions/test/contract.test.ts` fails when an app or the sidecar names a table,
column, function, bucket or route that does not exist. That test reads
`edge-functions/contract/schema.json`; after a migration, refresh it with
`UPDATE_SNAPSHOT=1 scripts/run-backend-tests.sh`.

## 1. Transport

Base URL is `SUPABASE_URL` (Kong). Every request carries `apikey: <anon key>`, plus
`Authorization: Bearer <access token>` once signed in.

| Prefix | Service |
|---|---|
| `/auth/v1` | GoTrue |
| `/rest/v1` | PostgREST, schema `public` |
| `/storage/v1` | Storage |
| `/functions/v1/api/...` | Edge sidecar. Kong strips `/functions/v1`, so the client path must include `api/`. |

With supabase-swift the function name is therefore `api/household/invite/generate`,
not `household/invite/generate`.

There is no request signing. A valid JWT is the only client credential.

### Identifiers

There are two user ids and mixing them up is the most common mistake:

- **auth uid**: `auth.users.id`, the JWT `sub`. Used for `users.auth_id` and for the
  RevenueCat `app_user_id` (always lowercase).
- **user id**: `public.users.id`. Used for `loci.user_id`, `households.owner_id`,
  `household_members.user_id` and the first folder of every audio path.

After sign-in, read the profile once with
`GET /rest/v1/users?auth_id=eq.<auth uid>&select=id,display_name,subscription_tier,digest_enabled,timezone`
and keep `id`.

UUIDs are compared as lowercase strings. Swift's `uuidString` is uppercase; lowercase
it before building a path or a filter.

### Timestamps

ISO-8601. PostgREST returns microseconds and an offset
(`2026-01-02T03:04:05.123456+00:00`) and drops the fraction when it is zero. The edge
sidecar returns milliseconds and `Z`. Parsers accept 0 to 6 fractional digits and
either zone form. An unparseable timestamp is an error for that record, never "now" or
the distant past.

## 2. Tables

A column not listed as writable is rejected (`42501`, HTTP 403) or, where noted,
overwritten by a trigger. `anon` has no table access.

### users

| Column | Type | Client |
|---|---|---|
| id | uuid | read |
| auth_id | uuid | read |
| display_name | text, 1-50 | read, write |
| subscription_tier | `free`, `premium`, `family` | read |
| apns_token, fcm_token | text, nullable | deprecated, use the calls in section 5 |
| digest_enabled | boolean, default true | read, write |
| timezone | text, nullable, IANA name | read, write |
| created_at, updated_at, tier_event_at | timestamptz | read |

`apns_token` and `fcm_token` hold one phone each. A value written there becomes the
account's only phone on that platform, and NULL leaves none, so a second phone cuts off the
first. They stay for older builds; `register_push_token` has no such limit.

Only the caller's own row is visible. Rows are created by a trigger at sign-up; clients
never insert or delete one.

`display_name` comes from sign-up metadata `display_name`, then `full_name`, then
`name`, then `User`. The server trims it to 50 characters, never stores the account's
email address, and ignores a blank write. Changing it updates the caller's
`household_members.display_name` and `loci.created_by_name`. Apple supplies a name only
on the first sign-in, so PATCH it then and skip empty values later.

### loci

| Column | Type | Client |
|---|---|---|
| id | uuid | write on insert, client-generated |
| user_id | uuid | write, must be the caller's user id |
| household_id | uuid, nullable | write, must be a household the caller belongs to |
| location | geography | write only, EWKT `SRID=4326;POINT(<lon> <lat>)` |
| latitude, longitude | double | read only, generated from `location` |
| location_name | text, nullable | read, write |
| audio_url | text, nullable | read, write; the storage object path (section 4) |
| transcription | text | read, write |
| category | see below | read, write |
| is_shared | boolean | read, write; `true` needs a `household_id` |
| created_by_name | text | read; the server sets it to the author's display name |
| is_archived | boolean | read, write |
| created_at | timestamptz | read, write on insert |
| updated_at | timestamptz | read; the server sets it on every write |
| client_updated_at | timestamptz | write; when the user made this edit |
| deleted_at | timestamptz, nullable | write; non-null marks a tombstone |

Never send `latitude` or `longitude`; PostgREST rejects the write (`428C9`). Never
decode `location`; it comes back as WKB hex. If `latitude` or `longitude` is missing or
not a number, skip the record and report it. Never fall back to 0,0.

Categories: `general food shopping parking health travel tip warning home outdoor`.
The server lowercases what it is sent and rejects anything else (`23514`).

Rows visible to a caller: their own, plus rows with `is_shared = true` in a household
they belong to. Shared rows are read-only to everyone but the author. `DELETE` is not
granted: deletes are soft.

### households

`id, name, owner_id, invite_code, invite_expires_at, created_at`. Visible to members and
the owner. The owner may PATCH `name` and may DELETE the row. Creation goes through
`create_household`. Invite codes live in `household_invites` (migration 021), which no
client can read: `invite_code` and `invite_expires_at` carry values only for the owner and
are null for every other member. Codes are written only by the edge routes.

When an owner's account is deleted, each household they own passes to the member who
joined first (migration 022); it is deleted only when no member is left.

### household_members

`id, household_id, user_id, display_name, role ('owner' | 'member'), joined_at`. Visible
to members of the same household. No client INSERT or UPDATE. DELETE is allowed for:

- a member removing themselves (leave), and
- the owner removing a member.

The owner's own row cannot be deleted; that request succeeds with zero rows. An owner
deletes the household instead. At most 6 members, enforced by the database. A user
belongs to one household at a time.

## 3. Sync

### Push

`POST /rest/v1/loci?on_conflict=id` with
`Prefer: resolution=merge-duplicates,return=representation`. Send:

`id, user_id, household_id, location, location_name, audio_url, transcription, category,
is_shared, is_archived, created_at, client_updated_at, deleted_at`.

Then adopt the returned row, `updated_at` included. Do not keep the device's own
timestamp as `updated_at`, or later comparisons mix two clocks.

Conflict rule: the write with the newest `client_updated_at` wins. The database
enforces it. A push whose `client_updated_at` is older than the stored one is discarded
and the response contains the stored row, so adopting the response is always right.
A future `client_updated_at` is clamped to server time. Leaving the column out of a PATCH
skips the check, so include it in every push.

`audio_url` is the exception to "newest wins": NULL never replaces a stored path unless the
row is deleted. A note is pushed before its recording, so a second device can hold the row
without a path and would otherwise erase the recording with its next edit. The returned row
has the path; adopt it.

Set it to the later of the device clock and the note's stored `client_updated_at` plus 1 ms,
with millisecond precision. Without that, an edit made on a device whose clock runs slow is
older than the version it was based on and gets discarded.

Errors worth handling:

| Response | Meaning | Client action |
|---|---|---|
| 400, code `P0001`, hint `tier_limit` | An 11th active note on the free tier | Stop retrying this note, show the paywall |
| 403, code `42501` | `household_id` is not a household of the caller | Clear `household_id` and `is_shared` locally, refetch membership, push again |
| 400, code `23514` | Bad category, or shared without a household | Client bug; report it |

Free tier: 10 active notes, where active means not archived and not deleted. Editing or
archiving an existing note always works, including for a lapsed user above the cap.
Un-archiving or un-deleting counts as adding one.

### Pull

Run these separately. Each has its own index and its own persisted cursor.

1. Own notes: `GET /rest/v1/loci?user_id=eq.<user id>&updated_at=gte.<cursor>&order=updated_at.asc,id.asc&limit=500`
2. Shared notes, once per household: `GET /rest/v1/loci?household_id=eq.<household id>&is_shared=is.true&updated_at=gte.<cursor>&order=updated_at.asc,id.asc&limit=500`

Page with `offset`, then persist the cursor as the largest `updated_at` received minus 60
seconds. The cursor is always a server value, never the device clock. The overlap covers
transactions that commit out of order, so applying the same row twice must be harmless.

A pulled row with `deleted_at` set removes the local note and its audio. If the local copy
has an unpushed edit, push first; the response decides.

### Reconciling shared notes

A note that is un-shared, or whose author left, stops being visible without producing a
tombstone. On each sync also fetch
`GET /rest/v1/loci?household_id=eq.<household id>&is_shared=is.true&select=id&order=id.asc`
(page with `offset`) and delete received notes whose id is absent. Do this only after a
complete, successful fetch.

If the caller has no membership rows, delete every received note, with its cached audio,
and clear `household_id` and `is_shared` on the caller's own notes.

A received note is one that a pull of shared notes first brought to the device. Mark it
then, because `user_id` alone doesn't tell: a note recorded on this device by an account
that has since signed out also has another author. That one stays on the device whatever
the current account's memberships are. It can be edited, archived and deleted there, but
the current account never pushes or shares it, and the note's screen says why. Its changes
go up when its author signs in on the device again, deletions included. Deleting the current
account leaves it, with its recording, too.

A row the device already has keeps its mark when a later pull updates it, so a note recorded
here stays even while its author shares it with the current account's household. Received
notes are read-only. A note recorded before anyone signed in becomes the caller's at the
first sign-in.

### Deletes

Set `deleted_at` (any non-null timestamp; the server replaces it with its own clock) and
`client_updated_at`, keep `is_shared` and `household_id` as they were so co-members receive
the tombstone, and remove the audio object. The server blanks `transcription`,
`location_name` and `audio_url` on a tombstone. Keep a local pending-delete record until
the push succeeds. Rows are removed for good 30 days later.

### Who syncs

Own notes sync when `subscription_tier` is `premium` or `family`. Household members read
and share household notes whatever their own tier is, because the owner's Family plan
pays for up to six people.

## 4. Audio

Private bucket `loci-audio`, 10 MB per object, `audio/mp4`, `audio/x-m4a` or `audio/aac`.

Object path: `<loci.user_id>/<loci.id>.m4a`, both lowercase. `audio_url` stores that path
and never a device path or a full URL. Download using the path in `audio_url`; a shared
note's folder belongs to its author, not to the caller. A new path replaces the old one, and
pushing NULL keeps it (section 3), so a client that has no file can send what it knows.

A caller can write and delete only in their own folder. A caller can read their own
objects, and another member's object while its note is shared with a household they are in
and not deleted. Un-sharing or leaving ends access at once.

## 5. RPC for clients

### create_household

`POST /rest/v1/rpc/create_household` with `{"p_name": "The Pearsons"}`. Creates the
household and the owner's membership in one transaction. Returns the household row as an
object, not an array.

Failures are HTTP 400, code `P0001`, with a stable `hint`:

| hint | Meaning |
|---|---|
| `family_required` | The caller is not on the Family tier |
| `already_in_household` | The caller owns or belongs to a household |
| `invalid_name` | Name is empty or longer than 50 characters after trimming |
| `profile_missing` | No `public.users` row for this login |

### register_push_token, unregister_push_token

`POST /rest/v1/rpc/register_push_token` with `{"p_platform": "ios" | "android", "p_token":
"<APNs or FCM token>"}`. Answers 204. Call it with a session after every sign-in and app
start, and whenever the system hands over a new token; repeating it is free. The phone then
belongs to the caller, whoever used it before. Pushes go to every registered phone of an
account, up to the 10 newest. An unknown platform or an empty token is a 400 `23514`.

`POST /rest/v1/rpc/unregister_push_token` with `{"p_token"}`. Call it before signing out,
while the session still works, and when the user turns notifications off. It removes only
this phone and only from the caller's account. A token that Apple or Google reports as dead
is removed by the server.

## 6. Edge routes for clients

All take a JWT and JSON. Every error is `{"error": "<machine code>", "message": "<text>"}`.
Branch on `error`, never on `message`.

Common to all: 400 `invalid_request` (malformed JSON or a bad field), 401 `unauthorized`,
404 `profile_not_found`, 429 `rate_limited` (with `retryAfter` seconds and a `Retry-After`
header), 500 `internal_error`. An outage of the auth service is a 500, never a 401, so a
401 always means the session is over.

Limits per user and minute: 5 on the invite routes together, 60 on the others.

### POST /functions/v1/api/household/invite/generate

Owner only. `{"householdId": "<uuid>"}` returns 200 `{"code", "expiresAt"}`. The code is 6
characters from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, valid 48 hours, usable by several
people. Generating again replaces it. 403 `not_owner`, 404 `household_not_found`.

### POST /functions/v1/api/household/invite/validate

`{"code"}` returns 200 `{"valid": true, "householdId", "householdName", "memberCount"}`.
Errors as for accept. It is a preview; `accept` checks again. Case and surrounding spaces
in `code` do not matter, and text that cannot be a code is `invalid_code`.

### POST /functions/v1/api/household/invite/accept

`{"code"}` returns 200 `{"householdId", "householdName", "role"}`. Accepting again as an
existing member is a 200.

| Status | error |
|---|---|
| 404 | `invalid_code` |
| 410 | `expired` |
| 409 | `full` |
| 409 | `already_in_household` |
| 409 | `owner_plan_inactive` |

### POST /functions/v1/api/household/invite/revoke

Owner only. `{"householdId"}` returns 200 `{"status": "revoked"}`.

### POST /functions/v1/api/household/notify-share

`{"locusId"}`, called after a newly shared note has synced. Ignore any failure. 200
`{"status": "sent" | "already_sent"}`, 403 `not_author`, 404 `not_found`, 409
`not_shared`. The push names the author and carries no transcription or location.

### POST /functions/v1/api/subscription/refresh

Empty body. Asks RevenueCat which plan the customer with the caller's auth uid has, stores
it, and returns 200 `{"tier": "free" | "premium" | "family"}`. 503 `store_unavailable` when
RevenueCat can't be asked; nothing changes then, so try again later.

Call it after RevenueCat's `logIn` has finished, after a restore, and whenever the store
reports a higher plan than `subscription_tier`. A plan bought before signing in belongs to an
anonymous customer: its purchase event names no account, and `logIn` sends no event. Don't
use the call to poll.

### POST /functions/v1/api/account/delete

Empty body, or `{"appleAuthorizationCode": "<code>"}` for someone who uses Sign in with
Apple: pass the `authorizationCode` from the Apple sign-in just performed, and the server
revokes the app's grant with Apple. The code lasts 5 minutes. A failure to revoke does not
stop the deletion.

Needs a sign-in from the last 10 minutes, judged by `last_sign_in_at` or the
newest JWT `amr` timestamp, never `iat` (a refresh renews that). 200 `{"success": true}`.
403 `{"error": "reauth_required"}` means: do a real password or Apple sign-in, then retry.
Works when the profile row is already gone, so a failed attempt can be repeated. After a
500 nothing is lost but recordings; the `message` carries a reference for support. The
sign-in records with the email and IP address go too.

## 7. Server-to-server

### POST /api/webhook/revenuecat

`Authorization` equals `REVENUECAT_WEBHOOK_SECRET` exactly, with no `Bearer ` in front
unless the secret itself has it. When `REVENUECAT_WEBHOOK_SIGNING_SECRET` is set,
`X-RevenueCat-Webhook-Signature` is checked too. 401 otherwise, 400 `invalid_request` for a
malformed body, 500 when the database fails or RevenueCat's API can't be asked (RevenueCat
then delivers the event again). 200
`{"status": "applied" | "duplicate" | "stale" | "unmatched" | "ignored"}`.

Events are ordered by `event_timestamp_ms` and never rejected for age. The customer is
looked up by `app_user_id`, `original_app_user_id`, then `aliases`, keeping only UUIDs.

| Event | Effect |
|---|---|
| `INITIAL_PURCHASE`, `RENEWAL`, `NON_RENEWING_PURCHASE`, `UNCANCELLATION`, `SUBSCRIPTION_EXTENDED`, `TEMPORARY_ENTITLEMENT_GRANT`, `REFUND_REVERSED` | Tier from `entitlement_ids`: `family`, else `premium`. With neither, ignored. A `premium` event for a customer stored as `family` is looked up first, and the higher plan is kept |
| `CANCELLATION` | Ignored while paid time remains, else as `EXPIRATION` |
| `EXPIRATION` | The highest plan the customer still has, looked up in RevenueCat; `free` when there is none. A lifetime plan, or one from the other store, survives |
| `TRANSFER` | Moves the tier from `transferred_from` to `transferred_to`, then stores what RevenueCat says each of them has |
| Anything else, `PRODUCT_CHANGE` included | Ignored |

### POST /api/digest/run

`Authorization: Bearer <INTERNAL_JOB_TOKEN>`. 404 when the variable is unset. Sends to
whoever is due this hour; `{"ignoreSchedule": true}` sends to everyone eligible now. 200
`{"sent", "skipped", "invalidated"}`.

### GET /api/health, GET /api/health/live

`/api/health/live` is 200 while the process runs, and is what the container healthcheck
uses. `/api/health` is readiness: 200 `{"status": "ok"}` or 503 `{"status": "degraded"}`. With
the job token it adds the version and each dependency's state.

`EDGE_DOMAIN` serves only this section's webhook and health routes. Everything else goes
through Kong.

## 8. Functions for the sidecar (service_role only)

`anon` and `authenticated` cannot execute any of these.

| Function | Returns |
|---|---|
| `accept_household_invite(p_code text, p_user_id uuid)` | jsonb `{status, household_id, household_name, role}`; `status` is `ok` or an accept error code from section 6, or `profile_missing` |
| `apply_revenuecat_event(p_event_id text, p_type text, p_app_user_ids uuid[], p_tier text, p_event_timestamp_ms bigint)` | jsonb `{status, user_id}`; `status` is `applied`, `duplicate`, `stale` or `unmatched`. The ids are `app_user_id`, `original_app_user_id`, then aliases; the first one with a profile is used |
| `sync_subscription_tier(p_auth_id uuid, p_tier text, p_checked_at timestamptz)` | The tier now stored, or NULL without a profile. Stores a plan looked up at `p_checked_at`, unless something newer has changed it |
| `apply_revenuecat_transfer(p_event_id text, p_from uuid[], p_to uuid[], p_event_timestamp_ms bigint)` | Same shape. Moves the highest tier held by `p_from` to `p_to` and sets `p_from` to `free` |
| `weekly_digest_batch(p_now timestamptz, p_after uuid, p_limit int, p_ignore_schedule boolean)` | Rows `user_id, devices, weekly_count, total_count, top_location` in `user_id` order. `devices` is `[{platform, token}]`. Only users whose notes sync (a paid plan, or a household member), with a phone, `digest_enabled`, a note in the last 30 days, and a local time of Sunday 10:00-10:59 (UTC when `timezone` is unset or unknown). Run hourly; page by passing the last `user_id` as `p_after` |
| `claim_share_notification(p_locus_id uuid, p_user_id uuid)` | jsonb `{status, author_name, recipients: [{user_id, devices}]}`; `status` is `claimed`, `already_sent`, `not_shared`, `not_author` or `not_found`. Claims once per note and household |
| `push_devices_of(p_user_id uuid)` | jsonb `[{platform, token}]`, newest first. The sidecar deletes a dead token from the table `push_devices` |
| `expired_deleted_loci(p_retention_days int, p_limit int)` | Rows `id, user_id, audio_paths` (text[], the objects that exist) of tombstones past retention |
| `purge_deleted_loci(p_ids uuid[], p_retention_days int)` | Number of rows deleted. Skips any id that is not a tombstone past retention |
| `cleanup_login_attempts(p_retention_days int)` | Number of rows deleted |
| `delete_auth_audit_entries(p_auth_id uuid, p_email text)` | Number of rows deleted. Called after the account is gone, because GoTrue records the deletion with the address |
| `cleanup_auth_audit_log(p_retention_days int)` | Number of rows deleted: old ones, and any of an account that no longer exists |
| `health_check_ping()` | `true` |

Scheduled jobs: digest hourly at minute 0; `cleanup_login_attempts(30)` and
`cleanup_auth_audit_log(30)` daily; deleted-note
purge daily: read `expired_deleted_loci(30, 500)`, remove `audio_paths` from storage, pass
the ids whose removal succeeded to `purge_deleted_loci`, log the count, and repeat until
a batch comes back short or nothing could be removed.

`hook_password_attempt(event jsonb)` is GoTrue's password verification hook
(`pg-functions://postgres/public/hook_password_attempt`). It rejects after 10 failures in
15 minutes for that account, and a success clears the count. Attempts made while locked are
not counted, so the lock always ends within 15 minutes.

## 9. Deep links

`lociate://locus/<id>`, `lociate://paywall`, `lociate://paywall/<feature>` (iOS names that
feature on the paywall; Android ignores the last part), `lociate://auth-callback`,
`https://lociate.app/open/<id>`.

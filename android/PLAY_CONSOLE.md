# Google Play: from an empty account to production

Everything Google Play needs from the owner for the Lociate Android app, in order. Signing and
GitHub secrets are in [DEPLOYMENT.md](../DEPLOYMENT.md) sections 3 and 4; the RevenueCat
project, its entitlements and its offering are in [LAUNCH_RUNBOOK.md](../LAUNCH_RUNBOOK.md)
section 5. Google moves its menus now and then, so search the console for a name if it isn't
where this page says.

Start sections 1 to 4 early. A closed test, the location review and RevenueCat's access can
each add days or weeks, and none of them can be hurried at the end.

## 1. The developer account

- An **organization** account needs a D-U-N-S number for the company. It has no closed-test
  requirement.
- A **personal** account created after 13 November 2023 has to run a closed test with at least
  12 testers who stay opted in for 14 days in a row before it may apply for production. Plan
  for three weeks or more, including Google's answer. See
  [Google's page on it](https://support.google.com/googleplay/android-developer/answer/14151465).

Then set up a **payments profile** (Setup, Payments profile) with bank and tax details.
Without one, Play Console doesn't let you create a paid product.

## 2. The app and its first bundle

1. Create app: name `Lociate`, default language English (United States), type App, **Free**.
   A free app can't be made paid later, and it doesn't have to be: the plans are in-app.
2. Run the **Release - Google Play** workflow once. Its upload fails, because Google takes the
   first bundle only by hand. Download the `release-aab` artifact and upload it under Testing,
   Internal testing. Leave the App signing section as it is, so that Google makes the app
   signing key, and accept the terms if it asks. From then on the workflow uploads by itself.
3. With the bundle in place, open the **Play app signing** page: Protected with Play, Play Store
   distribution, Go to Play app signing. Under **App signing key**, not the upload key, Google
   lists three keys for a new app: one for Android 16 and lower, and two for Android 17 and
   higher. Put the SHA-1 of each on the Google Maps key. The SHA-256 goes where DEPLOYMENT.md
   asks for `ANDROID_SHA256_CERT_FP`, which so far takes one fingerprint: use the key for
   Android 16 and lower. Links to a note open in the app on Android 17 only once
   `assetlinks.json` lists the other two as well. See
   [Google's page on it](https://support.google.com/googleplay/android-developer/answer/9842756).
4. Add yourself as an internal tester, open the opt-in link on a phone and install the app
   from Play. Purchases and App Links work only in a copy that came from Play.

## 3. Declarations (Policy and programs, App content)

### 3.1 Background location

`ACCESS_BACKGROUND_LOCATION` is in the manifest, so no release goes out before this form is
approved. The answers have to match what the app shows in Settings, Nearby reminders.

- **Main purpose of the app**: "Lociate pins a voice note to the place where it was recorded
  and reminds the user of it when they come back to that place."
- **The feature that needs background location**: "Nearby reminders. The phone registers
  geofences around the user's own saved places. When the user returns to one, the app shows a
  notification with the note. People arrive at a place with the phone in a pocket and the app
  closed, so the reminder can't work with location only while the app is in use. Positions
  are compared on the phone; the user's movements aren't sent to a server or used for
  advertising. The feature is off until the user turns it on, and everything else works
  without it."
- **Video**: a link that opens without signing in, YouTube (unlisted) or Google Drive. Film a
  phone with a fresh install, in one take where possible:
  1. Open Lociate, go to Settings and then Nearby reminders.
  2. Hold still on the "How your location is used" text until it can be read. This is the
     prominent disclosure, and the reviewer looks for it before any system dialog.
  3. Tap through the steps: the system's location prompt, then "Allow all the time" on the
     system page, then notifications.
  4. Go to a place with a note and show the reminder arrive while Lociate is closed. A note
     stays quiet for its first 30 minutes and for 4 hours after each reminder, so record it
     well before, leave the area and come back.
  5. Tap the reminder and show the note open.

If Google rejects it, the reason is nearly always that the video skips step 2 or that the
wording above and the text in the app differ.

### 3.2 Foreground service: microphone

`FOREGROUND_SERVICE_MICROPHONE` needs a separate declaration. Android stops an app's
microphone in the background without it.

- **Use case**: Background audio access, voice recording.
- **What it does**: "The user taps the record button to record a voice note of up to five
  minutes. The service keeps the recording going when the screen turns off or the user
  switches to another app, for example to look something up while speaking. A notification
  shows that it is recording and has a Stop button. The service ends with the recording and
  never starts by itself."
- **If it is deferred or interrupted**: "What the user says after that moment is missing from
  their note, and they can't say it again in the same way."
- **Video**: tap record, leave the app, show the notification running, stop from it, and open
  the note.

### 3.3 The other forms

| Form | Answer |
|---|---|
| Privacy policy | `https://lociate.app/privacy` |
| App access | Restricted. Give the demo account of section 3.4 |
| Ads | No ads |
| Content rating | Category Utility, Productivity, Communication or Other. No to violence, sex, language, drugs and gambling. Yes to users sharing content with each other: household members hear each other's notes. Yes to sharing location: a shared note shows where it was recorded. No to digital purchases that are random; yes to digital purchases |
| Target audience | 13 and over. The privacy policy says the app isn't for younger children, so don't tick an age group below 13 |
| Data safety | The table in LAUNCH_CHECKLIST.md section 2b |
| Account deletion | `https://lociate.app/support/#delete-account`, and in the app under Settings |
| Advertising ID | Not used |
| Government, financial features, health, news | No to all |

Data safety has to agree with the privacy policy and with what the app sends. Three types are
easy to forget: transcripts (**Other user-generated content**), the account id (**User IDs**)
and the Firebase push token (**Device or other IDs**). All three are collected, not shared,
and used for app functionality. Data is encrypted in transit, and users can ask for deletion.

### 3.4 The reviewer's account

Make an account with a confirmed email address, a household and a few notes, and give it the
Family plan: RevenueCat, Customers, the account's id, Grant entitlement `family`. The server
has to know about it as well, so sign in with it once and open Settings afterwards; the plan
shown there and in `users.subscription_tier` should be Family.

Enter the address and password under App access and keep the password in the password manager,
never in this repository. Add these instructions: "Settings, Sign in. The app also works
without an account. Settings, Nearby reminders turns on the background location feature. The
account has the Family plan, so nothing has to be bought."

## 4. Products

The app looks for these six product ids, exactly as written. It shows the price and the trial
that Google returns, so an offer that's missing here is missing in the app too. Keep the prices
in line with iOS and with `web/src/config.ts`.

Subscriptions (Monetize with Play, Products, Subscriptions):

| Product id | Base plan id | Renews | Price | Offer |
|---|---|---|---|---|
| `premium_monthly` | `monthly` | every month, automatically | $3.99 | 7 days free |
| `premium_yearly` | `yearly` | every year, automatically | $29.99 | 7 days free |
| `family_monthly` | `monthly` | every month, automatically | $5.99 | 7 days free |
| `family_yearly` | `yearly` | every year, automatically | $44.99 | 7 days free |

For each subscription:

1. Create it, then add one **auto-renewing** base plan. Set the price for the United States
   and let Play convert the others. **Activate** the base plan.
2. On that base plan add an offer with the id `free-trial`: eligibility **New customer
   acquisition**, "Never had any subscription in this app", one phase, Free trial, 7 days.
   Activate it too. Without the offer Android sells the plan with no trial, while iOS and the
   website promise one.
3. Don't add a second base plan or offer. RevenueCat would choose between them, and the app
   shows what it chose.

One-time products (Monetize with Play, Products, One-time products), both non-consumable:

| Product id | Price |
|---|---|
| `lifetime_individual` | $59.99 |
| `lifetime_family` | $89.99 |

## 5. RevenueCat's access to Google Play

RevenueCat has to check and acknowledge each purchase with Google. Google refunds a purchase
that nobody acknowledged within three days. Use a service account of its own for this, not the
one GitHub releases with: that one may only release, and this one may not release at all.

1. In a Google Cloud project, enable the **Google Play Android Developer API**, the **Google
   Play Developer Reporting API** and **Cloud Pub/Sub**.
2. Create a service account, for example `revenuecat`, with the roles **Pub/Sub Editor** and
   **Monitoring Viewer**. Create a JSON key.
3. Play Console, Users and permissions, Invite new user: the service account's address, with
   - View app information and download bulk reports (read-only)
   - View financial data, orders, and cancellation survey responses
   - Manage orders and subscriptions
   - Manage store presence, which RevenueCat's guide also lists
4. RevenueCat, the Play app in the project: package `app.lociate.android`, upload the JSON
   file, save. Then delete the file; it's a credential.
5. New rights can take up to 36 hours to work. Until then RevenueCat says that the credentials
   are invalid. Go on only when it shows **Valid credentials**.
6. In the same place, under Google developer notifications, press Connect to Google and copy
   the topic. In Play Console, Monetization setup, paste it as the real-time developer
   notifications topic and send a test. RevenueCat shows when it arrived. Without this,
   renewals, refunds and cancellations reach the server late.
7. Import the six products. Attach them to the entitlements and to the six packages of the
   current offering exactly as the Apple products are (LAUNCH_RUNBOOK.md 5.4 and 5.5).

RevenueCat's own guides:
[service credentials](https://www.revenuecat.com/docs/service-credentials/creating-play-service-credentials),
[developer notifications](https://www.revenuecat.com/docs/platform-resources/server-notifications/google-server-notifications).

Then test it. Add your Google account under Setup, License testing, install the app from the
internal track, sign in and buy Premium Monthly. You pay nothing. Check that:

- the paywall shows six prices, and "7 days free" on the four subscriptions
- RevenueCat shows the purchase and the webhook answered 200
- `users.subscription_tier` is `premium`
- three days later the order isn't refunded in Play Console, Order management

## 6. Store listing

Paste the title, short description and full description from `fastlane/metadata/android/en-US`
into Grow, Store presence, Main store listing. The 512 x 512 icon is ready to upload:
`Lociate/fastlane/store-assets/play-store-icon-512.png`. Still to be made: a 1024 x 500 feature
graphic and at least two phone screenshots. Category Productivity, support address and
`https://lociate.app/support` as the website.

## 7. Closed test

Required for a new personal account (section 1), and worth a week for any account.

1. Run **Release - Google Play** with the track `alpha`. That's the closed track.
2. Add a list of testers. Invite more than 12, since some drop out, and ask them to use the
   app: Google asks what they did and what you changed.
3. Leave it running until the dashboard shows 12 testers for 14 days in a row, then press
   **Apply for production**.

## 8. Production

1. Every item in App content shows a green tick, the products are active and RevenueCat's
   credentials are valid.
2. Countries: choose them under Production, Countries and regions. A track without countries
   reaches nobody.
3. Run **Release - Google Play** from `master` with the track `production`. The first release
   goes to everyone, so set the share to `1`. Later ones can start at `0.1`.
4. Google reviews it. With background location this can take a week or longer. Turn on
   Managed publishing if you want to choose the moment it goes live.
5. When it's live, set `PUBLIC_PLAY_STORE_URL` as in LAUNCH_RUNBOOK.md section 11, install the
   app from Play on a phone that never had it, and open a shared link.

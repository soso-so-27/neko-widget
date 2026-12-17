# Anonymous daily usage ingestion

`POST /v1/usage` accepts schema 1 from the 1107 usage specification. No authentication, cookies, persistent device ID or external analytics SDK. Only allowlisted count names/state values are stored. Unknown count names are discarded. App versions are bounded numeric versions; OS is validated then discarded.

- `day + HMAC-SHA256(secret, day + daily UUID)` deduplicates retries across app versions. The raw UUID is never stored. Production/staging secrets are independent, managed as Worker secrets.
- `usage_days`, `usage_events`, `usage_states` contain aggregate counts only. Devices means daily batches, not independently verified people/devices.
- `usage_dedup` expires no later than 7 days 23 hours after receipt (earlier for old reports). A 15-minute cron and ingestion cleanup remove expired rows. Cron/platform outages can delay physical deletion; this is not a guarantee of provider backup erasure. D1 Time Travel is separate provider-managed recovery storage; the owner explicitly approved up to 30 days in recovery copies on 2026-11-07.
- Daily reports up to 7 days old are accepted; the next UTC date is allowed for client timezones. Payload max 16KiB, max 100 input names, each known count integer 0…10,000; unknown state properties discarded.
- Constant-key rate limiting: 120 requests/minute per Cloudflare location, no IP-derived key. An atomic database quota caps new batches at 5,000 per UTC receipt day. Duplicate accepted batches still return 204. This is abuse reduction, not verified unique-client enforcement.
- `db.batch` makes dedup/quota/aggregate writes atomic. A transient per-request marker only gates the transaction; it is cleared before commit. Failure returns 503; retry is safe.
- Response: 204 accepted/duplicate; 400 invalid; 415 wrong content type; 429 rate/quota; 503 unavailable. Response bodies contain no input. Workers logs/logpush/tails are disabled. No console logging.

## First reach counts

The 1.0.4 builds 451 and 452 accept the same anonymous schema 2 stages as 448.
The broader daily counters are still exclusive to 448. No new names or fields.
Use first_day_by_build.csv to separate these builds. A missing row means
no received opening-day observation, never evidence of zero conversions.
The app keeps the opening build locally and skips the separate reach upload
on other builds and on upgrades from older installations. The previously
shipped 448 client remains unchanged. Install the matching Worker before
distributing 452. No deployed allowlist changes just by merging this code.
For another build, review both allowlists and their tests before release.

Other builds keep the November event list. The version string is untrusted and cannot establish a tester's identity.

Schema 2 on the same endpoint is a separate, bounded aggregate of first reaches, using the day's existing random batch and only allowlisted 1s. No state, start date on later days, persistent identifier, transaction details or content. The iPhone keeps already-reached flags locally. Only new installations with no prior activity or onboarding progress enter this series. The app sends on background when stages change and retries with the daily report, within seven days. Force quits, offline exits without another launch and OS suspension can all cause undercounts. Reinstallation can count again.

The Worker deduplicates each stage via a separate day-scoped HMAC in the existing table. One new snapshot costs one quota unit. Raw keys and stage combinations are not retained. The original daily totals, devices and states are separate. Deploy the backward-compatible Worker before enabling measurement in a new build. No D1 migration.

- `first_day.csv` groups the opening day across builds. Read no_offer_yet as no Plus screen observed, offer_without_trial as no actionable free trial observed (eligibility, membership, restoration or load failure may explain it), untapped as trial offered without a tap, unconfirmed as no verified free-trial transaction yet. These are observations, not confirmed abandonment. Widget setup, photo permission and completing onboarding can occur separately.
- `milestones.csv` counts each first reach in the observation window by day, reporting build and first_day/subsequent. Include later first offers and trials here. A return is an active day after the first local day. Do not join users across days or divide later counts by that day's installs. No user-level cohort or attribution is possible.
- Daily schema 1 separates first_open, trial_ready, trial_tapped, trial_verified. Ready/tapped are occurrences, verified is a first verified free trial on this installation. Paid purchases and restores are not trial starts. Existing purchase result totals still reflect application confirmation separately.

## Optional paper-book poll

The button in the annual book calls POST /v1/paper-a5-20p-5980 only after a
manual confirmation. The two JSON fields are choice (wouldBuy, lowerPrice,
digital) and nonce (a fresh random UUID for that submission). No name, photo,
book title, year, account, analytics batch or app state. A selection saved in
456 is an unsent draft. A missing endpoint hides the entry. Screenshot
fixtures use local responses only.

Before distributing the client, apply paper-interest.sql to the existing
usage D1 for the intended environment, then deploy the matching Worker.
Do not rerun schema.sql on an existing database. The small migration can
be reapplied without resetting totals. A missing table fails closed with 503.
Keep the offer, price, table, path and local key version together if these
terms change. Roll back the Worker independently, retaining the counts.

Only a committed vote or its retry returns 204. The random nonce is used
only for a scoped HMAC in usage_dedup, expiring after 7 days 23 hours.
The existing global request limit, quota and expiry cleanup also apply.
The app keeps only a completion flag after success. It never automatically
retries. These are response counts, not verified unique people. Reinstalls
and retries after expiry can count again.

Read the three all-time totals through authenticated D1 access only.
In order these mean yes at ¥5,980, yes at a lower price and digital only.

~~~sql
SELECT choice, total FROM paper_a5_20p_5980_v1
ORDER BY CASE choice WHEN 'wouldBuy' THEN 1 WHEN 'lowerPrice' THEN 2 ELSE 3 END;
~~~

## Deployment / rollback

Existing Workers Standard account; separate new Workers and D1 databases for staging/production. No existing business service, DNS, Access, Apple setting or customer data is changed. Configs contain resource IDs, never secrets. Fixed cost does not increase; included-plan limits and overage charges still apply.

1. Create a dedicated D1 per environment and apply `schema.sql` only to that empty DB.
2. `node NekoWidget/SharingService/node_modules/wrangler/bin/wrangler.js deploy --config UsageService/wrangler.staging.json`
3. Set a random 32-byte `HMAC_KEY` through secret stdin, never logs/repository. Without it the endpoint returns 503.
4. Verify synthetic duplicate POST/readback and log settings. Repeat production.
5. Future rollback: deploy the prior Worker version; retain its DB and HMAC secret so dedup history survives. To stop sending, ship an empty `UsageReportURL`. To stop accepting immediately, disable the dedicated endpoint or deploy a 503 response; do not clear aggregates or affect business services.

`0.0 (1)` is the reserved synthetic app version and excluded from exported reports. The initial synthetic fixture remains in each dedicated DB, not in user data.

## Export

Run from repository root with existing authenticated Wrangler:

```powershell
node UsageService/export.mjs production 2026-11-01 2026-11-30 C:\Users\soya_\Documents\usage-2026-11
```

Writes aggregate-only `days.csv`, `events.csv`, `states.csv`, `plus.csv` into a new directory. No public export endpoint. `device_fraction` uses same-day/app reporting batches as denominator. `count_ratio` compares daily offer/purchase event totals, not a person-linked conversion funnel or cross-day cohort. Purchase-only contexts are included with zero shown and empty ratio. Empty data still writes headers.

## Build / disclosure

- Production App Store candidate → production URL; media-staging → staging; disabled/pairing/review-preview → empty; synthetic production CI → empty. Share extension/widget have no usage endpoint.
- Existing ProductInteraction stays Linked=true, Tracking=false. Analytics is added beside AppFunctionality as approved; no duplicate entry. Anonymous ingestion does not erase the app's separate existing linked functionality declaration.
- No App Store Connect or public privacy page changes in this PR. Claude handles counting, opt-out UI and public text.

Tests: `node --test UsageService/worker.test.mjs` uses the SharingService locked Miniflare dependency and real local D1. `python NekoWidget/ci/test-usage-report-config.py` checks URL separation/manifest. Existing production and owner archive validators bind the processed endpoint.

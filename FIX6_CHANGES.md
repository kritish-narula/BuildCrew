# fix6: worker feed: no prices sent by themselves, newest first, no fair price on the card, filters that work

Owner report (real phone, demo mode): "After I open the worker page, a price is sent by itself after 4–5 seconds", "rank them
by most recent always: I posted a job, opened it, came back and it had moved down", "remove the fair price from here?",
"the filters have some issues".

## 1. "Price sent" appeared without the worker sending anything

**Root cause (demo backend, `mobile/lib/core/demo_api.dart` `_simulate`).** On jobs posted from this phone (`sim == true`) the
demo plays the other side of the marketplace: sample workers send scripted quotes (urgent job: after ~4 s and ~10 s;
normal job: ~15 s / 35 s / 60 s). The workers were picked as "the first 2–3 workers of the trade" in the sample data. The
first mason is **Ramesh (w1)** and the first plumber is **Imran (w3)**, the same accounts the owner signs in to. So he posted
as Priya, switched to Ramesh/Imran, and a few seconds later the card said "Price sent ₹400": a quote the simulation had
placed **in his own account's name**. The app itself never sends a price without a tap: in the app, the only ways to call
`placeBid` are the worker's Send button (`quote_submit.dart`) and the offline outbox replaying a quote the worker queued
himself.

**Fix.**
- The demo data now remembers every account that has signed in on this phone (`device_logins`). It is updated on every
  demo sign-in / "switch account" (`verifyOtp`), and on the next read for sessions restored from before this fix
  (`_noteDeviceLogin`, called from `_simulate` and `workerJob`).
- The scripted marketplace never acts for these accounts or for the signed-in user:
  - single-job scripted quotes: the pool skips device logins (and the job's own customer and suspended workers). It now
    picks "workers who have not quoted yet" instead of a position in the list, so a removed quote is replaced by another
    worker. **The customer still gets quotes** ("Finding your worker" keeps filling up) as long as some worker of that trade
    has not signed in on the phone.
  - a "send to X first" job addressed to a device-login worker gets no scripted quote: X answers himself.
  - team sites: scripted applications skip device logins (and are now marked `sim_auto`).
  - scripted team check-ins (~20 s after a team is paid) skip device logins (before, only the current user was skipped).
  - scripted acceptance of a worker's quote by a sample customer (`sim_accept`, ~30 s) no longer happens when the customer
    is an account the owner has signed in to (e.g. Priya). He accepts his own quotes.
- **Existing installs:** a pending scripted quote already in a device-login worker's name is removed when that worker
  signs in (or on the next read), together with the customer's "new quote" notification for it. If the job is left with no
  quotes it goes back to `open`, and the next read lets another worker quote. A scripted quote is one with `sim_auto`, or a
  team application with no `client_ref` on a job posted from the phone (every real quote from the app has a `client_ref`).
  Accepted quotes and real quotes are never touched.
- Unchanged (real, documented automations): 48 h auto-confirm / auto-rating, same-day payout settling, police verification
  approval, urgent-window lapse, urgent job alerts.

**Real backend:** checked; it has no auto-quote path. A `Bid` is created only in `domain/flows.place_bid` (called only
by `POST /worker/bids`, the worker's own request), in `domain/trust.py` (the accepted ₹0 bid of a warranty re-fix for the
same worker, which is not a quote) and in `seed.py`. The real backend needed no change.

## 2. Order: always newest first

**Root causes.**
1. `quotedLast()` moved every job the worker had quoted to the bottom. The scripted quote from (1) made the owner's new job
   count as "quoted", so it dropped below older jobs.
2. `FeedFilters.apply` compared `posted_at` **as strings**. Demo times are local ISO without an offset; server and seeded
   times can be UTC with `Z` / `+00:00`. Compared as text, the order across these formats is wrong.
3. "Newest" also pinned urgent jobs above newer ones.

**Fix (`mobile/lib/core/imp2_logic.dart`, `feed_logic.dart`, `worker_shell.dart`).**
- Times are parsed (`FeedFilters.postedAt` gives a `DateTime` instant), so local and UTC times sort correctly. Jobs with a
  missing or unreadable time go last. All sort orders use this to break ties.
- Default "Newest" is pure recency. Urgent jobs keep their red border and pill but are not pinned. "Best for you" still puts
  urgent first.
- `quotedLast` is removed. A quoted job stays where it is and shows "Price sent ₹X".
- Opening a job (`SeenJobs`) only removes the NEW badge and never affects the order. The id tie-break keeps the order the
  same on every 4 s refresh.
- Server order checked. The backend `/worker/feed` and the demo feed return urgent, then direct requests, then newest.
  The app re-sorts every list with the chips, and direct requests go to the To-do tile, so the server order is only a
  fallback. It was left unchanged (backend tests rely on it). The demo feed's own sort now also parses times.

## 3. Fair price removed from the job card (agreed: a good change)

On the card the range is clutter, and it anchors prices: an estimate can be wrong for the actual work, and workers copy it.
A worker needs it only while choosing a price. Removed: "Fair ₹X–Y" on feed cards, the `feedFairRange` helper, and the
demo feed's per-card fair-range calculation (one less pricing run per job on every 4 s poll). The money row now holds only
the bonus pill. **Kept:** the fair range and the minimum-wage hint in the quick "Send price" sheet and on the job screen
(both load the job detail's `fair_range`). The backend still sends `fair_low_inr` / `fair_high_inr`. Older app versions use
them and they do no harm.

## 4. Filters: audit and fixes

| Chip / rule | Problem found | Fix |
|---|---|---|
| Near me (3 / 10 km) | A job with an unknown distance was **kept**. With the worker's location unknown (the server sends no `distance_km`), the chip filtered nothing and looked broken. | Strict filter: an unknown distance is not "near". With no distances known (`FeedFilters.distanceKnown`), tapping Near me first runs the location permission flow (same as the blue "Turn on location" banner): the location is sent, the feed reloads, then the distance sheet opens. If he refuses, the chip stays off. |
| Trade | The saved trade was used for every account on the phone. Signing in as a worker without that trade (or with one skill, so no trade chip) hid every job, and no trade chip was shown to undo it. | `FeedFilters.forTrades`: once the profile loads, a trade the worker cannot pick is dropped (and saved). |
| When (today / tomorrow / week) | `start_date` given as a full UTC time was not moved to local time. | It is now read in local time. Unchanged and covered by tests: scheduled time wins (UTC or local), slot jobs use their scheduled day, open work that is past due counts as today and this week, a job with no date never matches a day filter. |
| Sort | Newest compared strings and pinned urgent. | See section 2. Labels unchanged (Newest / Best for you / Nearest / Highest pay). |
| Persistence | The v1 → v2 migration was read again on every launch and never written. | Written to the v2 key once. Garbage or wrong types fall back to defaults. |
| Clear filters, header count, empty state | Checked: "N jobs for you" and "N new jobs" both count the filtered list. The "No jobs match" empty state with Clear filters shows when the chips hide everything. Clear keeps the sort. | No change needed. |
| Direct requests / quoted jobs | Direct requests sit in the To-do tile and are never filtered. Quoted jobs used to sink. | Quoted jobs stay in place (section 2). |
| Server / demo feed filtering | The server sends only the worker's trades and, with a known location, jobs within 15 km. The chips narrow this further, so they do not conflict. | No change. |

## 5. End-to-end flow, checked in code

Open job, then back: same order, NEW badge gone. Quick Send price: "Price sent ₹X" in the same place. ⋮ Save / Not
interested (with Undo) reload the list. Pull to refresh and the 4 s poll use the same deterministic sort.

## Tests

- `test/imp2_test.dart`:
  - pure-rule tests updated: Newest is pure recency; Near me is strict, including exactly 3 km and 3.1 km.
  - new pure-rule tests: `distanceKnown`; mixed local / `Z` / `+00:00` / unreadable timestamps; quoted and urgent jobs in
    recency order, the same on every rebuild; When with UTC / local / date-only / week edge / no date; `forTrades`;
    wrong-type prefs; v1 → v2 migration written once.
  - new widget test: Near me with an unknown location asks first (refused: nothing; given: the sheet).
- `test/feed_test.dart`:
  - "quoted jobs sink" changed to "keep their place". New: opening a job never reorders.
  - card test: no fair price, the bonus pill only on the homeowner job.
  - the home widget test now expects a quoted jn1 to stay above j1.
  - new demo-backend group "scripted quotes never use an account signed in on this phone":
    - Ramesh signed in before Priya posts: the customer still gets quotes, none from w1, and Ramesh has no "Price sent".
    - older install: w1's scripted quote is removed when Ramesh signs in, its notification is gone, and another worker
      quotes.
    - a real quote is never removed.
    - the feed puts a just-posted job first, its order is the same on re-read, and it has no fair fields.
- No Flutter SDK locally: the Dart code and tests have **not** been compiled or run here. CI (`check.yml`) compiles them,
  runs the tests and regenerates the `ds_worker_home` / `feed_worker_home` screenshots (card without fair price).

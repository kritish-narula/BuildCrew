# FX7 – no fair price, NEW badge rules, posted-time chips, ride estimate, audio audit, Post-a-job map

Branch `agent-fx7`. Owner requests from v1.2.1 phone screenshots, plus three follow-ups (A route/directions, B audio,
C Post-a-job map).

## 1. Fair price removed from the whole app
- **Worker job screen**: the green "Fair ₹370 – ₹660" line, the "Fair price for this job … your price is in the fair
  range" banner, the "about 0.4 days of work" text and the fair range in the read-aloud are gone.
- **Quick Send price sheet**: the fair banner is gone; the sheet shows "Your price" over the field.
- **Customer quotes**: no "Fair price ✓ / Below minimum wage / Higher than usual" verdicts, no "Fair price" reason
  in the Best-match line. `cxBestMatchInfo`, `i2WalkWorker2B`, `levelFairNote`, `pjDescHelper` reworded.
- **Contractor wage step**: "Fair wage ₹X – ₹Y per day" became "Minimum wage ₹X per day." (`fxTeamMinWage`).
- `lib/widgets/fair_price.dart` deleted; unused keys removed from fragments and every ARB (`fairRange*`,
  `fairYourPrice*`, `fairBadgeFair/High`, `fairBelow*`, `dsFair`, `cxFairPrice`, `teamWageHint`, `feedBelowMin`,
  `feedMinPrice`). `fairBadgeBelow` stays (contractor-side minimum-wage pill).
- **No prefill from the median**: `suggestedQuote` returns only his own earlier quote; otherwise the field is empty
  with the hint "Type your price / अपना दाम लिखें" and Send is disabled.
- **−/+**: from empty, + goes to the first step (₹100 on the sheet, ₹100 minimum on the job screen) or the minimum wage
  if that is higher; − is disabled at/below the minimum (`nudgePrice`, `lowestQuote`).
- **Minimum wage = validation only, same rule in both places** (`quoteBlock`): below it a short red line
  "Minimum ₹X for this work" (`MinPriceLine`) and Send stays disabled. The job screen used to only warn.
- **API**: worker job detail sends `min_price_inr` (legal minimum, never scaled) instead of `fair_range`; the feed no
  longer sends `fair_low_inr`/`fair_high_inr` (backend + demo). `minWageFloor` still reads an old server's
  `fair_range.min_wage_total`. The customer bid `fair` object and the match score's internal verdict are kept on the
  server (unused by the app); internal pricing for floors/sorting ("Highest pay") is unchanged.

## 2. NEW badge (`isNewJob`, `feed_logic.dart`)
- Always NEW in the first 3 minutes after posting, even if he opened it; after that NEW until he opens it (24 h max);
  never once he has sent a price. Evaluated with the current time at every rebuild (the 4 s feed poll flips it, no new
  timers). A phone clock slightly behind the server counts as age 0.

## 3. Job card v4 + feed order
- Top row: the **posted-time chip** (`PostedChip`, `posted_time.dart`): "⚡ Posted 5 min ago" bold; < 15 min orange
  (brandDark on brandSoft, orange border), < 1 h dark ink on a light chip, older muted grey. NEW / Urgent / saved on
  the right of the same row (wraps under it on narrow screens).
- Then trade line, bold 2-line summary, "📍 Locality · 4.9 km" (time no longer in it), "📅 Tomorrow, 9:30 AM · 2 tasks",
  bonus pill, orange **Send price** or the **Price sent ₹X** pill. Applied cards are muted (bg colour, no shadow).
- Relative words with plurals in en/hi/hinglish: just now / 1 min ago / 5 min ago / 1 hr ago (1 घंटा पहले) / 2 hr ago
  (2 घंटे पहले) / yesterday / on 12 Dec (`fxJustNow`, `fxMinAgo`, `fxHrAgo`, `fxYesterday`, `fxOnDate`, `fxPostedAgo`).
- Sorting stays strictly newest first by posted time (FeedFilters default); with the Newest sort a thin section label
  appears where the list crosses "Just now (< 1 h) / Earlier today / Yesterday / Older" (`FeedBucketHeader`).

## 4. Design touches
- Worker job screen: Save / Not interested are now labelled 48 dp buttons under the where/when card (were bare app-bar
  icons); trade line 16 bold; price field border turns red when blocked; map 180 dp.
- Customer quote card: name + marks, "★ 4.8 · 23 jobs · 1.2 km" on one wrap-safe line, big price + Lowest, a
  "Fixed price — locked once you accept" note on pending quotes, then chips and actions.

## A. Ride estimate + Directions before hiring (`lib/widgets/travel.dart`)
- Origin: GPS fix, else his home/base (`my_home` now in the worker job detail, backend + demo), else the server's
  `distance_km`. Destination: the job point rounded to 3 decimals (~110 m) = the approximate area centre.
- Road route via `RouteService` (OSRM, respects `allowNetwork`); offline/failed → straight line × 1.3 at 20 km/h,
  shown with "~". Line: "🛵 6.2 km · about 18 min by bike" (+ "from your home" when GPS is off).
- Job screen: the line above the map, the route drawn in blue on the area map (privacy circle kept, map fitted to him +
  the area), and a 48 dp **Directions** button → `https://www.google.com/maps/dir/?api=1&destination=<lat>,<lng>&travelmode=two-wheeler`
  with a `geo:` fallback and a short "Could not open maps" snackbar. After hiring the old exact-pin directions stay.
- Quick sheet: the same line, compact, under the locality.

## B. Audio audit (`media.dart`, `speech.dart` coordinator unchanged)
- Already OK: one source at a time (AudioFocus), stop on push/pop/tab/background, delayed auto-read cancelled on leave,
  auto-read once per job open (not per poll), recorder and voice-price input silence playback first, players stop on
  dispose (sheet closed → its player is disposed and stops).
- Fixed: a voice note whose URL/loading finished after another note was tapped, read-aloud started or the user left no
  longer starts (last tap wins: tap sequence + focus epoch); tapping play after a note finished replays it (it used to
  need two taps); load/playback errors show "Could not play. Tap to try again." (snackbar + inline line on the big
  player + red retry icon) and free the audio focus; the feed card's round play button shows a progress ring while
  playing; `ReadAloud.auto` never starts while something is already audible.
- Chat has no voice playback in this codebase (nothing to fix there).

## C. Post-a-job map blank until tapped
- Cause: the GPS answer arrived before the map was ready; `MapController.move` threw (swallowed) or moved a camera
  without a viewport, so no tiles loaded until a touch. `LocationPicker` now waits for `onMapReady`, queues early
  moves, does the first camera move on the next frame (tiles load at once), focuses at zoom 16, and re-centres by
  itself when the parent passes a newly captured location. `TrackingMap` now also fits the route on `onMapReady`; the
  job map opens fitted via `initialCameraFit`.

## Tests
- `feed_test.dart`: NEW rule (3-minute window after opening, quoted never NEW, clock skew), freshness and buckets,
  strict newest first, empty price + blocked Send + −/+ floor (`quoteBlock`, `nudgePrice`), time chip words/colours and
  position, Hindi plurals, quick sheet empty field + minimum-wage line, job screen: no "fair" text, empty field, Send
  off, minimum-wage block, ride line + Directions; existing tests updated (prefill expectations, `dsFair`, `feedMinPrice`).
- `fx7_test.dart` (new): area rounding + directions URL, straight/route estimates, origin fallbacks, OSRM via
  `RouteService.httpGet`, offline fallback, travel line en/hi, Directions failure snackbar + 48 dp, LocationPicker
  centring before ready + re-centre.
- `audio_test.dart`: auto-read does not talk over a playing note; a broken note shows retry + frees focus.
- `flow_test.dart`, `imp2_test.dart`: `fair_range` → `min_price_inr`; labelled Save / Not interested.
- Backend: `test_pricing.py`, `test_team.py` updated; 219 passed.
- Screenshots (`screens_test.dart`, group "fx7 screens", en/hi, 360/320, 1.3×, worker 1.5× at 320):
  `fx7_worker_job_detail` (fake road route → blue line + "6.2 km · about 18 min" + Directions), `fx7_worker_job_detail_offline`,
  `fx7_worker_feed`, `fx7_quick_quote_sheet`, `fx7_customer_quotes`, `fx7_post_job_where`.

## Assumptions / risks
- No Flutter SDK here: nothing was compiled locally. Watch for: record patterns in collection-for
  (`for (final (i, j) in jobs.indexed)`), `MapOptions.onMapReady`/`initialCameraFit`, `ScaffoldMessenger.maybeOf(...)?..`.
- Bike time = OSRM driving time (car profile) – close in town traffic; the fallback uses 20 km/h.
- The contractor's daily-wage field is still prefilled with the market median (contractor side, not a worker quote).
- "Highest pay" sort still uses the server's internal estimate (no number is shown).

## CI fixes (round 2)
- `RouteService.fetch` deadlock: `whenComplete(() => _inflight.remove(key))` returned the in-flight future itself, so
  `whenComplete` waited on itself and every uncached road-route fetch hung forever (tracking map + the new ride
  estimate). The callback now removes the key without returning it.
- `LocationPicker`: the first-frame "nudge" after `onMapReady` moved the camera back to `initial` when a GPS move had
  already landed between ready and that frame. It now only nudges when nothing has moved the map yet.
- Tests: audio retry test taps the big player's play button (the card centre is its label area) and lets the snackbar
  time out; the fix6 order test uses jobs older than the 3-minute NEW window; the time-chip test uses a tall view so the
  lazy list builds all four cards.

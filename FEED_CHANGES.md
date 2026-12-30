# Worker feed: compact bonus line, compact job cards, quick "Send price"

The owner's request (from a real-phone screenshot of the worker Jobs home): the bonus card is too big, each job card takes half the screen, new jobs are hard to spot and quoting takes too many taps.

## What changed for the worker

1. **Bonus is now one line on home.** Under the "Paisa mila?" cards there is a single green row, about 64 dp tall: a gift icon, "Your bonus this month", and the amount on the right in large bold white (`+₹56`). If this month's bonus is still ₹0 (or not loaded yet), the right side says `+₹20/job` instead of `₹0`. Nothing else is on it. Tapping it opens the Earnings tab. The big bonus card on Earnings (`BonusHero`) has not changed. The "Paisa mila?" cards stay above the line.
2. **Compact job card** (`JobCard`, worker_shell.dart). 3–4 jobs now fit on a 360×800 screen.
   - **Left:** one 64 dp photo with rounded corners. Tapping it opens all the photos full screen. A job with no photo shows its trade icon.
   - **Right:** a row of chips (`NEW`, `Urgent`, trade, and the green "+ up to ₹20 bonus" pill), then the one-line AI job summary (falls back to the trade names), then "Kothrud · 1.2 km · 12 min ago" (adds "· 2 tasks" for jobs with several work cards), then the time the work is wanted.
   - **Team jobs:** keep a short "needs" banner (`max: 2`). The cash / insured tags stay.
   - **Bottom row:** the orange **Send price** button (team jobs: "See and join team"); the voice-note play button (48 dp, tap to play, never auto-plays) or, for a job with no voice note, the read-aloud button; then **Save** and **Not interested** as 48 dp icon buttons with tooltips. With large system fonts (>1.2×) the button takes the full width and the small buttons move to their own row above it.
   - **Quoted jobs:** "Price sent ₹X" replaces the button, and the card sinks below every job that has not been quoted yet. A quote waiting offline still shows "Saved, will send".
   - **Direct ("hire again") requests in To do:** keep their banner and the Decline button.
   - Tapping anywhere else on the card still opens the full job screen.
3. **NEW badge and order.**
   - **Default order is now Newest first.** `FeedSort.newest` is the default and comes first in the sort sheet; urgent jobs stay on top, as before.
   - **Old saved setting:** saved filters moved from `feed_filters_v1` to `feed_filters_v2`. A v1 choice is read once: its chips are kept and its order is reset to Newest.
   - **Which jobs get the badge:** a job posted in the last 24 h that the worker has neither opened nor quoted gets a bright blue `NEW` badge and a blue border.
   - **Seen jobs are stored on the phone.** `SeenJobs` (core/feed_logic.dart) saves seen job ids in SharedPreferences (`feed_seen_jobs_v1`, at most 300). A job counts as seen when it is opened from the feed, when the job screen loads (from any entry point), when the quick sheet opens, and when a price is sent.
   - **Header:** a small blue "3 new jobs" pill sits next to "N jobs match your skills". The header and the filter chip row (still one horizontally scrolling row) are tighter. Pull-to-refresh and the 4 s refresh are unchanged.
4. **Quick "Send price" sheet** (features/worker/quick_quote.dart).
   - **Which jobs:** single-card homeowner jobs. Team jobs, jobs with several work cards and hire-again requests open the full job screen instead (`needsFullDetail`).
   - **What the sheet shows:** the job summary, trade and bonus chips, locality · distance · posted time, a 120 dp photo strip (tap for full screen), the customer's voice-note player, the customer reliability chip, and the Fair-price banner (fair range plus a minimum-wage warning).
   - **The price field:** prefilled the same way the job screen does it (`suggestedQuote`: his earlier quote, else the fair median rounded to ₹50 and never below the minimum wage), with −₹100 / +₹100 buttons and one big "Send price ₹X".
   - **Same send path as the job screen.** Sending goes through `submitQuote` (features/worker/quote_submit.dart), which `JobDetailScreen` now uses too. Both get the same ₹100 floor, the same offline-safe `Outbox.instance.bid` (queued without network, server-side checks for job state, trade, team slots and re-quotes) and the same "Price ₹X sent!" / "Saved, will send" dialog and error display.
   - **Minimum wage:** a price below the job's minimum wage (`fair_range.min_wage_total`) cannot be sent from the sheet. The button reads "Minimum ₹X" and is disabled, and a red line explains why.
   - **See full details:** this link opens the job screen.

## Voice note on the card (no audio URL in the feed)

The feed still carries no audio URL. This is on purpose: the backend test `test_worker_feed_has_audio_badge_but_no_audio_url` requires it, and the job detail hands out a signed URL only when `can_access_job_media` allows. So `AudioPlayerCard` gained `compact` (a 48 dp round button) and `resolveUrl` (an empty `url` is looked up on the first tap). On the feed, the first tap loads the job detail and plays its first voice note. Its label says "Play voice note · 0:24".

## Demo data

The demo seed has three new open mason jobs, so Ramesh's feed shows NEW and newest-first: jn1 (Priya, 5 min ago, voice note, today 5 PM), jn2 (Neha, 3 h ago) and jn3 (Priya, 26 h ago, no NEW badge). Together with j1 (40 min) and j6 (20 h), Ramesh sees 4 NEW jobs. An existing demo install keeps its stored data until Profile → Reset demo data.

## Files

- New: `mobile/lib/core/feed_logic.dart` (SeenJobs, isNewJob, quotedLast, needsFullDetail)
- New: `mobile/lib/features/worker/quote_submit.dart` (submitQuote, suggestedQuote, minWageFloor, step constants)
- New: `mobile/lib/features/worker/quick_quote.dart` (QuickQuoteSheet, showQuickQuoteSheet)
- New: `mobile/lib/l10n/fragments/feed.json` (en / hi / hinglish), merged into every ARB
- `mobile/lib/features/worker/worker_shell.dart`: JobsTab (bonus line, header count, ordering, quick quote, voice resolver), compact JobCard, NewBadge
- `mobile/lib/features/worker/job_detail.dart`: uses submitQuote / suggestedQuote and marks the job seen
- `mobile/lib/widgets/wk5_widgets.dart`: `BonusLine`
- `mobile/lib/widgets/media.dart`: `AudioPlayerCard(compact:, resolveUrl:)`
- `mobile/lib/core/imp2_logic.dart`: Newest is the default, plus the v1 → v2 migration of saved filters
- `mobile/lib/core/demo_api.dart`: seed jobs jn1 / jn2 / jn3
- No backend change.

## Tests

- New `mobile/test/feed_test.dart`:
  - **Rules:** the NEW rule, seen ids kept across restarts and capped, quoted jobs sink, which jobs need the full screen, Newest as default plus the v1 migration, suggested price and minimum-wage floor.
  - **Widgets:** the bonus line shows its amount and taps through; it shows "+₹20/job" at ₹0 and when not loaded; the bonus line and compact cards don't overflow at 320 dp with 1.5× text (en and hi); the NEW badge, Send price, Price sent and the 48 dp save/hide tooltips.
  - **Demo flows:**
    - Bonus line: below Paisa mila, no big card on home, tap opens Earnings with the big card.
    - Feed order and NEW: newest first, "4 new jobs", and after opening jn1 the badge is gone, the count says 3 and the id is saved in prefs.
    - Quick sheet: prefilled with the suggestion; blocked below the minimum wage; +/−₹100 work; it sends a pending bid at that price through the normal dialog; the card then says "Price sent" and sinks.
    - The two-card job j1 opens the full screen, and "See full details" works.
- `wk5_test.dart`: the home test now expects `bonusLine` and checks that `bonusHero` is not on home.
- `imp2_test.dart`: the "no chips" test now checks the Newest default, plus a separate "Best for you" test.
- `screens_test.dart`: new `feed_worker_home` and `feed_quick_quote_sheet` screenshots (en and hi at 360×800 and 320×640, at 1.3× in en and hi, and at 1.5× en on 360 and 320).
- Backend: unchanged; 219 tests pass.

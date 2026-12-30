# Design pass: worker Jobs home v3 and consistent screens

The owner looked at the worker Jobs home on his phone with a large system font and asked for a cleaner, denser design. He also asked for other screens to be polished where needed. Business logic, money flows and navigation are unchanged.

Design language used throughout:
- **Type sizes:** screen title 20–22 sp bold, card title 16 sp bold, body 15–16 sp, meta 13 sp in `kInkMuted`.
- **Spacing:** 16 dp card padding and 12 dp between cards.
- **Chips:** compact (38 dp chips with 48 dp tap areas).
- **Buttons:** one clear orange primary action per card or screen.

## Worker: Jobs home (`features/worker/worker_shell.dart`, `JobsTab`)

1. **Top bar.**
   - It shows "Namaste, Ramesh" (20 sp, extra bold) over a small line: "● Online · 5 jobs for you". The dot is green when online, grey when offline, and comes from the worker profile's `is_online`. If the profile hasn't loaded yet, only the job count shows.
   - On the right are the read-aloud button (small, 48 dp target), the notification bell (unread badge) and messages (unread badge).
   - The bar scrolls with the list, so tiny phones with large text keep the most room for jobs.
2. **"Paisa mila?" cards** stay right below it. Their behaviour is unchanged.
3. **Summary strip** (`HomeSummaryStrip`, `widgets/design_widgets.dart`). This one row of about 60 dp replaces the separate big bonus line and the big "To do" box.
   - **Green tile** `bonusTile`: "Bonus this month +₹16" (`+₹20/job` at ₹0). Tapping it opens Earnings, which still has the big `BonusHero`.
   - **Amber tile** `todoTile`: "To do 4". Tapping it opens the existing to-do screen. Its screen-reader label lists what is waiting ("⭐ 4 to rate · 🔧 1 re-fix").
   - With nothing to do, the to-do tile is hidden and the bonus tile takes the full width.
   - At 1.4× text or more on a phone narrower than 360 dp, the two tiles stack.
   - `BonusLine` is kept as a widget. Its own tests still use it, but home no longer shows it.
4. **Section header.**
   - "Work near you" with the blue "4 new jobs" pill (`newJobsCount`).
   - Below it, the filter row (`FeedFilterBar(compact: true)`):
     - The chips are 38 dp tall with a 48 dp tap area, smaller text and icons.
     - The row scrolls sideways and fades out at the right edge, so a chip cut off by the edge reads as "scroll for more" instead of "Whe…".
     - The same chips, keys and behaviour: near me, urgent only, when, trade (2+ skills), sort, clear.
5. **Job card v3** (`JobCard`). Every key and behaviour is kept: NEW badge, tap opens the job, quick Send price sheet, voice play, save, hide, Price sent, offline "Saved, will send", direct request with Decline, team banner, money tags.
   - **Left:** a 56 dp rounded photo (tap opens the photos), or a tile in the trade's colour with the trade icon when there is no photo.
   - **Line 1:** the trade names as compact coloured text with the icon ("Plumber · Mason"). The colour is darkened so 13 sp text stays readable. A small bookmark appears when the job is saved, then the NEW badge on the right.
   - **Urgent jobs** (rare, red border) get the red "Urgent · within 2 h" pill on its own short line.
   - **Line 2:** the AI summary, bold 16 sp, at most 2 lines.
   - **Line 3:** one line ending in "…": "📍 Jalandhar-II · 4.9 km · 44 min ago".
   - **Line 4:** one line: "📅 Today, 9:30 AM · 2 tasks".
   - **Money line:** green "Fair ₹1,100 – ₹1,750" plus the small green "🎁 + up to ₹20 bonus" pill (`BonusPill(compact: true)`, same key and colour). It wraps with large text.
   - **Bottom row:** a wide orange **Send price** (`PrimaryButton(compact: true)`, 46 dp with a 48 dp target), the round voice-note button (or read-aloud), and a **⋮ menu** (`jobMore-<id>`, tooltip "More options") holding *Save for later / Remove from saved* (`markSave`) and *Not interested* (`markHide`).
   - **Quoted jobs:** a green "Price sent ₹X" pill replaces the button.
   - **About 210 dp per card at 1.0×** (was about half the screen). After the header, 3+ cards fit on a 360×800 screen. Everything wraps or ends in "…" at 320 dp and 1.5× text.
   - **Fair price data:** the card now has a fair price. The feed gained `fair_low_inr` / `fair_high_inr` for homeowner jobs, in the backend (`routers/worker.py`) and the demo (`demo_api.dart`). They use the same level-scaled `fair_range` the job screen and the quick sheet show. `feedFairRange()` (`core/feed_logic.dart`) reads it, also from a `fair_range` map, and returns null when it is missing. Then the card shows only the bonus. Team jobs never show it.
6. **Empty feed** (`FeedEmptyState`): a bell icon, "No new jobs right now", "We'll notify you as soon as new work comes up near you.", a **Check again** button (reload), and **Clear filters** while a chip is on. The existing "No jobs match" state (chips hid everything) is unchanged.

## Worker: job detail (`features/worker/job_detail.dart`)
The top now reads in this order:
1. Direct and urgent banners, as before.
2. A trade line: "🔧 Plumber · Mason" (`detailTrades`).
3. The AI summary card(s).
4. The where / when / quotes card (`detailMeta`), which now ends with a green "Fair ₹X – ₹Y" line (`detailFair`, homeowner jobs).
5. The green bonus strip.
6. The job-changed note and the customer chip.
7. The map, work cards and so on.

The sticky "Send price" bar, the price field, the ±50 buttons and the fair-price banner beside the field are unchanged.

## Worker: My quotes (`BidsTab` / `_BidRow`)
- The screen title is 22 sp extra bold.
- **Each row:**
  - A 48 dp thumbnail.
  - **Line 1:** the price (20 sp) with the status chip next to it, wrapping when narrow:
    - amber "Waiting for customer"
    - green "Accepted — you got the job!"
    - grey "Not selected" / "Withdrawn"
  - **Line 2:** the job in one line ("Mason · Kothrud").
  - **Line 3:** "2 hr ago · Today, 9 AM".
  - The read-aloud button.
- **While waiting:** the "Job changed" pill and the withdraw button on one wrapping row.
- New keys: `bidRow-<id>`, `bidStatus-<id>`.

## Worker: profile
- Sections are spaced the same way (18 dp above each heading). The double gap above the level card is gone.
- A new **"More"** heading (`profileMoreSection`) groups the shortcuts (availability, UPI, insurance, invite, alerts) under their own title instead of under "Money & verification". The shared settings tiles have not changed.

## Customer: Home and Bookings (`features/customer/customer_home.dart`)
- Spacing and type only; no flow changes:
  - The greeting app-bar title is 20 sp extra bold.
  - Booking cards use 16 dp padding, and the locality is on one line.
  - There are 12 dp gaps between booking cards, between finding cards and under action cards.
  - The double 20 dp gap under "needs your attention" cards is gone.

## Strings
New `lib/l10n/fragments/design.json` (en / hi / hinglish), merged into every ARB:
- `dsOnline`, `dsOffline`
- `dsJobsForYou` (plural)
- `dsBonusTile`, `dsFair`, `dsMoreOptions`
- `dsEmptyTitle`, `dsEmptyBody`, `dsCheckAgain`
- `dsSaved`, `dsSecMore`

## Shared widgets
- **`BigChip(compact:)`:** a 38 dp chip with a 48 dp transparent tap band.
- **`FeedFilterBar(compact:)`:** compact chips plus the right-edge fade.
- **`PrimaryButton(compact:)`:** 46 dp, tighter padding.
- **`BonusPill(compact:)`.**
- **New `widgets/design_widgets.dart`:** `HomeSummaryStrip`, `HomeBonusTile`, `HomeTodoTile`, `FeedEmptyState`.

## Tests
- **`feed_test.dart`:**
  - The home test now checks, in order: greeting bar, then Paisa mila, then the bonus + To do strip in one row above the chips. Tapping the bonus tile opens Earnings.
  - The card test checks that save / hide sit in the labelled ⋮ menu.
  - New tests:
    - card v3: fair range, trade line, "2 tasks" on the time line, and menu → save / hide
    - summary strip: one row, to-do hidden when empty, taps
    - empty feed
    - `feedFairRange` rules
  - The 320 dp / 1.5× overflow test now also covers the strip, a crowded v3 card (urgent + NEW + saved + 3 trades) and the empty state.
- **`wk5_test.dart`:** home expects `bonusTile` and `todoTile` in one row, below the payment card.
- **`imp2_test.dart` and `screens_test.dart`:** "Not interested" is reached through the card's ⋮ menu.
- **`screens_test.dart`:** a new design suite:
  - Screens: `ds_worker_home`, `ds_job_card_states` (NEW + 2 tasks, urgent + voice, quoted, saved without fair price, direct request), `ds_feed_empty`, `ds_worker_job_detail`, `ds_worker_bids`, `ds_worker_profile`, `ds_customer_home`, `ds_customer_bookings`.
  - Every screen runs in en and hi at 360×800 and 320×640, and at 1.3× at 360.
  - At 1.5×: the worker screens at 360 (en), and the home, card states and empty feed at 320 (en + hi).

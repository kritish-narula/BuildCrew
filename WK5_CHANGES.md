# wk5 — worker side: "Paisa mila?" first, rating after it, big green visit bonus

Branch `agent-wk5`. App only (no backend change: the worker `assignments` list already carries `balance` with
`state / due / customer_name / visit_bonus`, and `/worker/earnings` carries `visit_bonus`).

## What the worker sees
1. **"Paisa mila?" card** (`BalanceConfirmCard`, `lib/widgets/wk5_widgets.dart`)
   - Shown for every finished homeowner (single, v3) job whose advance is still held and whose balance is `due` (customer
     silent: "Work done. Did you get ₹900 from Priya?") or `marked` (customer said paid: "Priya says ₹900 is paid to you (UPI)").
     Rule: `awaitingBalanceConfirm(a)`. Customer-marked first.
   - Shown at the very top of the worker home, above the bonus banner, the active job and the to-do strip, and at the top of
     the job screen (`AssignmentScreen`). A "customer marked paid" notification opens that job screen, so it lands on the card.
   - Two big buttons right on the card: green **Paisa mila ✓** (56 dp) and red-outlined **Nahi mila** (48 dp). The worker does not need to open the job.
   - A job waiting for this answer is no longer listed as a "rate the customer" to-do, and its inline rating card is hidden.
   - The Jobs tab icon shows a red badge with the number of payments to confirm.
2. **Paisa mila → rate the customer → celebration** (`lib/features/worker/balance_flow.dart`)
   - `runPaisaMila`: `confirmBalance(paid: true)`, then the worker→customer rating sheet (the same 2 stars as before:
     clear about the work, paid on time, plus optional quick tags "Paid on time / Explained work well / Good behaviour",
     sent as the comment; Skip allowed). The sheet is skipped if he already rated the customer.
   - Then the success sheet (`BonusSuccessView`): static confetti icons, the bonus very large in green, and the advance line.
     If the customer has rated: "+₹16 Bonus added! You get it on 1 Jan". If not yet: "+ up to ₹20, final amount after the
     customer's rating". It always adds "₹300 advance is on its way to you".
   - **Nahi mila**: confirm dialog → `balance_unpaid` dispute (unchanged backend path). No rating, no celebration.
3. **Big green bonus** (`BonusHero`)
   - Worker home, right below the payment cards: full-width green gradient (BC.money → #0B5A2A) with white text and a gift
     icon. It shows:
     - the month's bonus at 44 sp (FittedBox), with "Bonus on 1 Jan";
     - "+ up to ₹X more waiting for ratings" and "+ up to ₹Y more after Paisa mila";
     - "3 jobs this month · ₹56 earned · 5★ = full ₹20";
     - the nudge "Work through BuildCrew: earn up to ₹20 bonus every job".
   - At ₹0 it shows "+₹20 bonus on every home job" and "Earn up to ₹20 bonus on every home job through BuildCrew".
   - A tap opens the Earnings tab. `BonusDetailsScreen` is the fallback when there is no shell.
   - The amount counts up once from ₹0 in about 0.9 s, the first time the card is shown in an app run. It is a single
     `TweenAnimationBuilder`: no repeat and no timers. `BonusHero.countUp = false` turns it off in tests.
   - Earnings tab: the same banner at the very top, above the balance card.
   - Feed cards for single jobs: a bright green pill "+ up to ₹20 bonus" (`BonusPill`; the amount is `visit_bonus_inr`,
     else the city default).
   - Job detail for single jobs: a green strip "Do this job on BuildCrew: bonus up to ₹20 at month end" (`BonusStrip`).
   - The home bonus is read from `/worker/earnings` at most once a minute (the home polls every 4 s). It is read again
     right after a Paisa mila, and when another account signs in.
4. **Demo seed**: Ramesh (w1) has job `jp` / assignment `ap` / payment `pp`:
   - Priya's mason job, ₹1,200, finished 3 h ago;
   - v3 scheme: ₹300 advance held, Priya marked the ₹900 balance paid by UPI 2 h ago;
   - pending visit bonus `vbp`, up to ₹20.

   The job was posted 4 days ago, so Priya's newest payment is still j3, and older payment/receipt screens and tests are
   unchanged. No seeded notification, so the existing unread-count tests stay true.

## Strings
New fragment `mobile/lib/l10n/fragments/wk5.json` (29 keys, en / hi / hinglish, short words), merged into the ARBs.

## Tests
- New `mobile/test/wk5_test.dart`:
  - `awaitingBalanceConfirm` rules;
  - the banner (big amount ≥ 36 sp, waiting lines, progress, nudge, tap) and its ₹0 state;
  - the count-up settles under `pumpAndSettle`;
  - no overflow at 320 dp and 1.5× text in en + hi;
  - the green feed pill and the success view (rated / unrated);
  - flows on the demo backend:
    - the home card sits above the bonus banner and the rating to-do, and the Jobs tab shows the badge;
    - Paisa mila from home → rating sheet (5★ / 4★ + tag) → "+ up to ₹20" and the ₹300 advance → the card and the badge go away, the balance is confirmed, the advance is released and the rating is saved;
    - already rated → no sheet, straight to "+₹16 Bonus added!" (Priya gave 4★);
    - Nahi mila → dispute open, advance held, no rating, no celebration;
    - the job screen shows the card at the top;
    - the earnings banner sits above the balance.
- `screens_test.dart`:
  - new `wk5_*` screens: worker home with the payment card and bonus banner, earnings bonus header, job screen with the card, job detail strip, feed bonus pill with the ₹0 banner, celebration;
  - these run in en + hi at 360×800 and 320×640, 1.3× in en + hi, and 1.5× in en at 360 and at 320;
  - i2 chip screens now scroll to the chips first (the home starts with the new cards).
- `imp2_test.dart`: the jobs-tab test scrolls to the chip row first. The accessibility checks are unchanged, and the new
  tappables are ≥ 48 dp and labelled (the bonus banner has a single semantics label with an onTap).

## Assumptions
- The home card covers `due` and `marked` only. After "Nahi mila" (`not_paid`) the job screen keeps the old prompt, and
  "Paisa mila" can still be pressed there (it runs the same rating + celebration flow).
- The "month's bonus" big number is `this_month_inr`, which counts only amounts already fixed by a rating. Unrated or
  unconfirmed jobs are shown as "up to" lines.
- The bonus pill shows on every non-team job, contractor-posted single jobs included (they use payment v3 too).

## Compile risks (no Flutter SDK here; brackets and l10n keys/placeholders were checked by script)
- `Badge` (Material 3) is used in `NavigationDestination` icons, and `NavigationDestination.tooltip` is used.
- `Semantics(onTap:, excludeSemantics: true)` wraps an `InkWell` on an `Ink` gradient.
- Test finders such as `find.descendant(... InkResponse).at(4)` for the star taps rely on `StarInput` using `InkResponse`.

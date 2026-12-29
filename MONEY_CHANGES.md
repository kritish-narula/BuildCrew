# Money v2 — what changed

Branch `agent-money`. Commits: `e153b35` backend, `f705afe` admin, `75e958b` app, plus this doc.
All amounts are stored and computed in integer paise; rounding is half-up (`(x*r+50)//100`).

## Rules

| Rule | Value / behaviour |
|---|---|
| Worker share | 100% of the agreed wage. No commission. |
| Platform fee | Per worker + per extra day, by city: Delhi NCR (Delhi, Gurgaon, Faridabad, Noida, Ghaziabad) ₹50/worker, everywhere else ₹30/worker, ₹5 per extra day everywhere. `base = per_worker + per_day*(days-1)`. |
| GST on fee | 18%, charged on top (fee is GST-exclusive), computed on the fee after the offer. |
| Govt GST on work | 18% of labour for trades flagged in `trade_settings` (seeded: plumber, carpenter). Waived if the worker has a valid GSTIN. Shown as a pass-through liability, not revenue. |
| Card charge | 2% of the subtotal when paying by card; UPI has no charge. No GST on it (assumption). |
| Urgent fee | Unchanged, still GST-inclusive. |
| Place of supply | Customer GSTIN state → site city's `state_code` → platform state 27. CGST/SGST split as `tax//2` + remainder. |
| City config | DB tables `city_configs` (fees, state code, wage floors per skill level) and `trade_settings`. Admin page "Fees & Cities" edits both. Cache refreshes every 30 s and right after an admin edit. Fair Wage Shield uses the city floors. |

## Launch offers (`domain/offers.py`)
- First booking: up to ₹50 off the fee. Second booking within 30 days: ₹25 off.
- Contractors: 7-day free trial on fees.
- Device guard: accounts on the same device share offer usage.
- Never stacked with a referral credit; whichever is larger applies.
- Offers are re-checked when the customer pays (`flows.reprice`). If the amount changes, a live Razorpay order is recreated.
- Customer Home banner (`GET /customer/offers`).

## Contractor cash wages + fee wallet (`domain/wallet.py`, `domain/cash.py`)
- Team jobs choose `wage_mode` = `digital` (escrow as before) or `cash` (contractor pays wages by hand).
- Cash: a prepaid fee wallet (top-up ₹100–₹50,000; mock credits instantly, live goes through Razorpay).
  - The hire fee (per-worker fee + GST) is debited when the worker is confirmed. It covers day 1.
  - The day fee (₹5 + GST) is debited at each later check-in, up to the planned days.
  - Debits are idempotent (unique per assignment/kind/day).
- A low balance blocks hires (`err.wallet_low`) and check-ins (`err.site_wallet_low` shown to the worker). Offline check-ins may push the wallet negative.
- Contractors can "Mark present" for any team assignment.
- Worker answers "Paisa mila" / "Nahi mila" per worked day.
  - "Nahi mila" opens a `cash_unpaid` dispute, notifies the contractor and lowers reputation (`unpaid_cash` risk).
  - 3 open complaints block new cash hires.
- Feed tags: "Cash payment", "Pays digitally ✓".

## Insurance (product side only)
`insurance_enabled`, `insurance_partner_live=false`, ₹2,00,000 cover, PMSBY ₹20 info. Worker sees an insured badge on job cards and an Insurance screen in Profile (insured days, how to claim). There is no partner integration yet.

## Trust labels
"Price locked" on accepted quotes; quotes sorted by best match (rating/reliability/distance) before price.

## Files
- Backend
  - `config.py`, `models.py`, `alembic/versions/0014_money_v2.py`
  - `domain/{pricing,fees,cities,offers,wallet,cash,flows,team,trust,billing,reputation,notify}.py`
  - routers: customer, worker, core, admin, views
  - `seed.py`, `tests/test_money.py` (+ updated existing tests)
- Admin
  - `src/pages/Money.tsx`, `demo_money.ts`, `api.ts`, `App.tsx`, `Disputes.tsx`, `Dashboard.tsx`
- App
  - new: `lib/core/money.dart`, `lib/core/demo_money.dart`, `lib/widgets/money_widgets.dart`, `lib/features/customer/fee_wallet.dart`, `lib/features/worker/insurance_screen.dart`, `lib/l10n/fragments/money.json`, `test/money_test.dart`
  - updated: payment, customer_job, team_job, customer_home, job_detail, assignment_screen, worker_shell, profile, demo_api, demo_feat2, bill_pdf, feat2_logic, error_text, api, flow/feat1/screens tests

## Assumptions
1. The hire fee covers day 1; the day fee applies from day 2 up to the planned days. Fees for unworked days are refunded on team settle.
2. Single (non-team) jobs count as 1 day.
3. There is no GST on the card charge, and the urgent fee stays GST-inclusive.
4. Place of supply is the site city's state when the customer has no GSTIN.
5. Cash hires get only the contractor trial; first/second-booking offers apply to digital payments.
6. Gurgaon/Faridabad floors use Haryana rates. Noida/Ghaziabad (UP) and Jalandhar (Punjab) floors are **placeholders** — please verify them.
7. Old payments were backfilled: labour = worker payout, base fee = platform fee − urgent fee; other new columns default to 0 and days to 1. Old bills render as GST-inclusive.

## Open questions
- CA to confirm which trades attract GST on labour (plumber, carpenter flagged now) and the GSTIN waiver.
- CA to confirm the GST treatment of the card charge and the urgent fee.
- Confirm the UP and Punjab wage floors before launch.
- Insurance partner (PMSBY/group policy): claims flow is information-only until a partner is live.

## Testing
- Backend: 200 passed (187 existing + 13 new in `test_money.py`), on a separate DB.
- Admin: `tsc` + `vite build` pass.
- App: no Flutter SDK here. Imports, l10n keys/placeholders and bracket balance were checked by script. Dart tests and screenshot overflow tests must run in CI.

---

# Payment v3 — "25% advance" (homeowner / single jobs)

Branch `agent-pay3`. Contractor team jobs are unchanged (v2 escrow or cash wages + fee wallet).
Money stays integer paise, computed only on the server (`domain/fees.py`), mirrored in `mobile/lib/core/money.dart` + DemoApi.

## Rules

| Rule | Value / behaviour |
|---|---|
| Pay now (Razorpay order) | advance (`advance_pct` = 25% of the worker's FULL price P, rounded half up to the rupee) + visiting fee (city config, default Rs 50) + platform fee (per worker + per extra day, after offer) + 18% GST on (visiting fee + platform fee) + Govt GST on work on the FULL P (flagged trades, waived with a worker GSTIN) + urgent fee − referral credit (capped at the advance) + card charge (2% of the pay-now amount) |
| Example | P = Rs 100, Jalandhar fee Rs 30: 25 + 50 + 30 + 14.40 = **Rs 119.40 now**, **Rs 75** directly to the worker later |
| Pay later | P − advance, paid by the customer DIRECTLY to the worker (UPI deep link `upi://pay?pa=…&pn=…&am=…&cu=INR&tn=BuildCrew <ref>` or cash); never through BuildCrew |
| Offers | only reduce the platform fee, never the visiting fee |
| Revenue | visiting fee + platform fee (ex-GST) − visit bonuses (earned + paid). `payments.platform_fee_paise` = platform fee after offer + visiting fee. Advances held are a liability |
| Rating | still asked, but no longer moves money for v3 payments (team escrow keeps the mandatory-rating gate). `/release` returns `err.balance_not_due` for v3 |
| Advance release | worker "Paisa mila" → released (existing release + same-day UPI payout path); customer marked "paid" and the worker silent 48 h (`balance_auto_release_hours`) → auto-released (lazy on read + `sweep_auto_confirm`) |
| Reminder | work done, customer has not marked paid after 24 h → one `balance_reminder` notification |
| "Nahi mila" | any time after completion → `balance_unpaid` dispute (both statements + UTR in the reason); advance stays held. Admin resolves with `worker_share_pct` 100 = release to worker, 0 = refund advance (+ its labour GST); other values 422. A later "Paisa mila" closes it |
| Blocking | ≥ 2 OPEN `balance_unpaid` disputes → `err.balance_unpaid_block` on posting a job. Worker answers count in the customer's pays-on-time score; open ones set risk `unpaid_cash` (same label in the app) |
| Cancel before arrival | full refund of everything (unchanged path) |
| Cancel after arrival (start code verified, worker not finished) | advance + labour GST refunded; BuildCrew keeps visiting + platform fee (+ GST) and card charge; escrow → `split`; job cancelled; a bill is still issued for the kept fees |
| Worker no-show / withdraws | full refund + strike (unchanged) |
| Work disputes | only the advance (+ proportional labour GST) can be refunded; fees always kept |
| Warranty | runs from completion for v3 payments |

## Visit bonus (owner rule)
- Of each visiting fee, `visit_bonus` (city config, default Rs 30, must be ≤ visiting fee) is earmarked for the worker. Customer bill unchanged.
- `visit_bonuses` row per hire: `pending` (created when the upfront payment is held) → `earned` (job completed AND balance confirmed — Paisa mila / 48 h auto / admin release — or customer cancelled after arrival) → `paid`.
- `forfeited` on: warranty re-fix raised, dispute decided against the worker (share < 100% or penalised; balance dispute refunded), worker no-show / withdrawal. Admin can restore (→ earned; paid in the next run). Pending rows of a hire cancelled before arrival are deleted (no visiting fee was kept).
- Monthly run: every earned row of an EARLIER IST month is paid as ONE credit per worker (added to earnings; sent to UPI as `Payout(source="bonus")` when he has a UPI ID + L1 KYC). Runs lazily from the sweep (so on/after the 1st) and from Admin → Fees & Cities → Visit bonuses → "Run monthly payout". Idempotent (status/payout guard).

## API
- Customer: `POST /customer/jobs/{id}/balance-paid {method: upi|cash, utr?}`; job detail: bids carry `split {now_inr, later_inr, advance_inr, price_inr, advance_pct}`, `advance_pct`, `visiting_fee_inr`; `assignment.balance` (customer view adds `worker_upi`, `worker_name`, `job_ref` — the worker's UPI only for his own hires); job list rows carry `balance`.
- Worker: `POST /worker/assignments/{id}/balance-confirm {paid, note?}`; `PATCH /worker/profile {upi_id}` (name@bank, reuses the payout VPA field); profile `upi_id`, `visit_bonus`; earnings `visit_bonus` (this month, pending, jobs, past payouts), `direct_received_inr`, `needs_upi_for_direct`, history rows `advance_inr/direct_inr/price_inr/balance_state`; job detail `advance_pct`, `visit_bonus_inr`, `has_upi`.
- Admin: city `visiting_fee_inr`, `visit_bonus_inr`; `GET /admin/visit-bonuses`, `POST /admin/visit-bonuses/run`, `POST /admin/visit-bonuses/{id}/restore`; KPIs `visiting_fees_inr`, `visit_bonus_cost_inr`, `advances_held_inr`, `direct_balances{state: {count, amount_inr}}`, `balance_disputes_open`, `visit_bonus{…}`; disputes rows carry `balance`.
- Payment view: `scheme`, `advance_inr`, `balance_inr`, `visiting_fee_inr`, `platform_fee_only_inr`, `advance_pct`, `advance_outcome`.
- Bill: v3 lines `advance` ("Advance held for <worker>", 25% of P), `labour_gst` (on full P), `platform_fee`, `offer`, `visiting_fee`, `fee_gst` ("GST 18% on fees"); `direct_payment {amount_paise, state, method, utr, note}` non-tax note outside the total.

## Files
- Backend: `alembic/versions/0015_payment_v3.py`, `config.py`, `models.py` (payments v3 columns, `CityConfig.visiting_fee_paise/visit_bonus_paise`, `VisitBonus`), `domain/{fees,balance(new),bonus(new),flows,billing,cities,pricing,reputation,trust,state,notify}.py`, routers `customer, worker, admin, views, core`, `seed.py`, i18n locales, `tests/test_payment_v3.py` (+ updated test_completion, test_flows, test_feat1, test_feat2, test_money, test_trust, test_sync_notify_pay).
- Admin: `api.ts`, `demo.ts`, `demo_money.ts`, `pages/{Money,Disputes,Dashboard}.tsx` (visiting fee + visit bonus columns, Visit bonuses tab with run/restore, balance dispute card with Release/Refund, v3 KPIs).
- App: new `lib/core/demo_pay3.dart`, `lib/widgets/pay3_widgets.dart`, `lib/features/worker/payments_screen.dart`, `lib/l10n/fragments/pay3.json`, `test/pay3_test.dart`; updated `money.dart`, `demo_api.dart`, `demo_money.dart`, `demo_feat2.dart` (bill), `api.dart`, `feat2_logic.dart` (bill check), `bill_pdf.dart`, `error_text.dart`, `money_widgets.dart` (fee lines), `job_progress.dart`, `payment.dart`, `customer_job.dart`, `post_job.dart`, `finding_worker.dart`, `feat1_widgets.dart`, worker `job_detail.dart`, `assignment_screen.dart`, `worker_shell.dart`, `profile.dart`, fragments `wk.json` (FAQ), `feat1.json`; tests flow/money/feat1/screens.
- Expected cost removed: `ExpectedCostCard` / `ExpectedRangeLine` and their strings deleted; the post-job review step shows "How you pay" instead; the finding-worker screen shows the same card. `/customer/price-estimate` + DemoPricing stay (min-wage floor, "Fair price" verdict).

## Assumptions
1. "Homeowner job" = every single (non-team) job, also when a contractor posts one; team jobs keep v2.
2. Advance rounded half up to the whole rupee (balance is then whole rupees); referral credit capped at the advance.
3. Cancel after arrival keeps the card charge; disputes split only the advance (+ proportional labour GST).
4. Only the customer can mark the balance paid after the job is completed (customer confirm or 48 h auto-confirm); the worker can say Paisa mila / Nahi mila only after completion.
5. If the advance was auto-released and the worker later says "Nahi mila", the dispute only records it (nothing is held).
6. Bonus "month" = IST month in which it was earned; a restored bonus is paid in the next run.
7. Old payments (before 0015) keep `scheme='full'` and their v2 rules. Demo seed data is legacy too; new demo hires use v3.

## Open questions
- CA: GST on the visiting fee (treated like the platform fee, SAC 998599) and whether the visit bonus needs TDS / a separate payout record for the worker.
- Should the visit bonus also apply to contractor team jobs (not built)?
- Should "Choose another worker" be allowed after arrival (now refused; the customer cancels and reposts)?

## Testing
- Backend: 211 passed (200 earlier + 11 new in `test_payment_v3.py`, existing tests updated to v3 amounts), migration 0015 up/down/up verified, seed reset OK.
- Admin: `tsc -b && vite build` pass.
- App: no Flutter SDK here. Imports, l10n keys + placeholder counts and bracket balance were checked by script over every changed Dart file. `test/pay3_test.dart` (math + DemoApi flows), updated flow/money/feat1 tests and 7 new screenshot entries (`p3_*`) must run in CI.

---

# v1.1.1 changes

Branch `agent-pay4`. Commits: `d95d223` backend, `f07343b` admin, `dd189c3` app, plus this doc. Migration `0016`.

## 1. Govt GST on work: 5%, not 18% (legal correction)
- For trades flagged `gst_on_labour` (plumber, carpenter), BuildCrew as the e-commerce operator pays GST under CGST s.9(5)
  ("house-keeping services such as plumbing, carpentering" supplied through an ECO by an unregistered person). The rate is
  **5%**: 2.5% CGST + 2.5% SGST within the state, or 5% IGST otherwise. It is still charged on the worker's FULL price.
- The rate is now set **per trade**: `trade_settings.labour_gst_bp` (default 500 = 5%; 0-2800 allowed). Admin → Fees & Cities →
  Trade GST has a "Rate %" field next to the on/off flag, marked "pending CA confirmation". If a job has several flagged trades,
  the highest rate applies. A worker with a valid GSTIN is still exempt.
- GST on BuildCrew's own fees (platform fee + visiting fee) stays **18%**.
- Each payment stores the rate it was charged at (`payments.labour_gst_bp`). Bills, PDFs, receipts and payment screens read that
  value, for example "Govt GST on work (5%)". The PDF splits labour GST as CGST 2.5% / SGST 2.5%. Before this, the PDF wrongly
  used the 9% fee half for labour GST.
- Migration 0016 sets every `trade_settings` row to 500 bp. Old payments keep the amounts they were charged. Their
  `labour_gst_bp` is backfilled to 1800, so old bills still say 18% and still add up.
- New API fields: payment view `labour_gst_pct`; `/meta/config` `labour_gst_pct`; `/meta/city-config` `trade_labour_gst_bp`
  and `labour_gst_bp`; bill `gst.labour_gst.rate_bp` (`rate_pct` is now the labour rate, e.g. 5) and labour_gst line
  `rate_bp`; `PUT /admin/trades/{trade}` takes `{gst_on_labour?, labour_gst_bp?}`; `GET /admin/trades` rows carry
  `labour_gst_bp` and `labour_gst_pct`.

## 2. Visiting fee Rs 20
- The default and every seeded city row are now Rs 20 (`visiting_fee_paise` = 2000, via the migration, `pricing.CITY_ROWS`,
  config and the demo). The customer pays Rs 20 + 18% GST.
- Example (non-flagged trade, city fee Rs 30): P = Rs 100 → 25 + 20 + 30 + 9 (18% of 50) = **Rs 84 now**, Rs 75 later.
  Flagged trade: + Rs 5 (5% of 100) = **Rs 89 now**.

## 3. Visit bonus by rating (max = the visiting fee, Rs 20)
- `visit_bonus` (city config, default Rs 20, still ≤ the visiting fee) is now the **maximum**. For each job the bonus is
  max × stars / 5, in paise, rounded half up: 5★ Rs 20, 4.5★ Rs 18, 4★ Rs 16, 3★ Rs 12. Stars = the customer's overall rating
  (the average of the 4 parameters, so values like 4.25 → Rs 17 can happen). The rest of the visiting fee stays with BuildCrew.
- New columns on `visit_bonuses`: `max_paise`, `stars`, `basis`. `basis` values:
  - `null`: waiting for the rating ("up to Rs 20"); `amount_paise` = max as an upper bound
  - `rating`: the customer's stars
  - `auto`: never rated
  - `cancel`: customer cancelled after the worker arrived (full max)
  - `legacy`: earned or paid before 0016 (flat amount kept)
- When the amount is fixed:
  - When the customer rates (`rate_worker`).
  - Otherwise, at the neutral auto-rating (`_auto_rate`), or lazily 48 h after completion (`bonus.finalize` / `finalize_due`
    in the sweep, the monthly run and the earnings view). This also covers v3 jobs whose advance was already released, where
    the escrow auto-rating never runs.
  - The auto-rating counts as `visit_bonus_auto_stars` (config, default **5★**; see open questions).
  - A real rating given later, while the bonus is still unpaid, replaces an auto amount.
- Customer cancels after arrival: the full max (`basis=cancel`).
- Earn conditions (job completed + balance confirmed), forfeits (re-fix, dispute lost, no-show, worker cancelled), admin
  restore and the monthly run on the 1st (IST) are unchanged. The run is still idempotent, and it now pays only rows whose
  amount is final (`basis` not null).
- Worker app:
  - The earnings bonus card shows each job's line: "4★ → ₹16 of ₹20", "Not rated → ₹20 of ₹20", "You came, customer
    cancelled → full ₹20" or "Waiting for rating · up to ₹20".
  - It also shows "Up to ₹X waiting for customer ratings", the month total and "Get 5★ to earn the full ₹20 visit bonus".
    The (i) tip explains the rule.
  - Job detail says "+ up to ₹20 visit bonus (depends on your rating)". The assignment screen switches to
    "Visit bonus: 4★ → ₹16 of ₹20" once rated.
  - Hindi and Hinglish included.
- Admin: the Visit bonuses tab has a Rating column (stars / auto / cancelled after arrival / pending rating / flat). The amount
  shows as "₹16 of ₹20", or "up to ₹20" before the rating. The summary adds `awaiting_rating_count`.
- Revenue KPI = platform fees + visiting fees − bonuses (earned + paid), ex-GST. An unrated earned bonus is counted at its
  max until it is rated (conservative).
- API: bonus rows (worker earnings, admin, the balance view's `visit_bonus`) add `max_inr`, `stars`, `basis` and `rated`.
  Worker `visit_bonus` adds `awaiting_rating_jobs`, `awaiting_rating_up_to_inr`, `max_per_job_inr` and `rating_based`.
  Worker job detail adds `visit_bonus_rating_based` (`visit_bonus_inr` is the max).

## 4. Copy
- FAQ (customer C1/C8: Rs 20 visiting fee, 5% Govt GST for plumbing and carpentry; worker W1: bonus up to Rs 20 by rating).
- Payment / fee notes, bill notes (server + demo), PDF labels and release notes (`mobile/release_notes.json`) updated.
- App version is now 1.1.1+1.

## Assumptions
1. "Use whatever value the system already auto-fills": the existing auto-rating is a neutral row with `overall = 0.0`,
   excluded from averages. A 0★ bonus would contradict "neutral", so an auto-rated job counts as `visit_bonus_auto_stars` =
   5★ (full Rs 20). This is one config value; set it to e.g. 3.0 if the owner prefers.
2. Several flagged trades on one job: the highest rate applies. Team jobs use the same per-trade rate (it is a legal rate, not
   a v3 rule).
3. A rating may come before the balance is confirmed. It fixes the amount; the bonus is earned only when the balance is confirmed.
4. Pending (not yet earned) bonus rows created before 0016 keep their old amount (Rs 30) as their max.

## Open questions
- CA to confirm the 5% labour rate and the exact trade list (still "pending CA confirmation" in admin), and GST on the visiting fee.
- Auto-rated jobs: full bonus (current default) or a lower neutral value?
- Should a customer's later 1★ rating still lower an auto-fixed bonus before payout? (Currently yes, while unpaid.)

## Testing
- Backend: **219 passed**: 211 existing (updated to the new amounts) + 8 new in `tests/test_v111.py`. Migration 0016
  up/down/up was verified, and seed reset is OK. In one of four full runs, `test_trust.py::test_customer_sees_a_4_digit_code…`
  failed once. It is a random 4-digit code that can collide with another number in `str(...)`; it was not reproduced and is
  not related to this change.
- Admin: `tsc -b && vite build` pass.
- App: no Flutter SDK here. Imports, l10n keys and placeholder counts, and bracket balance were checked by script.
  - New Dart tests: `pay3_test.dart` group "v1.1.1" (5% split, labels, bonus math, 5★/3★/4.5★, auto after 48 h, later rating
    replaces auto, re-fix forfeit, cancel-after-arrival full) and "v1.1.1 widgets" (bonus card text, split banner, "Govt GST on
    work (5%)").
  - Updated: money/flow/feat1 tests.
  - Screenshots: new `p3_payment_plumber_gst5`; updated `p3_payment_homeowner` (₹84), `p3_worker_visit_bonus` and
    `p3_worker_upi` (stars / auto / cancel / pending rows), `p3_worker_balance` (rated banner), and `m_receipt_labour_gst` (labour GST at 5%).
  - All of these must run in CI.

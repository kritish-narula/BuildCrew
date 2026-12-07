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

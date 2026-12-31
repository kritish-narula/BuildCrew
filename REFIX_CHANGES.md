# v1.2.3 — shorter re-fix guarantee + scheduled re-fix visits

Branch `agent-refix`. Backend is authoritative; the on-device demo (`mobile/lib/core/demo_refix.dart`) mirrors it.

## 1. Re-fix guarantee: shorter, per trade, admin-editable, frozen per hire

| Trade | Before | Now (default) |
|---|---|---|
| Plumber | 30 | **7** |
| Electrician | 30 | **7** |
| Mason | 15 | **7** |
| Carpenter | 15 | **3** |
| Painter | 7 | **3** |
| Helper | 0 | 0 |

A job with more than one trade gets the longest guarantee of the trades the worker does (same rule as before).

- **Stored per trade** in `trade_settings.warranty_days` (the table that already holds the labour GST flag and rate).
  Migration `0017` adds the column and sets the defaults above. It is loaded into `trust.WARRANTY_DAYS` by
  `domain/cities.refresh`, the same way the GST flags are loaded.
- **Admin**: Fees & Cities → **Trade settings** tab (renamed from "Trade GST") has a new *Re-fix guarantee (days)* column
  (0–90). `PUT /admin/trades/{trade}` takes `warranty_days`. `GET /admin/trades` returns `warranty_days` and
  `warranty_default_days`. `GET /meta/city-config` returns `trade_warranty_days` and `warranty_max_days` (for "up to 7-day" text).
- **Frozen on each hire**: `assignments.warranty_days` is set when the quote is accepted (`flows.accept_bid` and
  `team.accept_team_bid`, via `trust.freeze_warranty`). The warranty card, receipt and refix checks use the frozen
  value; `NULL` (rows never frozen, e.g. seed data) falls back to the current trade setting. Quote cards show the current setting.
- **Old jobs keep their guarantee**: migration 0017 freezes **every existing hire** with the **old** days (30/30/15/15/7/0, max
  over the trades he did). A plumber job sold last week keeps its 30 days. Re-fix visits still open from the old instant
  flow are set to `scheduled` for "now", so nothing that was already moving breaks.
- **Copy**: every number comes from data ("{days}-day re-fix guarantee", receipts, quote cards). Generic copy says
  "up to 7 days, by trade" (worker FAQ, customer FAQ, refund policy). DEMO_SCRIPT and code comments updated.
- Demo: `warrantyByTrade` = the new defaults. The demo has no editable trade-settings mirror, so it uses the static map;
  each demo hire freezes `warranty_days` too.

## 2. Re-fix is scheduled, never instant (owner bug)

Before: after "Problem came back" the next screen already showed the worker moving (the demo started his journey at once,
and the backend let him set off immediately). Now:

```
requested ──worker "Choose a time"──▶ proposed ──customer "Confirm"──▶ scheduled ──(2 h before the slot)──▶ journey /
    │   ▲                               │                                │           start code / done / confirm (free)
    │   └──customer "Ask for another time" (max 3 proposals)             └─worker "Reschedule" (once) ─▶ proposed
    ├─ worker "Can't do it" (busy / unwell / too far / other) ─▶ worker_declined ─┐
    ├─ no answer in 24 h (reminder at 12 h) ──────────────────────────────────────┼─▶ support escalation
    ├─ 4th "another time" / proposal not confirmed and window over ───────────────┤   (admin: reassign / close)
    └─ not started by slot end + 60 min → customer "Report not arrived" + strike ─┘
any open state ──customer "Cancel re-fix" (before the worker sets off)──▶ cancelled
```

- **Window**: a visit can be put from now until **3 IST dates after the request** (`refix_schedule_days`), never in the
  past. Slots: Morning 8–11, Afternoon 12–3, Evening 4–7 (a slot can be picked until it ends; a running slot starts at the
  next half hour), or an exact time 6 AM–9 PM on the half hour (lasts 1 h). Same rules as job posting (`TimeChoice`).
- **Warranty is checked at REQUEST time**; the visit itself may fall after the guarantee ends, inside the 3-day window.
- Existing limits kept: one open re-fix per job (also while only requested), max two per job, only the job owner can
  request, only after the money is released / the job is done, only the assigned worker can propose / decline.
- **Start gate**: journey, check-in and "start work" on a re-fix need state `scheduled` and now ≥ slot start − 2 h
  (`refix_start_early_hours`), errors `err.refix_not_scheduled` / `err.refix_too_early`. The customer's start code is shown
  only once a time is agreed.
- **Customer**: job screen card per phase: *Request sent to Ramesh. He will suggest a time* (with "He has up to 24 hours to
  reply"), *Ramesh suggested a time* → **Confirm this time** / **Ask for another time** (optional preferred day + slot),
  *Re-fix scheduled: Tomorrow, Morning 8–11 with Ramesh* + reminder text ("Please be at home… we will remind you on the
  day"), *We're arranging this for you* (support). **Cancel re-fix** on every card until he sets off. "Change worker" is not
  offered on a re-fix. Booking card / progress header say the same in one line. Demo-only: *Demo: jump to the re-fix time*.
- **Worker**: a card at the **top of his home**: *Re-fix request from Priya — Problem: …* with **Choose a time** / **Can't do
  it** and "Please reply within N hours" (read-aloud button). Then: *Waiting for Priya to confirm*, *Re-fix: Tomorrow,
  Morning 8–11* (+ "You can start the journey from …", **Change time (once)**, **Can't do it**), *Time to go* (journey button).
  "Withdraw" on a re-fix = "Can't do it (other)". Choose-time sheet: day chips inside the window (days with no time left
  hidden), the shared slot chips (past slots of today hidden) or an exact time, the customer's wish pre-selected.
- **Notifications** (both sides, en/hi/hinglish): `refix_requested` (now "choose a time"), `refix_time_proposed`,
  `refix_confirmed`, `refix_another_time`, `refix_reminder` (12 h), `refix_today` (~3 h before the slot, both),
  `refix_cancelled`, `refix_escalated` ("We're arranging this for you"), `refix_reassigned`.
- **Support / admin**: an escalation is a `Dispute` of kind `refix` (the job is NOT frozen as disputed). Admin → Disputes
  lists it with a "re-fix: <why>" chip; the drawer has a **Re-fix escalation** card: why (declined + reason / no answer /
  no time agreed / no-show / window over), the problem, proposals used, **Reassign** to another worker of the trade
  (candidates sorted by distance, with their re-fix declines; creates a new re-fix assignment on the same job in
  `requested`, the old one is released as `reassigned`, the limit count stays 1) or **Mark resolved** (closes the visit)
  with a note and an optional **refund note** (a re-fix is free; any goodwill refund is arranged by support and recorded).
  Re-fix escalations never count as the customer's disputes on his reliability card.
- **Worker record**: `worker_profiles.refix_declines` +1 for "Can't do it" and for a 24 h silence; a no-show is a strike.
- **Demo simulation**: the instant `_beginJourney` on a re-fix request is gone. A *sample* worker (never an account that has
  signed in on this phone — `device_logins` guard) proposes *Tomorrow, Morning 8–11* ~20 s after a request (after a
  counter-request: the customer's wish, else the day after, evening). Nothing ever starts a re-fix journey by itself.

### API

| Method | Path | Body |
|---|---|---|
| Customer | `POST /customer/jobs/{job_id}/refix` (unchanged, now returns `refix_state`) | `{reason, photos}` |
| Customer | `POST /customer/jobs/{refix_job_id}/refix/confirm` | – |
| Customer | `POST /customer/jobs/{refix_job_id}/refix/another-time` | `{day?, slot?}` |
| Customer | `POST /customer/jobs/{refix_job_id}/cancel` (existing; re-fix → `cancelled`) | – |
| Customer | `POST /customer/jobs/{refix_job_id}/no-show` (existing; re-fix → strike + escalation) | – |
| Worker | `POST /worker/assignments/{id}/refix/propose` | `{day, slot, time?}` |
| Worker | `POST /worker/assignments/{id}/refix/reschedule` | `{day, slot, time?}` |
| Worker | `POST /worker/assignments/{id}/refix/decline` | `{reason: busy\|unwell\|too_far\|other, note?}` |
| Admin | `GET /admin/disputes/{id}/refix-candidates` | – |
| Admin | `POST /admin/disputes/{id}/refix-reassign` | `{worker_id, note?}` |
| Admin | `POST /admin/disputes/{id}/refix-close` | `{note, refund_note?}` |

Assignment views carry `refix: {parent_job_id, reason, state, phase, requested_at, respond_by, window_until, slot,
slot_start, slot_end, rounds, rounds_max, reschedules_left, pref, decline_reason, escalation, start_from, can_start,
can_cancel, can_reschedule, response_hours, schedule_days, start_early_hours}`. `phase` is one of `waiting_worker |
waiting_customer | scheduled | on_the_way | working | done | support | cancelled`. Customer job rows add `refix_phase`,
`refix_slot_start`, `refix_slot`.

Settings (`config.py`): `refix_schedule_days=3`, `refix_response_hours=24`, `refix_reminder_hours=12`,
`refix_max_rounds=3`, `refix_max_reschedules=1`, `refix_start_early_hours=2`, `refix_noshow_grace_min=60`.

Time rules run lazily (job/assignment reads via `maybe_auto_confirm`) and in `sweep_auto_confirm` (`refix.sweep`), like
the 48 h auto-confirm.

## Files

- Backend: `alembic/versions/0017_refix_schedule_warranty_days.py`, `app/domain/refix.py` (new), `trust.py`, `flows.py`,
  `team.py`, `cities.py`, `reputation.py`, `notify.py`, `config.py`, `models.py`, routers `customer.py` / `worker.py` /
  `admin.py` / `views.py`, i18n (en/hi/en_IN text; other locales: English errors, notifications fall back to English),
  `tests/test_refix.py` (new), `tests/test_trust.py` (updated).
- Admin: `pages/Money.tsx` (Trade settings), `pages/Disputes.tsx` (Re-fix escalation card), `api.ts`, `demo_money.ts`, `demo_v2.ts`.
- Mobile: `core/demo_refix.dart` (new), `core/demo_api.dart`, `core/api.dart`, `core/error_text.dart`,
  `widgets/refix_widgets.dart` (new), `features/worker/refix_flow.dart` (new), `assignment_screen.dart`, `worker_shell.dart`,
  `features/customer/customer_job.dart`, `customer_home.dart`, `widgets/job_progress.dart`, `features/common/notifications.dart`,
  `completion_ui.dart` (timeline labels), `l10n/fragments/refix.json` (new) + ideas/wk/plat copy, `test/refix_test.dart`
  (new), `test/flow_test.dart`, `test/screens_test.dart`.

## Tests

- Backend: 234 passed (219 before + 15 in `test_refix.py`): defaults per trade, admin edit (new hires get it, old hires
  keep theirs), frozen 30-day hires from before 0017, the full state machine, journey only near the slot, running-slot
  rules, counter-proposals up to 3 then escalation, reschedule once, cancel frees the slot, no change-worker on a re-fix,
  decline → escalation → admin candidates / reassign (trade checked), 12 h reminder / 24 h escalation / admin close with
  refund note, lapsed proposal, no-show → strike + escalation, limits (one open while requested, owner only, warranty at
  request time), worker withdraw = decline.
- Dart (CI): `flow_test.dart` — the existing warranty test now schedules each visit; 5 new demo tests (happy path, decline
  + 24 h silence, rounds / reschedule / cancel, no-show, the sample worker's auto-proposal and no auto-journey).
  `refix_test.dart` — day list / window / past slots, choose-time sheet (window limit, only open slots today, returns the
  pick, starts on the customer's wish), can't-do sheet, customer confirm / request-sent / scheduled cards, worker home card.
- Screenshots (`screens_test.dart`, en + hi, 360 + 320, 1.3×; worker screens also 1.5× at 320): `rf_customer_request_sent`,
  `rf_worker_home_request`, `rf_worker_choose_time`, `rf_worker_cant_do`, `rf_customer_confirm_time`,
  `rf_customer_scheduled`, `rf_worker_scheduled`, `rf_worker_home_scheduled`, `rf_cards` (every card state).
- Admin: `npx tsc -b && npx vite build` pass.

## Assumptions / decisions

- "3 days after the request" = up to the IST **date** request + 3 (a request on Monday 10 PM can be scheduled until Thursday evening).
- A reschedule must stay inside the same window.
- "Cancel before the worker starts" = before he sets off (journey started). After that the re-fix runs as a normal visit
  (report a problem if needed).
- A proposal the customer never confirms lapses at its slot start and goes back to the worker (new 24 h); if proposals are
  used up or the window is over, support takes it.
- "Can't do it" is also allowed after a time was agreed (before he sets off); a 24 h silence also counts as a re-fix decline.
- The worker's re-fix count (`refix_count`) still rises on the request (quality metric); a reassigned worker does not get one.
- "Add to calendar" is implemented as reminder text + a "Re-fix today" notification for both sides ~3 h before the slot
  (no device calendar integration).
- Admin "refund" for a re-fix is a recorded note: a re-fix has no escrow; any refund from the original job is arranged by support.

## Open questions

- Should support be able to send an escalated re-fix back to the **same** worker (e.g. after a phone call)? Today it is
  reassign to someone else or close.
- Should a customer who keeps asking for another time (3 rounds) be flagged, like the worker's declines?
- Admin-editable `refix_schedule_days` / response hours per city? They are settings, not DB rows, today.

## Compile risks (no Flutter SDK here; CI compiles)

- New Dart: records / patterns (`RefixPick` named record, `final (s, e) = …`, `for (final (uid, other) in …)`), a static
  const in the `_DemoRefix` extension, extension methods called with implicit `this` from `DemoApi` (same pattern as the
  other demo parts). Checked by hand: every `l.rf*` / `l.tlRf*` key exists in the merged ARB with matching placeholders.
- `customer_job.dart` uses `a!['worker']` where `a` may already be promoted → at most an "unnecessary non-null assertion"
  warning (warnings are not fatal in CI).

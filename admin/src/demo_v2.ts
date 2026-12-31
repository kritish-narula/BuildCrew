// Demo data + handlers for the v2 admin views (dispute evidence, team sites, urgent jobs, re-fixes, payouts, webhooks, support).
// Mirrors backend/app/routers/admin.py response shapes. Mutations live in memory. All images are inline SVG placeholders.
/* eslint-disable @typescript-eslint/no-explicit-any */
type J = Record<string, any>;
type Ctx = { db: J; ph: (s: string) => string; ago: (h: number) => string; wsum: (id: string) => J; item: (...a: any[]) => J; job: (...a: any[]) => J; bid: (...a: any[]) => J; pay: (...a: any[]) => J; syncPay: (j: J) => void };

const PHONE: Record<string, string> = { c1: "9100000001", c2: "9100000002", c3: "9100000003" };
const LEVEL = ["helper", "semi_skilled", "skilled", "master"];

export function setupV2({ db, ph, ago, wsum, item, job, bid, pay }: Ctx) {
  const evt = (kind: string, by: string, at: string, x: J = {}) => ({ kind, by, at, reasons: [], note: null, photos: [], ...x });
  const W = (id: string) => db.workers.find((w: J) => w.id === id);
  const addPay = (j: J, wid: string, price: number, state: string, extra: J = {}) => {
    j.payment = { ...pay(`p${j.id}`, price, state), method: "upi", paid_at: ago(60), razorpay_payment_id: `pay_mock_${j.id}`, refund_ref: null, transfer_ref: `trf_mock_${j.id}`, ...extra };
    return j.payment;
  };
  const mkAsg = (j: J, wid: string, price: number, state: string, x: J = {}) => {
    const p = addPay(j, wid, price, state, x.pay ?? {});
    j.assignment = { id: `a${j.id}`, worker: wsum(wid), price_inr: price, payment: p, ratings: {}, attendance: [], started_at: null, completed_at: null,
      before_photos: j.work_items.flatMap((w: J) => w.photos), proof_photos: [], worker_done_note: null, timeline: [], rework_count: 0, kind: "job", ...x.asg };
    db.payments.push({ ...p, job_id: j.id, locality: j.locality, worker: wsum(wid).name, customer: j.customer, job_status: j.status, kind: "job" });
    return j.assignment;
  };
  const decorate = (j: J): J => Object.assign(j, { kind: "single", urgent: false, urgent_fee_inr: null, scheduled_for: null, time_slot: null, direct: null, hires: [], events: [], hires_ended: 0,
    refix_of_job_id: null, refix_parent_job_id: null, refix_jobs: [], team_roster: null, team: null, customer_phone: PHONE[j.customer_id] }, j);
  db.jobs.forEach((j: J) => decorate(j));
  const find = (id: string) => db.jobs.find((j: J) => j.id === id);

  // ---- richer d1 (job j6): evidence on both sides
  const j6 = find("j6");
  Object.assign(j6.assignment, {
    before_photos: [ph("j6-before-1"), ph("j6-before-2"), ph("j6-before-3")], proof_photos: [ph("j6-after-1"), ph("j6-after-2")],
    worker_done_note: "Pipeline replaced in the whole flat, leakage test done, no pressure drop for 30 min.",
    rework_count: 1,
    ratings: { customer_to_worker: { is_auto: false, overall: 2.5, quality: 2, timeliness: 3, behaviour: 3, value_for_money: 2, comment: "Master bathroom leaks again" },
      worker_to_customer: { is_auto: false, overall: 4.5, clarity: 4, timely_payment: 5, comment: "Customer was clear, paid on time" } },
    timeline: [
      evt("worker_done", "worker", ago(98), { note: "Work finished, leakage test OK", photos: [ph("j6-after-1"), ph("j6-after-2")] }),
      evt("rework_requested", "customer", ago(95), { reasons: ["incomplete", "not_clean"], note: "Master bathroom wall is still damp and there is debris left.", photos: [ph("j6-sendback-1"), ph("j6-sendback-2")] }),
      evt("worker_done", "worker", ago(72), { note: "Fixed the joint, cleaned up", photos: [ph("j6-after-2")] }),
      evt("disputed", "customer", ago(48), { note: "Leak returned in master bathroom 2 days after completion; worker not answering calls." }),
    ],
  });
  j6.hires = [{ assignment_id: "aj6", worker: "Imran Shaikh", worker_id: "w3", kind: "job", started_at: ago(240), released_at: null, release_reason: null }];
  j6.events = j6.assignment.timeline.map((e: J) => ({ ...e, worker: "Imran Shaikh" }));
  j6.scheduled_for = ago(244); j6.time_slot = "morning";
  db.disputes[0].chat.push({ from: "worker", body: "Sir network problem tha, kal pakka aaunga.", at: ago(25) });
  db.disputes[0].escrow_state = "held";

  // ---- resolved dispute d2 (job j12, split) and a second open one, d3 (job j13, electrician, newer + bigger)
  const j12 = decorate(db.jobs.find((j: J) => j.id === "j12") ?? job("j12", "c3", "Wakad", "completed", 240, [item("j12w1", 1, "mason", "Terrace waterproofing, 400 sq ft.")], [bid("b12", "w1", 4800, "accepted", 236)]));
  if (!db.jobs.includes(j12)) db.jobs.push(j12);
  mkAsg(j12, "w1", 4800, "split", { pay: { refund_inr: 1580, worker_payout_inr: 3120, released_at: ago(120), refund_ref: "rfnd_mock_d2" }, asg: { started_at: ago(230), completed_at: ago(200),
    proof_photos: [ph("j12-after")], timeline: [evt("worker_done", "worker", ago(200), { photos: [ph("j12-after")] }), evt("disputed", "customer", ago(190), { note: "Water seeping through terrace" }), evt("dispute_resolved", "admin", ago(120), { note: "worker_share=65%" })] } });
  const j13 = decorate(job("j13", "c1", "Indiranagar", "disputed", 120, [item("j13w1", 1, "electrician", "Full flat rewiring, 3BHK.", true, undefined, 31)], [bid("b13", "w5", 6200, "accepted", 110)]));
  db.jobs.push(j13);
  mkAsg(j13, "w5", 6200, "held", { pay: { urgent_fee_inr: 150, referral_discount_inr: 50 }, asg: { started_at: ago(100), completed_at: ago(30), proof_photos: [ph("j13-after-1")], worker_done_note: "All points wired, MCB panel replaced.",
    timeline: [evt("worker_done", "worker", ago(30), { note: "All points wired", photos: [ph("j13-after-1")] }), evt("disputed", "customer", ago(5), { note: "Sparks from the bedroom socket, unsafe." })] } });
  j13.status = "disputed";
  db.disputes.push(
    { id: "d2", status: "resolved", reason: "Water seeping through terrace after rain.", created_at: ago(190), resolved_at: ago(120), raised_by: "Neha Kulkarni", job_id: "j12", locality: "Wakad", worker: "Ramesh Pawar",
      customer: "Neha Kulkarni", amount_inr: 4830, escrow_state: "split", resolution: "worker_share=65%; penalise=false; Photos show partial seepage at the corner joint.", chat: [{ from: "customer", body: "Barish mein paani aa raha hai.", at: ago(192) }] },
    { id: "d3", status: "open", reason: "Sparks from the bedroom socket, feels unsafe. Worker says it is the old MCB.", created_at: ago(5), raised_by: "Priya Sharma", job_id: "j13", locality: "Indiranagar", worker: "Venkat Rao",
      customer: "Priya Sharma", amount_inr: 6230, escrow_state: "held", resolution: null, chat: [] });
  db.disputes[0].job_id = "j6";

  // ---- job j3: an earlier hire withdrew; j8: a no-show
  const j3 = find("j3"); j3.hires = [{ assignment_id: "aj3old", worker: "Gopal Das", worker_id: "w4", kind: "job", started_at: null, released_at: ago(71), release_reason: "worker_withdrew" },
    { assignment_id: "aj3", worker: "Harpreet Singh", worker_id: "w7", kind: "job", started_at: null, released_at: null, release_reason: null }]; j3.hires_ended = 1;
  const j8 = find("j8"); j8.hires = [{ assignment_id: "aj8old", worker: "Sunil Yadav", worker_id: "w2", kind: "job", started_at: null, released_at: ago(6), release_reason: "no_show" }]; j8.hires_ended = 1;
  j8.events = [evt("released", "customer", ago(6), { reasons: ["no_show"] })].map((e) => ({ ...e, worker: "Sunil Yadav" }));
  find("j4").scheduled_for = ago(150); find("j4").time_slot = "morning";

  // ---- urgent jobs
  const j10 = decorate(job("j10", "c2", "Hadapsar", "open", 0.3, [item("j10w1", 1, "plumber", "Water pipe burst in the kitchen, water everywhere. Need someone within the hour.", true, undefined, 14)]));
  Object.assign(j10, { urgent: true, urgent_fee_inr: 150, scheduled_for: ago(-0.5), time_slot: "exact" });
  const j11 = decorate(job("j11", "c3", "Koramangala", "bidding", 1.5, [item("j11w1", 1, "electrician", "Power trips every 5 minutes, MCB hot. Urgent.")], [bid("b11", "w6", 900, "pending", 1)]));
  Object.assign(j11, { urgent: true, urgent_fee_inr: 150, scheduled_for: ago(-1), time_slot: "exact" });
  db.jobs.push(j10, j11);

  // ---- warranty re-fix: j15 (completed, released) -> j16 (free re-fix visit)
  const j15 = decorate(job("j15", "c1", "Kothrud", "completed", 120, [item("j15w1", 1, "plumber", "Kitchen sink tap leaking and the waste pipe drips.")], [bid("b15", "w3", 1300, "accepted", 118)]));
  mkAsg(j15, "w3", 1300, "released", { pay: { released_at: ago(70) }, asg: { started_at: ago(100), completed_at: ago(72) } });
  const j16 = decorate(job("j16", "c1", "Kothrud", "assigned", 6, [item("j16w1", 1, "plumber", "Warranty re-fix: The tap is leaking again")]));
  j16.assignment = { id: "aj16", worker: wsum("w3"), price_inr: 0, payment: null, ratings: {}, attendance: [], kind: "refix", timeline: [], before_photos: [], proof_photos: [] };
  j16.refix_parent_job_id = "j15"; j16.refix_of_job_id = "j15"; j16.refix_reason = "The tap is leaking again";
  j16.hires = [{ assignment_id: "aj16", worker: "Imran Shaikh", worker_id: "w3", kind: "refix", started_at: null, released_at: null, release_reason: null, refix_reason: "The tap is leaking again" }];
  j15.hires = [{ assignment_id: "aj15", worker: "Imran Shaikh", worker_id: "w3", kind: "job", started_at: ago(100), released_at: null, release_reason: null }];
  j15.refix_jobs = [{ job_id: "j16", reason: "The tap is leaking again", worker: "Imran Shaikh" }];
  W("w3").refix_count = 2;
  // the re-fix was requested 30 h ago and Imran never chose a time: support has it (scheduled re-fix, no answer in 24 h)
  Object.assign(j16.assignment, { refix: { state: "escalated", phase: "support", escalation: "no_response" } });
  db.disputes.push({ id: "d4", status: "open", reason: "Re-fix escalation (no_response) - problem: The tap is leaking again", created_at: ago(6), raised_by: "Priya Sharma", job_id: "j16",
    locality: "Kothrud", worker: "Imran Shaikh", customer: "Priya Sharma", amount_inr: 0, escrow_state: null, resolution: null, chat: [], dispute_kind: "refix",
    refix: { state: "escalated", escalation: "no_response", decline_reason: null, problem: "The tap is leaking again", requested_at: ago(30), rounds: 0, released: false, trades: ["plumber"] } });
  // ---- hire again (direct request)
  const j17 = decorate(job("j17", "c1", "Kothrud", "open", 0.3, [item("j17w1", 1, "mason", "Balcony wall plaster is cracking, ~80 sq ft. Same as last time.")]));
  j17.direct = "pending"; j17.direct_request = { state: "pending", until: ago(-1.6), quoted: false, worker: wsum("w1") };
  db.jobs.push(j15, j16, j17);

  // ---- TEAM SITE j9 (Hadapsar, contractor Anil): mason 3 (2 hired), helper 2 (2 hired), plumber 1 (not yet)
  const j9 = decorate(job("j9", "c2", "Hadapsar", "in_progress", 96, [item("j9w1", 1, "mason", "Boundary wall + plaster, Plot 14."), item("j9w2", 2, "helper", "Material shifting and curing."), item("j9w3", 3, "plumber", "Drainage line for the site toilet.")],
    [bid("b9a", "w1", 950, "accepted", 90), bid("b9b", "w2", 1000, "accepted", 90), bid("b9c", "w4", 800, "accepted", 88), bid("b9d", "w10", 800, "accepted", 88), bid("b9e", "w3", 1100, "pending", 4)]));
  j9.kind = "team"; j9.scheduled_for = ago(72); j9.time_slot = "morning";
  j9.work_items[0] = { ...j9.work_items[0], headcount: 3, days: 4, daily_wage_inr: 950 }; j9.work_items[1] = { ...j9.work_items[1], headcount: 2, days: 4, daily_wage_inr: 800 }; j9.work_items[2] = { ...j9.work_items[2], headcount: 1, days: 2, daily_wage_inr: 1100 };
  const day = (d: number, ok = true, off = false) => ({ day: ago(24 * d).slice(0, 10), in: ago(24 * d + 8), out: ago(24 * d), offline: off, geofence_ok: ok, code_status: "verified", selfie: ph(`att-j9-${d}`) });
  const mk = (id: string, wid: string, trade: string, wage: number, att: J[], planned: number, state: string | null, extra: J = {}) => ({
    assignment_id: id, worker: wsum(wid), trade, daily_wage_inr: wage, days_planned: planned, days_worked: att.filter((a) => a.code_status !== "failed").length, present_today: att.some((a) => a.day === ago(0).slice(0, 10)),
    amount_due_inr: wage * att.length, total_inr: wage * planned, payment: state ? { id: `tp${id}`, amount_inr: wage * planned + 30, platform_fee_inr: 30, worker_payout_inr: wage * planned, refund_inr: 0, escrow_state: state, released_at: state === "released" ? ago(10) : null, ref: `order_mock_${id}` } : null,
    settled: state === "released", rated: state === "released", attendance: att, settlement_inr: state === "released" ? wage * planned : null, ...extra });
  const roster = [mk("t1", "w1", "mason", 950, [day(3), day(2), day(1), day(0)], 4, "held"), mk("t2", "w2", "mason", 1000, [day(3), day(2, false), day(1, true, true)], 4, "held"),
    mk("t3", "w4", "helper", 800, [day(3), day(2), day(1), day(0)], 4, "released"), mk("t4", "w10", "helper", 800, [day(2), day(1)], 4, "created")];
  j9.team = { headcount: 6, filled: 4, present_today: roster.filter((r) => r.present_today).length, items: [
    { item_id: "j9w1", trade: "mason", headcount: 3, filled: 2, days: 4, daily_wage_inr: 950 }, { item_id: "j9w2", trade: "helper", headcount: 2, filled: 2, days: 4, daily_wage_inr: 800 }, { item_id: "j9w3", trade: "plumber", headcount: 1, filled: 0, days: 2, daily_wage_inr: 1100 }] };
  j9.team_roster = { summary: j9.team, workers: roster, payment_due_inr: 3230, payment_due_count: 1 };
  j9.hires = roster.map((r) => ({ assignment_id: r.assignment_id, worker: r.worker.name, worker_id: r.worker.id, kind: "job", started_at: ago(72), released_at: null, release_reason: null }));
  j9.hires.push({ assignment_id: "t0", worker: "Mohan Jadhav", worker_id: "w8", kind: "job", started_at: null, released_at: ago(80), release_reason: "no_show" }); j9.hires_ended = 1;
  j9.assignment = null;
  db.jobs.push(j9);

  // ---- workers: levels, streaks, availability
  const lv: Record<string, [number, number, string | null]> = { w1: [3, 4, "Weekdays 7am–6pm"], w2: [1, 1, null], w3: [3, 6, "Mon–Sat, evenings off"], w4: [0, 0, null], w5: [3, 9, "Available now"], w6: [1, 2, "Weekends only"], w7: [2, 1, null], w8: [0, 0, null], w9: [1, 0, null], w10: [0, 0, null] };
  for (const w of db.workers) { const [l, s, av] = lv[w.id] ?? [0, 0, null]; Object.assign(w, { level: LEVEL[l], streak_weeks: s, availability: av, refix_count: w.refix_count ?? 0 }); w.refix_rate = w.completed_jobs ? Math.round((w.refix_count / w.completed_jobs) * 10000) / 10000 : 0; }
  W("w4").strikes = 2; W("w2").strikes = 1;
  db.suspensions = [{ worker_id: "w10", action: "worker.suspended", at: ago(500), reason: "Fake ID photo" }, { worker_id: "w10", action: "worker.reinstated", at: ago(400), reason: "Verified in person" }];

  // ---- payouts: processing / paid / failed (+ manual withdrawals)
  db.payouts.push(
    { id: "po3", worker: "Imran Shaikh", worker_id: "w3", amount_inr: 1270, upi: "im****@okaxis", status: "failed", source: "auto", at: ago(26), paid_at: null, ref: "pout_mock_fail01", assignment_id: "aj15" },
    { id: "po4", worker: "Venkat Rao", worker_id: "w5", amount_inr: 5900, upi: "ve****@okicici", status: "processing", source: "auto", at: ago(0.1), paid_at: null, ref: "pout_mock_proc02" },
    { id: "po5", worker: "Ramesh Pawar", worker_id: "w1", amount_inr: 3120, upi: "ra****@okaxis", status: "paid", source: "auto", at: ago(119), paid_at: ago(118.9), ref: "pout_mock_paid03" });
  for (const p of db.payouts) { p.source ??= "withdraw"; p.worker_id ??= db.workers.find((w: J) => w.name === p.worker)?.id; }

  // ---- webhooks, support, notifications
  db.webhooks = [["payment.captured", 0.2], ["order.paid", 0.2], ["payout.processed", 0.1], ["refund.processed", 118], ["payment.captured", 5], ["payout.failed", 26], ["payment.failed", 30], ["payout.processed", 118.9], ["payment.captured", 60], ["transfer.processed", 70]]
    .map(([event, h], i) => ({ id: `evt_${(7000 + i * 137).toString(16)}mock${i}`, event, at: ago(h as number) }));
  db.tickets = [
    { id: "s1", user: "Sunil Yadav", phone: "9200000002", role: "worker", channel: "voice", subject: "Payment kab aayega?", status: "open", transcript: "mera paisa kab aayega? job complete hue 2 din ho gaye.", created_at: ago(9) },
    { id: "s2", user: "Priya Sharma", phone: "9100000001", role: "customer", channel: "whatsapp", subject: "Worker did not arrive at the scheduled time", status: "pending_user", transcript: "Customer: worker not here since 2 hours\nSupport: we are calling him now, can you share the order id?", created_at: ago(30) },
    { id: "s3", user: "Imran Shaikh", phone: "9200000003", role: "worker", channel: "app", subject: "UPI payout failed", status: "open", transcript: "Payout of ₹1,270 shows failed in the app.", created_at: ago(25) },
    { id: "s4", user: "Neha Kulkarni", phone: "9100000003", role: "customer", channel: "app", subject: "How do I add a second worker to my job?", status: "closed", transcript: "Answered with the team-site guide.", created_at: ago(120) },
  ];
  const kinds: [string, number, number][] = [["new_job", 112, 70], ["new_quote", 41, 36], ["quote_accepted", 18, 18], ["payment_held", 16, 14], ["worker_on_way", 22, 20], ["work_finished", 14, 11], ["payout_paid", 9, 9], ["chat_message", 133, 101], ["sent_back", 3, 3], ["dispute_opened", 3, 3], ["payment_failed", 2, 1]];
  db.notifKinds = kinds.map(([kind, count, read]) => ({ kind, count, read }));
  const users = ["Ramesh Pawar", "Priya Sharma", "Venkat Rao", "Anil Deshmukh", "Imran Shaikh"];
  db.notifRecent = Array.from({ length: 14 }, (_, i) => ({ kind: kinds[(i * 3) % kinds.length][0], user: users[i % users.length], at: ago(i * 0.7), read: i % 3 !== 0, job_id: null }));

  // ---------------------------------------------------------------- handlers
  const photosOf = (j: J) => j.work_items.flatMap((w: J) => w.photos);
  const ageH = (d: J) => Math.round(((d.resolved_at ? new Date(d.resolved_at).getTime() : Date.now()) - new Date(d.created_at).getTime()) / 360000) / 10;
  const disputeRow = (d: J) => { const j = find(d.job_id); return { ...d, chat: undefined, age_hours: ageH(d), kind: j.kind, urgent: j.urgent }; };
  const jobRow = (j: J) => ({ ...j, assignment: undefined, work_items: undefined, bids: undefined, audit: undefined, events: undefined, team_roster: undefined, hires: undefined, ...{ thumbnail: j.thumbnail } });

  function handle(p: string, q: URLSearchParams, body: J, method: string): unknown | undefined {
    let m: RegExpMatchArray | null;
    if (p === "/admin/kpis") {
      const today = new Date(); today.setHours(0, 0, 0, 0);
      const held = db.payments.filter((x: J) => x.escrow_state === "held");
      const act = db.jobs.filter((j: J) => ["open", "bidding", "assigned", "in_progress"].includes(j.status));
      const by: Record<string, number> = {}; db.jobs.forEach((j: J) => (by[j.status] = (by[j.status] ?? 0) + 1));
      const pend = db.payouts.filter((x: J) => ["processing", "failed"].includes(x.status));
      const loc: Record<string, J> = {}; db.jobs.forEach((j: J) => { (loc[j.locality] ??= { locality: j.locality, city: j.city, jobs: 0 }).jobs++; });
      const posted = db.jobs.filter((j: J) => !j.refix_of_job_id);
      return {
        active_jobs: act.length, workers_online: db.workers.filter((w: J) => w.online && !w.suspended).length, workers_total: db.workers.length, bids_today: 4,
        gmv_inr: db.payments.reduce((s: number, x: J) => s + x.amount_inr, 0), in_escrow_inr: held.reduce((s: number, x: J) => s + x.amount_inr, 0),
        platform_revenue_inr: db.payments.filter((x: J) => ["released", "split"].includes(x.escrow_state)).reduce((s: number, x: J) => s + x.platform_fee_inr, 0),
        open_disputes: db.disputes.filter((d: J) => d.status !== "resolved").length, pending_bids: db.jobs.flatMap((j: J) => j.bids).filter((b: J) => b.status === "pending").length,
        kyc_pending: db.workers.filter((w: J) => w.aadhaar === "pending" || w.pan === "pending").length, police_pending: db.workers.filter((w: J) => w.police_status === "pending").length, jobs_by_status: by,
        jobs_today: db.jobs.filter((j: J) => new Date(j.created_at) >= today).length, open_jobs: db.jobs.filter((j: J) => ["open", "bidding"].includes(j.status)).length,
        urgent_jobs: act.filter((j: J) => j.urgent).length, avg_first_quote_min: 38, hire_rate_pct: Math.round((100 * posted.filter((j: J) => j.assignment || j.hires.length).length) / posted.length),
        gmv_today_inr: 4180, gmv_7d_inr: db.payments.filter((x: J) => x.escrow_state !== "created").slice(0, 9).reduce((s: number, x: J) => s + x.amount_inr, 0),
        payouts_pending_count: pend.length, payouts_pending_inr: pend.reduce((s: number, x: J) => s + x.amount_inr, 0), payouts_failed_count: pend.filter((x: J) => x.status === "failed").length,
        top_localities: Object.values(loc).sort((a: J, b: J) => b.jobs - a.jobs).slice(0, 6),
      };
    }
    if (p === "/admin/jobs") {
      return db.jobs.filter((j: J) => (!q.get("status") || j.status === q.get("status")) && (!q.get("kind") || j.kind === q.get("kind"))).map(jobRow)
        .sort((a: J, b: J) => +new Date(b.created_at) - +new Date(a.created_at));
    }
    if (p === "/admin/disputes") {
      const st = q.get("status") ?? "all", older = Number(q.get("older_than_hours") ?? 0), min = q.get("min_amount"), max = q.get("max_amount");
      return db.disputes.map(disputeRow).filter((d: J) => (st === "all" || (st === "open" ? d.status !== "resolved" : d.status === "resolved")) && d.age_hours >= older
        && (min === null || d.amount_inr >= Number(min)) && (max === null || d.amount_inr <= Number(max)));
    }
    if ((m = p.match(/^\/admin\/disputes\/(\w+)\/refix-candidates$/))) {
      const d = db.disputes.find((x: J) => x.id === m![1]); const j = find(d.job_id);
      const trades = new Set(j.work_items.map((w: J) => w.trade));
      return db.workers.filter((w: J) => w.name !== d.worker && !w.suspended && w.trades.some((t: string) => trades.has(t)))
        .map((w: J, i: number) => ({ ...wsum(w.id), km: Math.round((1.2 + i * 1.7) * 10) / 10, refix_declines: i === 1 ? 1 : 0 }));
    }
    if ((m = p.match(/^\/admin\/disputes\/(\w+)\/refix-reassign$/)) && method === "POST") {
      const d = db.disputes.find((x: J) => x.id === m![1]); const j = find(d.job_id); const w = W(body.worker_id);
      if (!w || d.status === "resolved") throw Object.assign(new Error("Could not reassign"), { code: "err.validation" });
      Object.assign(d, { status: "resolved", resolved_at: new Date().toISOString(), resolution: `Reassigned to ${w.name}${body.note ? `. ${body.note}` : ""}` });
      d.refix = { ...d.refix, state: "requested" };
      j.assignment = { ...j.assignment, id: `aj16r${Date.now() % 1000}`, worker: wsum(w.id), refix: { state: "requested", phase: "waiting_worker" } };
      j.hires = [...j.hires.map((h: J) => (h.released_at ? h : { ...h, released_at: new Date().toISOString(), release_reason: "reassigned" })),
        { assignment_id: j.assignment.id, worker: w.name, worker_id: w.id, kind: "refix", started_at: null, released_at: null, release_reason: null, refix_reason: j.refix_reason }];
      return { status: "resolved", resolution: d.resolution, assignment_id: j.assignment.id, job_id: j.id };
    }
    if ((m = p.match(/^\/admin\/disputes\/(\w+)\/refix-close$/)) && method === "POST") {
      const d = db.disputes.find((x: J) => x.id === m![1]); const j = find(d.job_id);
      if (!body.note || String(body.note).trim().length < 3) throw Object.assign(new Error("Write a note"), { code: "err.validation" });
      Object.assign(d, { status: "resolved", resolved_at: new Date().toISOString(), resolution: `${body.note}${body.refund_note ? ` | refund: ${body.refund_note}` : ""}` });
      j.status = "cancelled";
      return { status: "resolved", resolution: d.resolution };
    }
    if ((m = p.match(/^\/admin\/disputes\/(\w+)$/))) {
      const d = db.disputes.find((x: J) => x.id === m![1]); const j = find(d.job_id); const w = db.workers.find((x: J) => x.name === d.worker); const a = j.assignment;
      return { ...d, age_hours: ageH(d), kind: j.kind, urgent: j.urgent, job: j, assignment: a, payment: j.payment, locality: j.locality,
        customer: { name: d.customer, phone: PHONE[j.customer_id], rating: 4.6, ratings: [{ overall: 5, comment: "Clear instructions, paid on time" }] },
        worker: { ...wsum(w.id), phone: w.phone, strikes: w.strikes, breakdown: { quality: 4.6, timeliness: 4.4, behaviour: 4.8, value_for_money: 4.5, overall: w.rating, count: w.rating_count } },
        evidence: { before_photos: a.before_photos ?? photosOf(j), proof_photos: a.proof_photos ?? [], worker_note: a.worker_done_note ?? null,
          sendbacks: (a.timeline ?? []).filter((e: J) => e.kind === "rework_requested").map((e: J) => ({ at: e.at, reasons: e.reasons, note: e.note, photos: e.photos })), timeline: a.timeline ?? [], ratings: a.ratings ?? {} } };
    }
    if ((m = p.match(/^\/admin\/jobs\/(\w+)$/))) return find(m[1]);
    if (p === "/admin/payments") return db.payments.filter((x: J) => !q.get("state") || x.escrow_state === q.get("state")).map((x: J) => ({ refund_ref: null, razorpay_payment_id: x.razorpay_payment_id ?? `pay_mock_${x.id}`, method: x.method ?? "upi", kind: "job", ...x }));
    if (p === "/admin/payouts") {
      const base = (db.payouts as J[]).slice().sort((a, b) => +new Date(b.at) - +new Date(a.at));
      const summary: J = {}; for (const x of base) { (summary[x.status] ??= { count: 0, amount_inr: 0 }); summary[x.status].count++; summary[x.status].amount_inr += x.amount_inr; }
      return { queue: db.workers.filter((w: J) => w.kyc_level >= 1 && w.rating_count > 0).slice(0, 4).map((w: J, i: number) => ({ worker: w.name, worker_id: w.id, available_inr: 1500 + i * 700, kyc_level: w.kyc_level })),
        history: base.filter((x) => !q.get("status") || x.status === q.get("status")), summary };
    }
    if ((m = p.match(/^\/admin\/payouts\/(\w+)\/retry$/)) && method === "POST") {
      const x = db.payouts.find((y: J) => y.id === m![1]); if (!x) throw Object.assign(new Error("Not found"), { code: "err.not_found" });
      if (x.status !== "failed") throw Object.assign(new Error("Only failed payouts can be retried."), { code: "err.validation" });
      x.status = "processing"; x.ref = `pout_mock_retry${Math.floor(Math.random() * 1e4)}`; return x;
    }
    if (p === "/admin/webhooks") {
      const by: Record<string, number> = {}; db.webhooks.forEach((e: J) => (by[e.event] = (by[e.event] ?? 0) + 1));
      return { events: db.webhooks, by_event: Object.entries(by).map(([event, count]) => ({ event, count })).sort((a, b) => b.count - a.count), total: db.webhooks.length };
    }
    if (p === "/admin/support") return { tickets: db.tickets, notifications: { window_days: 7, total: db.notifKinds.reduce((s: number, k: J) => s + k.count, 0), by_kind: db.notifKinds, recent: db.notifRecent } };
    if ((m = p.match(/^\/admin\/support\/(\w+)\/status$/))) { const t = db.tickets.find((x: J) => x.id === m![1]); t.status = body.status; return { status: t.status }; }
    if (p === "/admin/workers") {
      return db.workers.filter((w: J) => (!q.get("trade") || w.trades.includes(q.get("trade"))) && (!q.get("kyc") || String(w.kyc_level) === q.get("kyc"))
        && (!q.get("min_rating") || w.rating >= Number(q.get("min_rating"))) && (!q.get("q") || (w.name + w.phone).toLowerCase().includes(q.get("q")!.toLowerCase()))
        && (q.get("suspended") === null || String(w.suspended) === q.get("suspended")));
    }
    if ((m = p.match(/^\/admin\/workers\/(\w+)$/)) && !["police-queue", "kyc-queue"].includes(m[1])) {
      const w = W(m[1]); if (!w) return undefined;
      const idx = LEVEL.indexOf(w.level); const nxt = LEVEL[idx + 1] ?? null;
      const paid = db.payouts.filter((x: J) => x.worker_id === w.id);
      const hires = db.jobs.filter((j: J) => j.hires.some((h: J) => h.worker_id === w.id)).map((j: J) => { const h = j.hires.find((x: J) => x.worker_id === w.id);
        return { assignment_id: h.assignment_id, job_id: j.id, kind: h.kind, locality: j.locality, completed_at: j.assignment?.completed_at ?? null, released_at: h.released_at, release_reason: h.release_reason }; });
      return { ...w, level_card: { code: w.level, index: idx, jobs: w.completed_jobs, rating: w.rating, refix_rate: w.refix_rate, refixes: w.refix_count, fair_multiplier: 1, needs: [], progress: Math.min(1, w.completed_jobs / 40),
          next: nxt ? { code: nxt, min_jobs: [0, 5, 15, 40][idx + 1], min_rating: [0, 3.5, 4.0, 4.5][idx + 1] } : null },
        streak: { weeks: w.streak_weeks, alive_this_week: w.streak_weeks > 1 }, warranty: { refixes: w.refix_count, jobs: w.completed_jobs, rate: w.refix_rate },
        balance: { available_inr: w.id === "w3" ? 1270 : 0, held_inr: 2400, paid_out_inr: paid.filter((x: J) => x.status !== "failed").reduce((s: number, x: J) => s + x.amount_inr, 0), total_earned_inr: w.earned_inr },
        suspension_history: (db.suspensions as J[]).filter((x) => x.worker_id === w.id).sort((a, b) => +new Date(b.at) - +new Date(a.at)),
        payouts: paid.slice().sort((a: J, b: J) => +new Date(b.at) - +new Date(a.at)), hires };
    }
    if ((m = p.match(/^\/admin\/workers\/(\w+)\/suspend$/))) {
      const w = W(m[1]); w.suspended = body.suspend; if (!body.suspend) w.strikes = 0;
      db.suspensions.push({ worker_id: w.id, action: body.suspend ? "worker.suspended" : "worker.reinstated", at: new Date().toISOString(), reason: body.reason ?? "" });
      return { suspended: w.suspended, strikes: w.strikes, reason: body.reason ?? "" };
    }
    return undefined;
  }
  return { handle };
}

// In-browser demo for the money-v2 admin views (city fees + wage floors, trade GST flags, contractor fee wallets).
// Mirrors backend/app/domain/cities.py + admin /cities, /trades, /wallets. Mutations live in memory.
/* eslint-disable @typescript-eslint/no-explicit-any */
type J = Record<string, any>;

const city = (key: string, display_name: string, state_code: string | null, fw: number, fd: number, u: number, s: number, k: number, note: string | null = null): J => ({
  key, display_name, state_code, fee_per_worker_inr: fw, fee_per_day_inr: fd, fee_per_worker_paise: fw * 100, fee_per_day_paise: fd * 100,
  visiting_fee_inr: 20, visit_bonus_inr: 20, visiting_fee_paise: 2000, visit_bonus_paise: 2000,
  min_wage: { unskilled: u, semi_skilled: s, skilled: k }, note, placeholder: (note ?? "").toLowerCase().includes("placeholder"),
});

const HARYANA = "Haryana: unskilled Rs 15,221/month / 26 days; semi/skilled derived - confirm";
const cities: J[] = [
  city("default", "Other cities", null, 30, 5, 783, 868, 954, "central-sphere placeholder - confirm"),
  city("delhi", "Delhi", "07", 50, 5, 710, 784, 862),
  city("faridabad", "Faridabad", "06", 50, 5, 585, 645, 712, HARYANA),
  city("ghaziabad", "Ghaziabad", "09", 50, 5, 500, 550, 620, "placeholder - confirm"),
  city("gurgaon", "Gurugram", "06", 50, 5, 585, 645, 712, HARYANA),
  city("jalandhar", "Jalandhar", "03", 30, 5, 519, 560, 610, "placeholder - confirm"),
  city("noida", "Noida", "09", 50, 5, 500, 550, 620, "placeholder - confirm"),
];
// free re-fix guarantee per trade (days) - backend/app/domain/trust.py WARRANTY_DEFAULTS
const WARRANTY: Record<string, number> = { plumber: 7, electrician: 7, mason: 7, carpenter: 3, painter: 3, helper: 0 };
const trades: J[] = ["mason", "plumber", "electrician", "carpenter", "painter", "helper"].map((t) => ({
  trade: t, gst_on_labour: t === "plumber" || t === "carpenter", labour_gst_bp: 500, labour_gst_pct: 5, note: "pending CA confirmation",
  warranty_days: WARRANTY[t], warranty_default_days: WARRANTY[t],
}));
const ago = (h: number) => new Date(Date.now() - h * 3600_000).toISOString();
const wallets: J[] = [
  { user_id: "c2", name: "Anil Deshmukh", phone: "9100000002", business: "Deshmukh Constructions", balance_inr: 458.7, topups_inr: 500, fees_inr: 35, gst_inr: 6.3,
    open_complaints: 1, cash_blocked: false,
    recent: [
      { id: "t3", kind: "day_fee", amount_inr: -5.9, fee_inr: 5, gst_inr: 0.9, offer_code: null, offer_inr: 0, day: ago(2).slice(0, 10), status: "done", at: ago(2) },
      { id: "t2", kind: "hire_fee", amount_inr: -35.4, fee_inr: 30, gst_inr: 5.4, offer_code: null, offer_inr: 0, day: null, status: "done", at: ago(26) },
      { id: "t1", kind: "topup", amount_inr: 500, fee_inr: 0, gst_inr: 0, offer_code: null, offer_inr: 0, day: null, status: "done", at: ago(27) },
    ] },
];

const thisMonth = new Date(Date.now() + 5.5 * 3600_000).toISOString().slice(0, 7);
const bonuses: J[] = [
  { id: "vb1", job_id: "j6", locality: "Salt Lake", customer_name: "Anil", amount_inr: 16, max_inr: 20, stars: 4, basis: "rating", rated: true, status: "earned", reason: null, month: thisMonth, date: ago(30).slice(0, 10), pay_on: null, worker: "Imran Shaikh", worker_id: "w3" },
  { id: "vb2", job_id: "j3", locality: "Wakad", customer_name: "Priya", amount_inr: 20, max_inr: 20, stars: null, basis: null, rated: false, status: "pending", reason: null, month: null, date: ago(5).slice(0, 10), pay_on: null, worker: "Ramesh Patil", worker_id: "w1" },
  { id: "vb3", job_id: "j8", locality: "Kothrud", customer_name: "Priya", amount_inr: 20, max_inr: 20, stars: 5, basis: "rating", rated: true, status: "forfeited", reason: "refix", month: thisMonth, date: ago(80).slice(0, 10), pay_on: null, worker: "Suresh Yadav", worker_id: "w2" },
  { id: "vb4", job_id: "j2", locality: "Baner", customer_name: "Neha", amount_inr: 20, max_inr: 20, stars: 5, basis: "rating", rated: true, status: "earned", reason: null, month: "2026-11", date: ago(900).slice(0, 10), pay_on: null, worker: "Imran Shaikh", worker_id: "w3" },
];
const bonusSummary = (): J => {
  const sum = (f: (b: J) => boolean) => bonuses.filter(f).reduce((s, b) => s + b.amount_inr, 0);
  const cnt = (f: (b: J) => boolean) => bonuses.filter(f).length;
  const due = (b: J) => b.status === "earned" && b.month < thisMonth && b.rated !== false;
  return { month: thisMonth, pending_inr: sum((b) => b.status === "pending"), pending_count: cnt((b) => b.status === "pending"),
    earned_this_month_inr: sum((b) => b.status === "earned" && b.month === thisMonth), earned_this_month_count: cnt((b) => b.status === "earned" && b.month === thisMonth),
    payable_now_inr: sum(due), payable_now_count: cnt(due), paid_inr: sum((b) => b.status === "paid"), paid_count: cnt((b) => b.status === "paid"),
    forfeited_inr: sum((b) => b.status === "forfeited"), forfeited_count: cnt((b) => b.status === "forfeited"),
    awaiting_rating_count: cnt((b) => b.rated === false && ["pending", "earned"].includes(b.status)), max_per_job_inr: 20 };
};

export const moneyKpis = (): J => ({ gst_collected_inr: 463.8, labour_gst_collected_inr: 300, fee_gst_collected_inr: 163.8, offers_given_inr: 250,
  wallet_balances_inr: 458.7, cash_complaints_open: 1, visiting_fees_inr: 140, visit_bonus_cost_inr: bonuses.filter((b) => ["earned", "paid"].includes(b.status)).reduce((s, b) => s + b.amount_inr, 0),
  advances_held_inr: 925, balance_disputes_open: 1,
  direct_balances: { due: { count: 2, amount_inr: 2100 }, marked: { count: 1, amount_inr: 975 }, confirmed: { count: 6, amount_inr: 7350 }, auto: { count: 1, amount_inr: 600 }, not_paid: { count: 1, amount_inr: 1125 } },
  visit_bonus: bonusSummary() });

export function handleMoney(p: string, body: J, method: string): unknown {
  let m: RegExpMatchArray | null;
  if (p === "/admin/cities") return cities;
  if ((m = p.match(/^\/admin\/cities\/([\w ]+)$/)) && method === "PUT") {
    const key = decodeURIComponent(m[1]).trim().toLowerCase();
    let c = cities.find((x) => x.key === key);
    if (!c) {
      const d = cities[0];
      c = city(key, key[0].toUpperCase() + key.slice(1), null, d.fee_per_worker_inr, d.fee_per_day_inr, d.min_wage.unskilled, d.min_wage.semi_skilled, d.min_wage.skilled, "new city");
      cities.push(c);
    }
    if (body.display_name != null) c.display_name = body.display_name;
    if (body.state_code !== undefined) c.state_code = body.state_code || null;
    if (body.fee_per_worker_inr != null) { c.fee_per_worker_inr = Number(body.fee_per_worker_inr); c.fee_per_worker_paise = Math.round(c.fee_per_worker_inr * 100); }
    if (body.fee_per_day_inr != null) { c.fee_per_day_inr = Number(body.fee_per_day_inr); c.fee_per_day_paise = Math.round(c.fee_per_day_inr * 100); }
    const visit = body.visiting_fee_inr != null ? Number(body.visiting_fee_inr) : c.visiting_fee_inr;
    const vbonus = body.visit_bonus_inr != null ? Number(body.visit_bonus_inr) : c.visit_bonus_inr;
    if (vbonus > visit) throw Object.assign(new Error("The visit bonus cannot be more than the visiting fee"), { code: "err.validation" });
    c.visiting_fee_inr = visit; c.visit_bonus_inr = vbonus; c.visiting_fee_paise = Math.round(visit * 100); c.visit_bonus_paise = Math.round(vbonus * 100);
    for (const k of ["unskilled", "semi_skilled", "skilled"]) if (body[`min_wage_${k}_inr`] != null) c.min_wage[k] = Number(body[`min_wage_${k}_inr`]);
    if (body.note !== undefined) { c.note = body.note; c.placeholder = (body.note ?? "").toLowerCase().includes("placeholder"); }
    return c;
  }
  if (p === "/admin/trades") return trades;
  if ((m = p.match(/^\/admin\/trades\/(\w+)$/)) && method === "PUT") {
    const t = trades.find((x) => x.trade === m![1]);
    if (!t) throw Object.assign(new Error("Not found"), { code: "err.not_found" });
    if (body.gst_on_labour != null) t.gst_on_labour = !!body.gst_on_labour;
    if (body.labour_gst_bp != null) {
      const bp = Number(body.labour_gst_bp);
      if (!(bp >= 0 && bp <= 2800)) throw Object.assign(new Error("Rate must be 0-28%"), { code: "err.validation" });
      t.labour_gst_bp = bp; t.labour_gst_pct = bp / 100;
    }
    if (body.warranty_days != null) {
      const d = Number(body.warranty_days);
      if (!(Number.isInteger(d) && d >= 0 && d <= 90)) throw Object.assign(new Error("Guarantee must be 0-90 days"), { code: "err.validation" });
      t.warranty_days = d;
    }
    return t;
  }
  if (p === "/admin/wallets") return wallets;
  if (p.startsWith("/admin/visit-bonuses") && method === "GET") {
    const st = new URLSearchParams(p.split("?")[1] ?? "").get("status");
    return { summary: bonusSummary(), rows: st ? bonuses.filter((b) => b.status === st) : bonuses };
  }
  if (p === "/admin/visit-bonuses/run" && method === "POST") {
    const due = bonuses.filter((b) => b.status === "earned" && b.month < thisMonth && b.rated !== false);
    due.forEach((b) => { b.status = "paid"; });
    return { workers: new Set(due.map((b) => b.worker_id)).size, jobs: due.length, amount_inr: due.reduce((s, b) => s + b.amount_inr, 0), month: thisMonth };
  }
  if ((m = p.match(/^\/admin\/visit-bonuses\/(\w+)\/restore$/)) && method === "POST") {
    const b = bonuses.find((x) => x.id === m![1]);
    if (!b || b.status !== "forfeited") throw Object.assign(new Error("Only a forfeited bonus can be restored"), { code: "err.validation" });
    b.status = "earned"; b.reason = null; b.month = b.month ?? thisMonth;
    return b;
  }
  return undefined;
}

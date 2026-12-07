// In-browser demo for the money-v2 admin views (city fees + wage floors, trade GST flags, contractor fee wallets).
// Mirrors backend/app/domain/cities.py + admin /cities, /trades, /wallets. Mutations live in memory.
/* eslint-disable @typescript-eslint/no-explicit-any */
type J = Record<string, any>;

const city = (key: string, display_name: string, state_code: string | null, fw: number, fd: number, u: number, s: number, k: number, note: string | null = null): J => ({
  key, display_name, state_code, fee_per_worker_inr: fw, fee_per_day_inr: fd, fee_per_worker_paise: fw * 100, fee_per_day_paise: fd * 100,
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
const trades: J[] = ["mason", "plumber", "electrician", "carpenter", "painter", "helper"].map((t) => ({
  trade: t, gst_on_labour: t === "plumber" || t === "carpenter", note: "pending CA confirmation",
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

export const moneyKpis = { gst_collected_inr: 1243.8, labour_gst_collected_inr: 1080, fee_gst_collected_inr: 163.8, offers_given_inr: 250, wallet_balances_inr: 458.7, cash_complaints_open: 1 };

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
    for (const k of ["unskilled", "semi_skilled", "skilled"]) if (body[`min_wage_${k}_inr`] != null) c.min_wage[k] = Number(body[`min_wage_${k}_inr`]);
    if (body.note !== undefined) { c.note = body.note; c.placeholder = (body.note ?? "").toLowerCase().includes("placeholder"); }
    return c;
  }
  if (p === "/admin/trades") return trades;
  if ((m = p.match(/^\/admin\/trades\/(\w+)$/)) && method === "PUT") {
    const t = trades.find((x) => x.trade === m![1]);
    if (!t) throw Object.assign(new Error("Not found"), { code: "err.not_found" });
    t.gst_on_labour = !!body.gst_on_labour;
    return t;
  }
  if (p === "/admin/wallets") return wallets;
  return undefined;
}

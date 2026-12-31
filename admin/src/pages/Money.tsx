import { Fragment, useState } from "react";
import { api, fmtTime, inr, post, put, type CityRow, type Kpis, type TradeFlag, type VisitBonusRow, type VisitBonusSummary, type WalletRow } from "../api";
import { Btn, Card, Chip, Empty, ErrorBox, Loading, PageHead, Stat, Tabs, Toast, tradeLabel, useData } from "../ui";

/** Fees & cities: per-city platform fees + minimum daily wages (Fair Wage Shield), per-trade "Govt GST on work" flags,
 *  contractors' prepaid fee wallets and "Nahi mila" (cash wage not paid) complaints. Revenue never includes GST. */
export default function Money() {
  const [tab, setTab] = useState<"cities" | "trades" | "wallets" | "bonus">("cities");
  const [toast, setToast] = useState("");
  const k = useData(() => api<Kpis>("/admin/kpis"));
  return (
    <div>
      <PageHead title="Fees & Cities" sub="Platform fee per worker + per extra day · visiting fee (homeowner jobs) · GST on top · minimum wages · trade GST · fee wallets · visit bonuses" />
      <ErrorBox msg={k.error} />
      {k.data && (
        <div className="grid grid-cols-2 xl:grid-cols-4 gap-4 mb-4">
          <Stat label="Platform revenue" value={inr(k.data.platform_revenue_inr)} tone="text-brand-dark"
            hint={`platform fees net of offers + visiting fees ${inr(k.data.visiting_fees_inr ?? 0)} − visit bonuses ${inr(k.data.visit_bonus_cost_inr ?? 0)} · GST excluded`} />
          <Stat label="GST collected" value={inr(k.data.gst_collected_inr ?? 0)} tone="text-sky-700"
            hint={`fee GST ${inr(k.data.fee_gst_collected_inr ?? 0)} · Govt GST on work ${inr(k.data.labour_gst_collected_inr ?? 0)} (liability)`} />
          <Stat label="Launch offers given" value={inr(k.data.offers_given_inr ?? 0)} hint="first / second booking, contractor trial" />
          <Stat label="Fee wallets" value={inr(k.data.wallet_balances_inr ?? 0)} tone={k.data.cash_complaints_open ? "text-red-600" : undefined}
            hint={`${k.data.cash_complaints_open ?? 0} open "Nahi mila" complaints`} />
          <Stat label="Advances held for workers" value={inr(k.data.advances_held_inr ?? 0)} tone="text-amber-700" hint="25% advances · a liability until released" />
          <Stat label="Direct balances" value={`${k.data.direct_balances?.confirmed?.count ?? 0} confirmed`}
            hint={`paid directly (not via BuildCrew) · ${k.data.direct_balances?.due?.count ?? 0} due · ${k.data.direct_balances?.marked?.count ?? 0} awaiting worker · ${k.data.direct_balances?.auto?.count ?? 0} auto`} />
          <Stat label='Balance "Nahi mila"' value={k.data.balance_disputes_open ?? 0} tone={k.data.balance_disputes_open ? "text-red-600" : undefined} hint="open disputes (see Disputes)" />
          <Stat label="Visit bonuses" value={inr(k.data.visit_bonus?.earned_this_month_inr ?? 0)} tone="text-emerald-700" hint={`this month · ${inr(k.data.visit_bonus?.pending_inr ?? 0)} pending · ${inr(k.data.visit_bonus?.paid_inr ?? 0)} paid`} />
        </div>
      )}
      <Tabs value={tab} onChange={setTab} tabs={[{ id: "cities", label: "City fees & wages" }, { id: "trades", label: "Trade settings" }, { id: "wallets", label: "Fee wallets" }, { id: "bonus", label: "Visit bonuses" }]} />
      <div className="mt-4">
        {tab === "cities" && <Cities onSaved={setToast} />}
        {tab === "trades" && <Trades onSaved={setToast} />}
        {tab === "wallets" && <Wallets />}
        {tab === "bonus" && <Bonuses onSaved={(m) => { setToast(m); k.reload(); }} />}
      </div>
      {toast && <Toast msg={toast} onDone={() => setToast("")} />}
    </div>
  );
}

const num = (v: string) => (v.trim() === "" ? undefined : Number(v));
const input = "w-20 rounded-lg border border-stone-200 px-2 py-1 text-right tabular-nums";

function Cities({ onSaved }: { onSaved: (m: string) => void }) {
  const d = useData(() => api<CityRow[]>("/admin/cities"));
  const [edit, setEdit] = useState<Record<string, Record<string, string>>>({});
  const [newKey, setNewKey] = useState("");
  const val = (c: CityRow, f: string, cur: number | string | null) => edit[c.key]?.[f] ?? (cur == null ? "" : String(cur));
  const set = (key: string, f: string, v: string) => setEdit((e) => ({ ...e, [key]: { ...(e[key] ?? {}), [f]: v } }));
  const save = async (c: CityRow) => {
    const e = edit[c.key] ?? {};
    try {
      await put(`/admin/cities/${encodeURIComponent(c.key)}`, {
        fee_per_worker_inr: num(e.fw ?? ""), fee_per_day_inr: num(e.fd ?? ""), state_code: e.sc,
        visiting_fee_inr: num(e.vf ?? ""), visit_bonus_inr: num(e.vb ?? ""),
        min_wage_unskilled_inr: num(e.u ?? ""), min_wage_semi_skilled_inr: num(e.s ?? ""), min_wage_skilled_inr: num(e.k ?? ""), note: e.note,
      });
      setEdit((x) => { const y = { ...x }; delete y[c.key]; return y; });
      onSaved(`${c.display_name}: saved`);
      d.reload();
    } catch (err) { onSaved(err instanceof Error ? err.message : "Save failed"); }
  };
  const add = async () => {
    const key = newKey.trim().toLowerCase();
    if (!key) return;
    try { await put(`/admin/cities/${encodeURIComponent(key)}`, {}); setNewKey(""); onSaved(`${key}: added with the default row's values`); d.reload(); }
    catch (err) { onSaved(err instanceof Error ? err.message : "Add failed"); }
  };
  return (
    <Card title="Cities" action={<div className="flex gap-2"><input value={newKey} onChange={(e) => setNewKey(e.target.value)} placeholder="new city key" className="rounded-lg border border-stone-200 px-2 py-1 text-sm" /><Btn small onClick={add}>Add city</Btn></div>}>
      <ErrorBox msg={d.error} />
      {!d.data ? <Loading /> : (
        <table className="w-full text-sm">
          <thead><tr className="text-left text-stone-500 border-b">
            <th className="py-2">City</th><th>State</th><th className="text-right">₹ / worker</th><th className="text-right">₹ / extra day</th><th className="text-right">Visiting fee</th><th className="text-right">Max visit bonus</th>
            <th className="text-right">Unskilled</th><th className="text-right">Semi-skilled</th><th className="text-right">Skilled</th><th>Note</th><th />
          </tr></thead>
          <tbody>{d.data.map((c) => (
            <tr key={c.key} className="border-b border-stone-100 align-middle">
              <td className="py-2 font-semibold">{c.display_name} <span className="text-xs text-stone-400 font-mono">{c.key}</span></td>
              <td><input className="w-12 rounded-lg border border-stone-200 px-2 py-1" value={val(c, "sc", c.state_code)} onChange={(e) => set(c.key, "sc", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "fw", c.fee_per_worker_inr)} onChange={(e) => set(c.key, "fw", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "fd", c.fee_per_day_inr)} onChange={(e) => set(c.key, "fd", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "vf", c.visiting_fee_inr ?? 20)} onChange={(e) => set(c.key, "vf", e.target.value)} aria-label="Visiting fee" /></td>
              <td className="text-right"><input className={input} value={val(c, "vb", c.visit_bonus_inr ?? 20)} onChange={(e) => set(c.key, "vb", e.target.value)} aria-label="Max visit bonus" /></td>
              <td className="text-right"><input className={input} value={val(c, "u", c.min_wage.unskilled)} onChange={(e) => set(c.key, "u", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "s", c.min_wage.semi_skilled)} onChange={(e) => set(c.key, "s", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "k", c.min_wage.skilled)} onChange={(e) => set(c.key, "k", e.target.value)} /></td>
              <td className="max-w-xs">{c.placeholder && <Chip tone="bg-amber-100 text-amber-800">placeholder · confirm</Chip>} <span className="text-xs text-stone-500">{c.note}</span></td>
              <td className="text-right"><Btn small disabled={!edit[c.key]} onClick={() => save(c)}>Save</Btn></td>
            </tr>
          ))}</tbody>
        </table>
      )}
      <p className="mt-3 text-xs text-stone-500">Homeowner jobs pay upfront: 25% advance (held for the worker) + visiting fee (default ₹20) + platform fee + 18% GST on both fees
        (+ Govt GST on work at the trade's rate for flagged trades); the rest goes directly to the worker. The max visit bonus (must be ≤ the visiting fee) is paid to the worker
        monthly by rating: max × stars ÷ 5 (5★ ₹20, 4★ ₹16, 3★ ₹12); the rest of the visiting fee stays with BuildCrew. Platform fee per worker = ₹/worker + ₹/extra day × (days − 1), with 18% GST added on top. Wages are rupees per 8-hour day and
        drive the Fair Wage Shield (contractor wage offers below the floor are refused). Cities without a row use <b>default</b>.</p>
    </Card>
  );
}

function Trades({ onSaved }: { onSaved: (m: string) => void }) {
  const d = useData(() => api<TradeFlag[]>("/admin/trades"));
  const [rates, setRates] = useState<Record<string, string>>({});
  const [days, setDays] = useState<Record<string, string>>({});
  const wdays = (t: TradeFlag) => String(t.warranty_days ?? 0);
  const saveDays = async (t: TradeFlag) => {
    const v = Number(days[t.trade]);
    if (!Number.isInteger(v) || v < 0 || v > 90) { onSaved("Guarantee must be 0 to 90 whole days"); return; }
    try {
      await put(`/admin/trades/${t.trade}`, { warranty_days: v });
      onSaved(`${t.trade}: ${v ? `${v}-day` : "no"} re-fix guarantee for new hires (earlier hires keep theirs)`);
      setDays((r) => { const n = { ...r }; delete n[t.trade]; return n; });
      d.reload();
    } catch (err) { onSaved(err instanceof Error ? err.message : "Save failed"); }
  };
  const pct = (t: TradeFlag) => t.labour_gst_pct ?? (t.labour_gst_bp ?? 500) / 100;
  const toggle = async (t: TradeFlag) => {
    try { await put(`/admin/trades/${t.trade}`, { gst_on_labour: !t.gst_on_labour }); onSaved(`${t.trade}: Govt GST on work ${!t.gst_on_labour ? "on" : "off"}`); d.reload(); }
    catch (err) { onSaved(err instanceof Error ? err.message : "Save failed"); }
  };
  const saveRate = async (t: TradeFlag) => {
    const v = Number(rates[t.trade]);
    if (!Number.isFinite(v) || v < 0 || v > 28) { onSaved("Rate must be between 0 and 28%"); return; }
    try {
      await put(`/admin/trades/${t.trade}`, { labour_gst_bp: Math.round(v * 100) });
      onSaved(`${t.trade}: Govt GST on work rate ${v}% (new payments only)`);
      setRates((r) => { const n = { ...r }; delete n[t.trade]; return n; });
      d.reload();
    } catch (err) { onSaved(err instanceof Error ? err.message : "Save failed"); }
  };
  return (
    <Card title="Trade settings · Govt GST on work (CGST s.9(5)) and free re-fix guarantee">
      <ErrorBox msg={d.error} />
      {!d.data ? <Loading /> : (
        <table className="w-full text-sm">
          <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Trade</th><th>GST on the worker's charge</th><th>Rate %</th><th>Re-fix guarantee (days)</th><th>Note</th><th /></tr></thead>
          <tbody>{d.data.map((t) => (
            <tr key={t.trade} className="border-b border-stone-100">
              <td className="py-2 font-semibold">{tradeLabel(t.trade)}</td>
              <td>{t.gst_on_labour ? <Chip tone="bg-sky-100 text-sky-800">{pct(t)}% charged (unless the worker has a GSTIN)</Chip> : <Chip>not charged</Chip>}</td>
              <td className="whitespace-nowrap">
                <input className="w-16 rounded-lg border border-stone-300 px-2 py-1 text-right text-sm tabular-nums" aria-label={`${t.trade} labour GST rate %`}
                  value={rates[t.trade] ?? String(pct(t))} onChange={(e) => setRates((r) => ({ ...r, [t.trade]: e.target.value }))} />
                {rates[t.trade] != null && rates[t.trade] !== String(pct(t)) && <Btn small kind="ghost" onClick={() => saveRate(t)}>Save</Btn>}
              </td>
              <td className="whitespace-nowrap">
                <input className="w-14 rounded-lg border border-stone-300 px-2 py-1 text-right text-sm tabular-nums" aria-label={`${t.trade} re-fix guarantee days`}
                  inputMode="numeric" value={days[t.trade] ?? wdays(t)} onChange={(e) => setDays((r) => ({ ...r, [t.trade]: e.target.value }))} />
                {days[t.trade] != null && days[t.trade] !== wdays(t) && <Btn small kind="ghost" onClick={() => saveDays(t)}>Save</Btn>}
                {t.warranty_default_days != null && t.warranty_days !== t.warranty_default_days && <span className="ml-1 text-xs text-stone-400">default {t.warranty_default_days}</span>}
              </td>
              <td className="text-xs text-amber-700">{t.note ?? "pending CA confirmation"}</td>
              <td className="text-right"><Btn small kind="ghost" onClick={() => toggle(t)}>{t.gst_on_labour ? "Turn off" : "Turn on"}</Btn></td>
            </tr>
          ))}</tbody>
        </table>
      )}
      <p className="mt-3 text-xs text-stone-500">The worker still receives 100% of his price; this GST is collected from the customer as its own line and paid to the
        government (a liability, never revenue). Workers who add a valid GSTIN in their profile are exempt. Default rate 5% (2.5% CGST + 2.5% SGST, or 5% IGST):
        "house-keeping services such as plumbing, carpentering" supplied through an e-commerce operator, CGST s.9(5) — pending CA confirmation. A rate change applies
        to new payments only; paid bills keep their amounts. GST on BuildCrew's own fees stays 18%.</p>
      <p className="mt-2 text-xs text-stone-500"><b>Re-fix guarantee:</b> if the problem comes back within these days of the job being finished, the same worker
        returns for free (max 2 re-fixes per job; a multi-trade job gets the longest of its trades; 0 = no guarantee). The days are fixed on each hire when the
        quote is accepted, so a change here applies to <b>new hires only</b> — jobs already sold keep the guarantee they were sold with. Defaults: plumber,
        electrician, mason 7 · carpenter, painter 3 · helper 0.</p>
    </Card>
  );
}

function Wallets() {
  const d = useData(() => api<WalletRow[]>("/admin/wallets"));
  const [open, setOpen] = useState<string | null>(null);
  const kind = (k: string) => (k === "topup" ? "Top-up" : k === "hire_fee" ? "Hire fee" : "Day fee");
  return (
    <Card title="Contractors' fee wallets (cash-wage sites)">
      <ErrorBox msg={d.error} />
      {!d.data ? <Loading /> : d.data.length === 0 ? <Empty>No fee wallets yet.</Empty> : (
        <table className="w-full text-sm">
          <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Contractor</th><th className="text-right">Balance</th><th className="text-right">Top-ups</th>
            <th className="text-right">Fees</th><th className="text-right">GST</th><th>"Nahi mila"</th><th /></tr></thead>
          <tbody>{d.data.map((w) => (
            <Fragment key={w.user_id}>
              <tr className="border-b border-stone-100">
                <td className="py-2"><b>{w.business ?? w.name}</b> <span className="text-xs text-stone-500">{w.name} · {w.phone}</span></td>
                <td className={`text-right tabular-nums font-semibold ${w.balance_inr < 0 ? "text-red-600" : ""}`}>{inr(w.balance_inr)}</td>
                <td className="text-right tabular-nums">{inr(w.topups_inr)}</td>
                <td className="text-right tabular-nums">{inr(w.fees_inr)}</td>
                <td className="text-right tabular-nums">{inr(w.gst_inr)}</td>
                <td>{w.open_complaints > 0 ? <Chip tone="bg-red-100 text-red-700">{w.open_complaints} open{w.cash_blocked ? " · cash blocked" : ""}</Chip> : <Chip>none</Chip>}</td>
                <td className="text-right"><Btn small kind="ghost" onClick={() => setOpen(open === w.user_id ? null : w.user_id)}>{open === w.user_id ? "Hide" : "Ledger"}</Btn></td>
              </tr>
              {open === w.user_id && (
                <tr><td colSpan={7} className="bg-stone-50 p-3">
                  {w.recent.map((t) => (
                    <div key={t.id} className="flex justify-between text-xs py-0.5">
                      <span>{fmtTime(t.at)} · {kind(t.kind)}{t.day ? ` (${t.day})` : ""}{t.offer_code ? ` · ${t.offer_code} −${inr(t.offer_inr)}` : ""}</span>
                      <span className="tabular-nums">{t.kind === "topup" ? `+${inr(t.amount_inr)}` : `fee ${inr(t.fee_inr)} + GST ${inr(t.gst_inr)}`}</span>
                    </div>
                  ))}
                </td></tr>
              )}
            </Fragment>
          ))}</tbody>
        </table>
      )}
      <p className="mt-3 text-xs text-stone-500">"Nahi mila" complaints appear in Disputes (kind: cash wage). Three or more open complaints block new cash hires for that contractor.</p>
    </Card>
  );
}

const bonusBasis = (b: VisitBonusRow) =>
  b.basis === "rating" ? `${b.stars ?? "—"}★` : b.basis === "auto" ? `auto ${b.stars ?? 5}★` : b.basis === "cancel" ? "cancelled after arrival · full"
    : b.basis === "legacy" ? "flat (before v1.1.1)" : b.rated === false ? "pending rating" : "—";

const BONUS_TONE: Record<string, string> = { pending: "bg-amber-100 text-amber-800", earned: "bg-emerald-100 text-emerald-800", paid: "bg-sky-100 text-sky-800", forfeited: "bg-red-100 text-red-700" };

/** Visit bonus: the worker's share of each homeowner job's visiting fee, paid monthly (1st of the next month, IST). */
function Bonuses({ onSaved }: { onSaved: (m: string) => void }) {
  const [status, setStatus] = useState<string>("");
  const d = useData(() => api<{ summary: VisitBonusSummary; rows: VisitBonusRow[] }>(`/admin/visit-bonuses${status ? `?status=${status}` : ""}`), [status]);
  const run = async () => {
    try {
      const r = await post<{ workers: number; jobs: number; amount_inr: number }>("/admin/visit-bonuses/run");
      onSaved(r.jobs ? `Paid ${inr(r.amount_inr)} to ${r.workers} workers (${r.jobs} jobs)` : "Nothing to pay: no earned bonuses from earlier months");
      d.reload();
    } catch (err) { onSaved(err instanceof Error ? err.message : "Run failed"); }
  };
  const restore = async (b: VisitBonusRow) => {
    try { await post(`/admin/visit-bonuses/${b.id}/restore`); onSaved(`${b.worker}: bonus restored`); d.reload(); }
    catch (err) { onSaved(err instanceof Error ? err.message : "Restore failed"); }
  };
  const s = d.data?.summary;
  return (
    <Card title="Visit bonuses (worker's share of the visiting fee)" action={<Btn small onClick={run} disabled={!s?.payable_now_count}>Run monthly payout{s?.payable_now_count ? ` · ${inr(s.payable_now_inr)}` : ""}</Btn>}>
      <ErrorBox msg={d.error} />
      {s && (
        <div className="grid grid-cols-2 xl:grid-cols-5 gap-3 mb-4">
          <Stat label="Pending (job running)" value={inr(s.pending_inr)} hint={`${s.pending_count} jobs · up to · ${s.awaiting_rating_count ?? 0} awaiting rating`} />
          <Stat label={`Earned in ${s.month}`} value={inr(s.earned_this_month_inr)} tone="text-emerald-700" hint={`${s.earned_this_month_count} jobs · paid on the 1st`} />
          <Stat label="Payable now" value={inr(s.payable_now_inr)} tone={s.payable_now_count ? "text-amber-700" : undefined} hint={`${s.payable_now_count} jobs from earlier months`} />
          <Stat label="Paid" value={inr(s.paid_inr)} hint={`${s.paid_count} jobs`} />
          <Stat label="Forfeited" value={inr(s.forfeited_inr)} tone={s.forfeited_count ? "text-red-600" : undefined} hint="re-fix · dispute · no-show" />
        </div>
      )}
      <div className="flex gap-2 mb-3">{["", "pending", "earned", "forfeited", "paid"].map((x) => (
        <button key={x || "all"} onClick={() => setStatus(x)} className={`rounded-lg px-2.5 py-1 text-xs font-bold ${status === x ? "bg-stone-900 text-white" : "bg-stone-100"}`}>{x || "all"}</button>))}
      </div>
      {!d.data ? <Loading /> : d.data.rows.length === 0 ? <Empty>No visit bonuses here.</Empty> : (
        <table className="w-full text-sm">
          <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Worker</th><th>Job</th><th>Date</th><th>Rating</th><th className="text-right">Amount</th><th>Status</th><th>Month</th><th /></tr></thead>
          <tbody>{d.data.rows.map((b) => (
            <tr key={b.id} className="border-b border-stone-100">
              <td className="py-2 font-semibold">{b.worker}</td>
              <td>{b.locality} <span className="text-xs text-stone-500">{b.customer_name}</span></td>
              <td className="text-xs">{b.date}</td>
              <td className="text-xs whitespace-nowrap">{bonusBasis(b)}</td>
              <td className="text-right tabular-nums">{b.rated === false ? <span className="text-stone-500">up to {inr(b.max_inr ?? b.amount_inr)}</span> : <>{inr(b.amount_inr)}{b.max_inr != null && <span className="text-xs text-stone-500"> of {inr(b.max_inr)}</span>}</>}</td>
              <td><Chip tone={BONUS_TONE[b.status]}>{b.status}{b.reason ? ` · ${b.reason.replace("_", " ")}` : ""}</Chip></td>
              <td className="text-xs">{b.month ?? "—"}</td>
              <td className="text-right">{b.status === "forfeited" && <Btn small kind="ghost" onClick={() => restore(b)}>Restore</Btn>}</td>
            </tr>
          ))}</tbody>
        </table>
      )}
      <p className="mt-3 text-xs text-stone-500">Amount = max visit bonus (₹20) × the customer's stars ÷ 5, in paise (5★ ₹20, 4★ ₹16, 3★ ₹12); unrated after 48 h = neutral
        auto-rating (counted as 5★); a customer cancelling after the worker arrived = the full max. It is paid only once the rating is final. The rest of the visiting fee stays with BuildCrew.
        Earned when the job is completed and the worker's direct balance is confirmed ("Paisa mila" or 48 h auto), or when the customer cancels after the
        worker arrived. Forfeited on a warranty re-fix, a dispute lost by the worker, or a no-show / worker cancellation. Earned bonuses are paid on the 1st of the next month (IST) as one
        "Monthly visit bonus" per worker; the run is idempotent.</p>
    </Card>
  );
}

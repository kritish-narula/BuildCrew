import { Fragment, useState } from "react";
import { api, fmtTime, inr, put, type CityRow, type Kpis, type TradeFlag, type WalletRow } from "../api";
import { Btn, Card, Chip, Empty, ErrorBox, Loading, PageHead, Stat, Tabs, Toast, tradeLabel, useData } from "../ui";

/** Fees & cities: per-city platform fees + minimum daily wages (Fair Wage Shield), per-trade "Govt GST on work" flags,
 *  contractors' prepaid fee wallets and "Nahi mila" (cash wage not paid) complaints. Revenue never includes GST. */
export default function Money() {
  const [tab, setTab] = useState<"cities" | "trades" | "wallets">("cities");
  const [toast, setToast] = useState("");
  const k = useData(() => api<Kpis>("/admin/kpis"));
  return (
    <div>
      <PageHead title="Fees & Cities" sub="Platform fee per worker + per extra day (GST on top) · minimum wages · trade GST · fee wallets" />
      <ErrorBox msg={k.error} />
      {k.data && (
        <div className="grid grid-cols-2 xl:grid-cols-4 gap-4 mb-4">
          <Stat label="Platform revenue" value={inr(k.data.platform_revenue_inr)} tone="text-brand-dark" hint="fees net of offers · GST excluded" />
          <Stat label="GST collected" value={inr(k.data.gst_collected_inr ?? 0)} tone="text-sky-700"
            hint={`fee GST ${inr(k.data.fee_gst_collected_inr ?? 0)} · Govt GST on work ${inr(k.data.labour_gst_collected_inr ?? 0)} (liability)`} />
          <Stat label="Launch offers given" value={inr(k.data.offers_given_inr ?? 0)} hint="first / second booking, contractor trial" />
          <Stat label="Fee wallets" value={inr(k.data.wallet_balances_inr ?? 0)} tone={k.data.cash_complaints_open ? "text-red-600" : undefined}
            hint={`${k.data.cash_complaints_open ?? 0} open "Nahi mila" complaints`} />
        </div>
      )}
      <Tabs value={tab} onChange={setTab} tabs={[{ id: "cities", label: "City fees & wages" }, { id: "trades", label: "Trade GST" }, { id: "wallets", label: "Fee wallets" }]} />
      <div className="mt-4">
        {tab === "cities" && <Cities onSaved={setToast} />}
        {tab === "trades" && <Trades onSaved={setToast} />}
        {tab === "wallets" && <Wallets />}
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
            <th className="py-2">City</th><th>State</th><th className="text-right">₹ / worker</th><th className="text-right">₹ / extra day</th>
            <th className="text-right">Unskilled</th><th className="text-right">Semi-skilled</th><th className="text-right">Skilled</th><th>Note</th><th />
          </tr></thead>
          <tbody>{d.data.map((c) => (
            <tr key={c.key} className="border-b border-stone-100 align-middle">
              <td className="py-2 font-semibold">{c.display_name} <span className="text-xs text-stone-400 font-mono">{c.key}</span></td>
              <td><input className="w-12 rounded-lg border border-stone-200 px-2 py-1" value={val(c, "sc", c.state_code)} onChange={(e) => set(c.key, "sc", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "fw", c.fee_per_worker_inr)} onChange={(e) => set(c.key, "fw", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "fd", c.fee_per_day_inr)} onChange={(e) => set(c.key, "fd", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "u", c.min_wage.unskilled)} onChange={(e) => set(c.key, "u", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "s", c.min_wage.semi_skilled)} onChange={(e) => set(c.key, "s", e.target.value)} /></td>
              <td className="text-right"><input className={input} value={val(c, "k", c.min_wage.skilled)} onChange={(e) => set(c.key, "k", e.target.value)} /></td>
              <td className="max-w-xs">{c.placeholder && <Chip tone="bg-amber-100 text-amber-800">placeholder · confirm</Chip>} <span className="text-xs text-stone-500">{c.note}</span></td>
              <td className="text-right"><Btn small disabled={!edit[c.key]} onClick={() => save(c)}>Save</Btn></td>
            </tr>
          ))}</tbody>
        </table>
      )}
      <p className="mt-3 text-xs text-stone-500">Platform fee per worker = ₹/worker + ₹/extra day × (days − 1), with 18% GST added on top. Wages are rupees per 8-hour day and
        drive the Fair Wage Shield (contractor wage offers below the floor are refused). Cities without a row use <b>default</b>.</p>
    </Card>
  );
}

function Trades({ onSaved }: { onSaved: (m: string) => void }) {
  const d = useData(() => api<TradeFlag[]>("/admin/trades"));
  const toggle = async (t: TradeFlag) => {
    try { await put(`/admin/trades/${t.trade}`, { gst_on_labour: !t.gst_on_labour }); onSaved(`${t.trade}: Govt GST on work ${!t.gst_on_labour ? "on" : "off"}`); d.reload(); }
    catch (err) { onSaved(err instanceof Error ? err.message : "Save failed"); }
  };
  return (
    <Card title="Govt GST on work (e-commerce operator, CGST s.9(5))">
      <ErrorBox msg={d.error} />
      {!d.data ? <Loading /> : (
        <table className="w-full text-sm">
          <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Trade</th><th>18% GST on the worker's charge</th><th>Note</th><th /></tr></thead>
          <tbody>{d.data.map((t) => (
            <tr key={t.trade} className="border-b border-stone-100">
              <td className="py-2 font-semibold">{tradeLabel(t.trade)}</td>
              <td>{t.gst_on_labour ? <Chip tone="bg-sky-100 text-sky-800">charged (unless the worker has a GSTIN)</Chip> : <Chip>not charged</Chip>}</td>
              <td className="text-xs text-amber-700">{t.note ?? "pending CA confirmation"}</td>
              <td className="text-right"><Btn small kind="ghost" onClick={() => toggle(t)}>{t.gst_on_labour ? "Turn off" : "Turn on"}</Btn></td>
            </tr>
          ))}</tbody>
        </table>
      )}
      <p className="mt-3 text-xs text-stone-500">The worker still receives 100% of his price; this GST is collected from the customer as its own line and paid to the
        government (a liability, never revenue). Workers who add a valid GSTIN in their profile are exempt.</p>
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

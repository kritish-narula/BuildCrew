import { useState } from "react";
import { api, fmtDate, fmtTime, inr, post } from "../api";
import { ask, Btn, Card, Chip, Empty, ErrorBox, Loading, PageHead, Pill, Stat, Tabs, Toast, useData } from "../ui";

type Row = {
  id: string; amount_inr: number; platform_fee_inr: number; worker_payout_inr: number; refund_inr: number; escrow_state: string; released_at: string | null; ref: string | null;
  locality: string; worker: string; customer: string; job_status: string; method?: string | null; paid_at?: string | null; razorpay_payment_id?: string | null;
  refund_ref?: string | null; transfer_ref?: string | null; urgent_fee_inr?: number | null; referral_discount_inr?: number | null; kind?: string;
};
type PayoutRow = { id: string; worker: string; amount_inr: number; upi: string; status: string; at: string; paid_at?: string | null; ref: string; source?: string };
type Payouts = {
  queue: { worker: string; available_inr: number; kyc_level: number }[]; history: PayoutRow[];
  summary?: Record<string, { count: number; amount_inr: number }>;
};
type Webhooks = { events: { id: string; event: string; at: string }[]; by_event: { event: string; count: number }[]; total: number };
const mono = "font-mono text-xs text-stone-500 break-all";

export default function Payments() {
  const [tab, setTab] = useState<"ledger" | "refunds" | "payouts" | "webhooks">("ledger");
  const [state, setState] = useState("");
  const [pf, setPf] = useState("");
  const [toast, setToast] = useState("");
  const ledger = useData(() => api<Row[]>("/admin/payments"));
  const payouts = useData(() => api<Payouts>("/admin/payouts"));
  const hooks = useData(() => api<Webhooks>("/admin/webhooks"));
  const all = ledger.data ?? [];
  const sum = (f: (r: Row) => boolean, k: keyof Row) => all.filter(f).reduce((s, r) => s + ((r[k] as number) || 0), 0);
  const rows = all.filter((r) => !state || r.escrow_state === state);
  const refunds = all.filter((r) => r.refund_inr > 0 || r.refund_ref);
  const hasUrgent = all.some((r) => r.urgent_fee_inr != null || r.referral_discount_inr != null);
  const failed = payouts.data?.history.filter((p) => p.status === "failed") ?? [];
  const hist = (payouts.data?.history ?? []).filter((p) => !pf || p.status === pf);

  const retry = async (p: PayoutRow) => {
    if (!(await ask(`Retry the failed ${inr(p.amount_inr)} payout to ${p.worker} (${p.upi})?`))) return;
    try { await post(`/admin/payouts/${p.id}/retry`); setToast("Payout re-sent via RazorpayX"); } catch (e) { setToast(e instanceof Error ? e.message : "Retry failed"); }
    payouts.reload();
  };

  return (
    <div>
      <PageHead title="Payments & payouts" sub="Escrow ledger (Razorpay Route), refunds, same-day payouts (RazorpayX) and webhooks" />
      <ErrorBox msg={ledger.error || payouts.error || hooks.error} />
      <div className="grid grid-cols-2 xl:grid-cols-4 gap-4 mb-4">
        <Stat label="Held in escrow" value={inr(sum((r) => r.escrow_state === "held", "amount_inr"))} tone="text-amber-700" hint={`${all.filter((r) => r.escrow_state === "held").length} jobs waiting for rating / review`} />
        <Stat label="Released to workers" value={inr(sum((r) => ["released", "split"].includes(r.escrow_state), "worker_payout_inr"))} tone="text-emerald-700" />
        <Stat label="Refunded" value={inr(sum(() => true, "refund_inr"))} hint={`${refunds.length} refunds`} />
        <Stat label="Platform revenue" value={inr(sum((r) => ["released", "split"].includes(r.escrow_state), "platform_fee_inr"))} tone="text-brand-dark" />
      </div>
      {failed.length > 0 && (
        <div className="mb-4 rounded-xl bg-red-50 text-red-700 px-4 py-3 text-sm font-semibold flex items-center justify-between">
          <span>{failed.length} payout(s) failed — {inr(failed.reduce((s, p) => s + p.amount_inr, 0))} did not reach workers.</span>
          <Btn small kind="danger" onClick={() => setTab("payouts")}>Review</Btn>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} tabs={[
        { id: "ledger", label: "Escrow ledger" }, { id: "refunds", label: `Refunds (${refunds.length})` },
        { id: "payouts", label: `Payouts${failed.length ? ` · ${failed.length} failed` : ""}` }, { id: "webhooks", label: `Webhooks${hooks.data ? ` (${hooks.data.total})` : ""}` },
      ]} />

      {tab === "ledger" && (
        <Card>
          <div className="flex gap-2 mb-3 items-center">
            <select value={state} onChange={(e) => setState(e.target.value)} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
              <option value="">All escrow states</option>{["created", "held", "released", "refunded", "split"].map((s) => <option key={s} value={s}>{s}</option>)}
            </select><span className="text-sm text-stone-500">{rows.length} payments</span>
          </div>
          {!ledger.data ? <Loading /> : (
            <table className="w-full text-sm">
              <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Job</th><th>Customer → Worker</th><th className="text-right">Charged</th><th className="text-right">Payout</th><th className="text-right">Fee</th>{hasUrgent && <th className="text-right">Urgent / referral</th>}<th className="text-right">Refund</th><th>Escrow</th><th>Released</th></tr></thead>
              <tbody>{rows.map((r) => (
                <tr key={r.id} className="border-b border-stone-100 align-top">
                  <td className="py-2.5">{r.locality} {r.kind === "refix" && <Chip tone="bg-violet-100 text-violet-800">re-fix</Chip>}<div className={mono}>{r.ref}</div>{r.razorpay_payment_id && <div className={mono}>{r.razorpay_payment_id}</div>}</td>
                  <td>{r.customer} → {r.worker}<div className="text-xs text-stone-400">{r.method ?? ""}{r.paid_at ? ` · paid ${fmtDate(r.paid_at)}` : ""}</div></td>
                  <td className="text-right tabular-nums">{inr(r.amount_inr)}</td><td className="text-right tabular-nums">{inr(r.worker_payout_inr)}</td>
                  <td className="text-right tabular-nums">{inr(r.platform_fee_inr)}</td>
                  {hasUrgent && <td className="text-right tabular-nums text-xs">{r.urgent_fee_inr != null ? `+${inr(r.urgent_fee_inr)}` : ""}{r.referral_discount_inr != null ? ` −${inr(r.referral_discount_inr)}` : ""}{r.urgent_fee_inr == null && r.referral_discount_inr == null ? "—" : ""}</td>}
                  <td className="text-right tabular-nums">{r.refund_inr ? inr(r.refund_inr) : "—"}</td>
                  <td><Pill s={r.escrow_state} /></td><td>{fmtDate(r.released_at)}</td>
                </tr>))}</tbody>
            </table>)}
        </Card>
      )}

      {tab === "refunds" && (
        <Card title="Refunds issued through Razorpay">
          {refunds.length === 0 ? <Empty>No refunds yet.</Empty> : (
            <table className="w-full text-sm">
              <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Customer</th><th>Job</th><th className="text-right">Refund</th><th>Refund ref</th><th>Original payment</th><th>Reason</th></tr></thead>
              <tbody>{refunds.map((r) => (
                <tr key={r.id} className="border-b border-stone-100 align-top">
                  <td className="py-2.5 font-semibold">{r.customer}</td><td>{r.locality}<div className="text-xs text-stone-400">{r.worker}</div></td>
                  <td className="text-right tabular-nums font-bold">{inr(r.refund_inr)}</td><td className={mono}>{r.refund_ref ?? "—"}</td><td className={mono}>{r.razorpay_payment_id ?? r.ref ?? "—"}</td>
                  <td><Pill s={r.escrow_state} />{r.escrow_state === "split" && <span className="text-xs text-stone-500"> partial</span>}</td>
                </tr>))}</tbody>
            </table>
          )}
        </Card>
      )}

      {tab === "payouts" && (
        <div className="space-y-4">
          <div className="grid grid-cols-2 xl:grid-cols-4 gap-4">
            {(["processing", "paid", "failed", "processed"] as const).map((s) => {
              const v = payouts.data?.summary?.[s];
              return <Stat key={s} label={s === "processed" ? "Manual withdrawals" : `Payouts ${s}`} value={v ? v.count : 0} tone={s === "failed" && v?.count ? "text-red-600" : undefined} hint={v ? inr(v.amount_inr) : "₹0"} />;
            })}
          </div>
          <div className="grid lg:grid-cols-2 gap-4">
            <Card title="Waiting to be withdrawn">
              {payouts.data?.queue.length === 0 && <p className="text-sm text-stone-500">Nothing waiting.</p>}
              {payouts.data?.queue.map((q) => <div key={q.worker} className="flex justify-between py-2 border-b last:border-0 border-stone-100 text-sm"><span>{q.worker} <span className="text-xs text-stone-400">KYC L{q.kyc_level}</span></span><b className="tabular-nums">{inr(q.available_inr)}</b></div>)}
              <p className="text-xs text-stone-500 mt-3">Same-day pay sends released money to the worker's UPI automatically. UPI IDs are encrypted at rest and shown masked.</p>
            </Card>
            <Card title="Payout history" action={
              <select value={pf} onChange={(e) => setPf(e.target.value)} className="rounded-lg border border-stone-300 px-2 py-1 text-xs"><option value="">All</option><option value="processing">processing</option><option value="paid">paid</option><option value="failed">failed</option><option value="processed">withdrawals</option></select>}>
              {hist.length === 0 && <Empty>No payouts.</Empty>}
              {hist.map((p) => (
                <div key={p.id} className="flex justify-between items-center py-2 border-b last:border-0 border-stone-100 text-sm">
                  <span>{p.worker}<div className="text-xs text-stone-400">{p.upi} · {p.source === "auto" ? "same-day" : "withdrawal"} · {fmtTime(p.at)}</div><div className={mono}>{p.ref}</div></span>
                  <span className="text-right"><b className="tabular-nums">{inr(p.amount_inr)}</b><div className="flex gap-2 items-center justify-end"><Pill s={p.status} />{p.status === "failed" && <Btn small onClick={() => retry(p)}>Retry</Btn>}</div></span>
                </div>))}
            </Card>
          </div>
        </div>
      )}

      {tab === "webhooks" && (
        <div className="grid lg:grid-cols-3 gap-4">
          <Card title="By event type">
            {hooks.data?.by_event.length === 0 && <Empty>No webhooks received.</Empty>}
            {hooks.data?.by_event.map((e) => <div key={e.event} className="flex justify-between py-1.5 text-sm"><code>{e.event}</code><b className="tabular-nums">{e.count}</b></div>)}
            <p className="text-xs text-stone-500 mt-3">Razorpay delivers at-least-once; the event id is the idempotency key, so a duplicate never double-credits.</p>
          </Card>
          <Card title="Recent events" className="lg:col-span-2">
            {!hooks.data ? <Loading /> : hooks.data.events.length === 0 ? <Empty>No webhooks received yet.</Empty> : (
              <table className="w-full text-sm"><thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Received</th><th>Event</th><th>Event id</th></tr></thead>
                <tbody>{hooks.data.events.map((e) => <tr key={e.id} className="border-b border-stone-100"><td className="py-2 whitespace-nowrap">{fmtTime(e.at)}</td><td><code>{e.event}</code></td><td className={mono}>{e.id}</td></tr>)}</tbody></table>
            )}
          </Card>
        </div>
      )}
      <Toast msg={toast} onDone={() => setToast("")} />
    </div>
  );
}

import { useState } from "react";
import { api, fmtTime, inr, post, type PoliceRow, type WorkerRow } from "../api";
import { ask, Avatar, Btn, CallLink, Card, Chip, Drawer, Empty, ErrorBox, Fact, label, Loading, PageHead, Photo, Pill, Stars, Toast, TRADES, tradeLabel, useData } from "../ui";

type PayoutRow = { id: string; amount_inr: number; upi: string; status: string; source?: string; at: string; paid_at?: string | null; ref?: string | null };
type WorkerDetail = WorkerRow & {
  level_card: { code: string; index: number; jobs: number; rating: number; refix_rate: number; refixes: number; next: { code: string; min_jobs: number; min_rating: number } | null; needs: { kind: string; need: number }[]; progress: number };
  streak: { weeks: number; alive_this_week: boolean };
  warranty: { refixes: number; jobs: number; rate: number };
  balance: { available_inr: number; held_inr: number; paid_out_inr: number; total_earned_inr: number };
  suspension_history: { action: string; at: string; reason: string | null }[];
  payouts: PayoutRow[];
  hires: { assignment_id: string; job_id: string; kind: string; locality: string; completed_at: string | null; released_at: string | null; release_reason: string | null }[];
};
const LEVELS: Record<string, string> = { helper: "Helper", semi_skilled: "Semi-skilled", skilled: "Skilled", master: "Master" };
const lvl = (c?: string) => (c ? LEVELS[c] ?? c.replaceAll("_", " ") : "—");

export default function Workers() {
  const [tab, setTab] = useState<"kyc" | "police" | "all">("kyc");
  const [f, setF] = useState({ trade: "", kyc: "", min_rating: "", q: "", suspended: "" });
  const [toast, setToast] = useState("");
  const [open, setOpen] = useState<string | null>(null);
  const detail = useData(() => (open ? api<WorkerDetail>(`/admin/workers/${open}`) : Promise.resolve(null)), [open]);
  const queue = useData(() => api<WorkerRow[]>("/admin/kyc-queue"));
  const police = useData(() => api<PoliceRow[]>("/admin/police-queue?status=all"));
  const qs = new URLSearchParams(Object.entries(f).filter(([, v]) => v) as [string, string][]).toString();
  const list = useData(() => api<WorkerRow[]>(`/admin/workers${qs ? "?" + qs : ""}`), [qs]);

  const decide = async (w: WorkerRow, approve: boolean) => {
    const note = approve ? undefined : await ask("Reason for rejecting (shown to the worker):", "Photo not clear");
    if (!approve && note === null) return;
    await post(`/admin/workers/${w.id}/kyc`, { approve, note });
    setToast(`${w.name}: KYC ${approve ? "approved" : "rejected"}`);
    queue.reload(); list.reload();
  };
  const decidePolice = async (w: PoliceRow, approve: boolean) => {
    const note = approve ? undefined : await ask("Reason for rejecting (shown to the worker):", "Address could not be matched");
    if (!approve && note === null) return;
    await post(`/admin/workers/${w.id}/police`, { approve, note });
    setToast(`${w.name}: police check ${approve ? "verified" : "rejected"}`);
    police.reload();
  };
  const suspend = async (w: WorkerRow) => {
    const reason = w.suspended ? "" : (await ask(`Suspend ${w.name}? Reason (no-show, fraud…):`, "")) ?? "";
    if (!w.suspended && !reason) return;
    await post(`/admin/workers/${w.id}/suspend`, { suspend: !w.suspended, reason });
    setToast(`${w.name} ${w.suspended ? "reinstated" : "suspended"}`);
    list.reload(); detail.reload();
  };
  const retry = async (p: PayoutRow) => {
    if (!(await ask(`Retry the failed ${inr(p.amount_inr)} payout to ${p.upi}?`))) return;
    await post(`/admin/payouts/${p.id}/retry`);
    setToast("Payout re-sent"); detail.reload();
  };

  return (
    <div>
      <PageHead title="Workers & KYC" sub="Approve documents, find workers, suspend for no-shows or fraud" />
      <div className="flex gap-2 mb-4">
        {(["kyc", "police", "all"] as const).map((t) => (
          <button key={t} onClick={() => setTab(t)} className={`rounded-xl px-4 py-2 text-sm font-bold ${tab === t ? "bg-stone-900 text-white" : "bg-white border border-stone-200"}`}>
            {t === "kyc" ? `KYC queue${queue.data ? ` (${queue.data.length})` : ""}` : t === "police" ? `Police check${police.data ? ` (${police.data.filter((w) => w.police_status === "pending").length})` : ""}` : "Directory"}
          </button>
        ))}
      </div>
      {tab === "kyc" ? (
        <div className="space-y-4">
          <ErrorBox msg={queue.error} />
          {!queue.data ? <Loading /> : queue.data.length === 0 ? <Card><p className="text-stone-500">Nothing to review. 🎉</p></Card> : queue.data.map((w) => (
            <Card key={w.id}>
              <div className="flex gap-5">
                <Photo src={w.doc_url} label="ID document" className="w-72 h-44 object-cover rounded-xl bg-stone-100 border" />
                <div className="flex-1">
                  <div className="flex items-center gap-3">
                    <Avatar name={w.name} src={w.selfie} size="size-12" />
                    <div>
                      <div className="font-extrabold text-lg">{w.name}</div>
                      <div className="text-sm text-stone-500">{w.phone} · {w.trades.map(tradeLabel).join(", ")}</div>
                    </div>
                  </div>
                  <div className="mt-3 grid grid-cols-3 gap-3 text-sm">
                    <div><div className="text-stone-500">Document</div><div className="font-bold uppercase">{w.doc_type ?? "aadhaar"}</div></div>
                    <div><div className="text-stone-500">Earned so far</div><div className="font-bold">{inr(w.earned_inr)}</div></div>
                    <div><div className="text-stone-500">Rating</div><Stars v={w.rating} /></div>
                  </div>
                  <p className="mt-3 text-xs text-stone-500">Only the verification result is stored — never the Aadhaar/PAN number.</p>
                  <div className="mt-4 flex gap-2"><Btn kind="ok" onClick={() => decide(w, true)}>Approve</Btn><Btn kind="ghost" onClick={() => decide(w, false)}>Reject</Btn></div>
                </div>
              </div>
            </Card>
          ))}
        </div>
      ) : tab === "police" ? (
        <Card title="Police verification requests">
          <ErrorBox msg={police.error} />
          {!police.data ? <Loading /> : police.data.length === 0 ? <p className="text-stone-500">No requests yet.</p> : (
            <table className="w-full text-sm">
              <thead><tr className="text-left text-stone-500"><th className="py-2">Worker</th><th>Trades</th><th>Requested</th><th>Status</th><th /></tr></thead>
              <tbody>
                {police.data.map((w) => (
                  <tr key={w.id} className="border-t border-stone-100">
                    <td className="py-2"><div className="font-bold">{w.name}</div><div className="text-xs text-stone-500">{w.phone} · {w.city} · KYC L{w.kyc_level}</div></td>
                    <td>{w.trades.map(tradeLabel).join(", ")}</td>
                    <td>{fmtTime(w.requested_at)}</td>
                    <td><Pill s={w.police_status === "verified" ? "approved" : w.police_status === "rejected" ? "rejected" : "assigned"}>{w.police_status}</Pill>{w.note ? <div className="text-xs text-stone-500">{w.note}</div> : null}</td>
                    <td className="text-right">{w.police_status === "pending" ? <div className="flex gap-2 justify-end"><Btn kind="ok" onClick={() => decidePolice(w, true)}>Verify</Btn><Btn kind="ghost" onClick={() => decidePolice(w, false)}>Reject</Btn></div> : null}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </Card>
      ) : (
        <Card>
          <div className="flex flex-wrap gap-2 mb-4">
            <input placeholder="Search name / phone" value={f.q} onChange={(e) => setF({ ...f, q: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm w-56" />
            <select value={f.trade} onChange={(e) => setF({ ...f, trade: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
              <option value="">All trades</option>{TRADES.map((t) => <option key={t} value={t}>{tradeLabel(t)}</option>)}
            </select>
            <select value={f.kyc} onChange={(e) => setF({ ...f, kyc: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
              <option value="">Any KYC</option><option value="0">L0 · phone</option><option value="1">L1 · UPI</option><option value="2">L2 · ID</option>
            </select>
            <select value={f.min_rating} onChange={(e) => setF({ ...f, min_rating: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
              <option value="">Any rating</option><option value="4">4★+</option><option value="4.5">4.5★+</option>
            </select>
            <select value={f.suspended} onChange={(e) => setF({ ...f, suspended: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
              <option value="">Active + suspended</option><option value="false">Active</option><option value="true">Suspended</option>
            </select>
          </div>
          <ErrorBox msg={list.error} />
          {!list.data ? <Loading /> : (
            <table className="w-full text-sm">
              <thead><tr className="text-left text-stone-500 border-b">
                <th className="py-2">Worker</th><th>Trades</th><th>Rating</th><th>Jobs</th><th>KYC</th><th>eShram</th><th>Earned</th><th>Status</th><th />
              </tr></thead>
              <tbody>{list.data.map((w) => (
                <tr key={w.id} onClick={() => setOpen(w.id)} className="border-b border-stone-100 hover:bg-stone-50 cursor-pointer">
                  <td className="py-2.5"><div className="flex items-center gap-2"><Avatar name={w.name} src={w.selfie} /><div><div className="font-bold">{w.name}</div><div className="text-xs text-stone-500">{w.phone} · {w.completed_jobs} jobs</div></div></div></td>
                  <td>{w.trades.map(tradeLabel).join(", ")}</td>
                  <td><Stars v={w.rating} /> <span className="text-stone-400">({w.rating_count})</span></td>
                  <td>{lvl(w.level)}</td>
                  <td className="tabular-nums">{w.streak_weeks ? `🔥 ${w.streak_weeks}w` : "—"}</td>
                  <td className={`tabular-nums ${(w.refix_rate ?? 0) >= 0.15 ? "text-red-600 font-bold" : ""}`}>{w.refix_rate != null ? `${Math.round(w.refix_rate * 100)}%` : "—"}</td>
                  <td><Pill s={w.kyc_level === 2 ? "approved" : w.kyc_level === 1 ? "assigned" : "not_submitted"}>L{w.kyc_level}</Pill>{w.eshram && <span className="ml-1 text-xs text-stone-400">eShram</span>}</td>
                  <td className="tabular-nums">{inr(w.earned_inr)}</td>
                  <td>{w.suspended ? <Pill s="disputed">suspended</Pill> : w.online ? <Pill s="accepted">online</Pill> : <Pill s="cancelled">offline</Pill>}
                    {w.strikes > 0 && <span className="ml-1 text-xs text-red-600 font-bold">{w.strikes}⚠</span>}</td>
                  <td className="text-right" onClick={(x) => x.stopPropagation()}><Btn small kind={w.suspended ? "ok" : "ghost"} onClick={() => suspend(w)}>{w.suspended ? "Reinstate" : "Suspend"}</Btn></td>
                </tr>
              ))}</tbody>
            </table>
          )}
        </Card>
      )}
      <Drawer open={!!open} onClose={() => setOpen(null)} title={detail.data ? detail.data.name : "Worker"}>
        {detail.error && <ErrorBox msg={detail.error} />}
        {!detail.data ? <Loading /> : <WorkerPanel w={detail.data} onSuspend={() => suspend(detail.data!)} onRetry={retry} />}
      </Drawer>
      <Toast msg={toast} onDone={() => setToast("")} />
    </div>
  );
}

function WorkerPanel({ w, onSuspend, onRetry }: { w: WorkerDetail; onSuspend: () => void; onRetry: (p: PayoutRow) => void }) {
  const lc = w.level_card;
  const failed = w.payouts.filter((p) => p.status === "failed").length;
  return (
    <>
      <Card>
        <div className="flex items-center gap-4">
          <Avatar name={w.name} src={w.selfie} size="size-14" />
          <div className="flex-1">
            <div className="font-extrabold text-lg">{w.name} {w.suspended && <Pill s="disputed">suspended</Pill>}</div>
            <div className="text-sm text-stone-500">{w.phone} · {w.city} · {w.trades.map(tradeLabel).join(", ")}</div>
            <div className="mt-1 flex gap-1 flex-wrap"><Stars v={w.rating} /> <Chip>KYC L{w.kyc_level}</Chip>{w.police_status === "verified" && <Chip tone="bg-emerald-100 text-emerald-800">🛡 police verified</Chip>}{w.availability && <Chip tone="bg-sky-100 text-sky-800">{w.availability}</Chip>}</div>
          </div>
          <div className="flex flex-col gap-2 items-end"><CallLink phone={w.phone} label="Call worker" /><Btn small kind={w.suspended ? "ok" : "danger"} onClick={onSuspend}>{w.suspended ? "Reinstate" : "Suspend…"}</Btn></div>
        </div>
      </Card>
      <div className="grid grid-cols-3 gap-4">
        <Card title="Level">
          <div className="text-xl font-extrabold">{lvl(lc.code)}</div>
          <div className="mt-2 h-2 rounded-full bg-stone-100"><div className="h-full rounded-full bg-brand" style={{ width: `${Math.round(lc.progress * 100)}%` }} /></div>
          <p className="text-xs text-stone-500 mt-1">{lc.next ? `Next: ${lvl(lc.next.code)} (${lc.next.min_jobs} jobs, ${lc.next.min_rating}★)` : "Top level"}</p>
        </Card>
        <Card title="Weekly streak"><div className="text-xl font-extrabold">🔥 {w.streak.weeks} week{w.streak.weeks === 1 ? "" : "s"}</div><p className="text-xs text-stone-500 mt-1">{w.streak.alive_this_week ? "This week already counts" : "No job finished yet this week"}</p></Card>
        <Card title="Warranty re-fixes"><div className={`text-xl font-extrabold ${w.warranty.rate >= 0.15 ? "text-red-600" : ""}`}>{Math.round(w.warranty.rate * 100)}%</div><p className="text-xs text-stone-500 mt-1">{w.warranty.refixes} re-fixes in {w.warranty.jobs} jobs</p></Card>
      </div>
      <Card title="Strikes & suspension">
        <div className="text-sm mb-2">Strikes: <b className={w.strikes ? "text-red-600" : ""}>{w.strikes}</b> / 3 (auto-suspend at 3)</div>
        {w.suspension_history.length === 0 ? <Empty>No suspensions on record.</Empty> : w.suspension_history.map((h, i) => (
          <div key={i} className="flex justify-between text-sm py-1 border-t border-stone-100"><span><b>{h.action === "worker.reinstated" ? "Reinstated" : h.action === "worker.auto_suspended" ? "Auto-suspended (3 strikes)" : "Suspended"}</b>{h.reason && <span className="text-stone-500"> — {h.reason}</span>}</span><span className="text-stone-500">{fmtTime(h.at)}</span></div>
        ))}
      </Card>
      <Card title="Earnings & payouts">
        <div className="grid grid-cols-4 gap-3 text-sm mb-3">
          <Fact label="Lifetime">{inr(w.earned_inr)}</Fact><Fact label="Available">{inr(w.balance.available_inr)}</Fact><Fact label="In escrow">{inr(w.balance.held_inr)}</Fact><Fact label="Paid out">{inr(w.balance.paid_out_inr)}</Fact>
        </div>
        {failed > 0 && <p className="text-sm rounded-lg bg-red-50 text-red-700 px-3 py-2 mb-2">{failed} failed payout(s) — money is back in the worker's balance. Retry to send it again.</p>}
        {w.payouts.length === 0 ? <Empty>No payouts yet.</Empty> : w.payouts.map((p) => (
          <div key={p.id} className="flex items-center justify-between py-2 border-t border-stone-100 text-sm">
            <div><b className="tabular-nums">{inr(p.amount_inr)}</b> <span className="text-xs text-stone-400">{p.upi} · {p.source === "auto" ? "same-day" : "withdrawal"} · {fmtTime(p.at)}</span></div>
            <div className="flex items-center gap-2"><Pill s={p.status} />{p.status === "failed" && <Btn small kind="primary" onClick={() => onRetry(p)}>Retry</Btn>}</div>
          </div>
        ))}
      </Card>
      <Card title="Recent hires">
        {w.hires.length === 0 ? <Empty>No hires yet.</Empty> : w.hires.map((h) => (
          <div key={h.assignment_id} className="flex justify-between text-sm py-1.5 border-t first:border-0 border-stone-100">
            <span>{h.locality} {h.kind === "refix" && <Chip tone="bg-violet-100 text-violet-800">re-fix</Chip>}</span>
            {h.released_at ? <Chip tone="bg-red-100 text-red-700">{label(h.release_reason ?? "cancelled")}</Chip> : h.completed_at ? <span className="text-stone-500">done {fmtTime(h.completed_at)}</span> : <Pill s="in_progress">active</Pill>}
          </div>
        ))}
      </Card>
    </>
  );
}

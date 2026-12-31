import { useEffect, useState } from "react";
import { api, fmtTime, inr, post, type BalanceView, type Payment, type TimelineEvent, type WorkItem } from "../api";
import { ageText, ask, Avatar, Btn, CallLink, Card, Chip, Drawer, Empty, ErrorBox, Fact, label, Loading, PageHead, Photo, PhotoRow, Pill, Stars, Tabs, Toast, tradeLabel, Urgent, useData } from "../ui";

type DisputeRow = {
  id: string; status: string; reason: string; created_at: string; age_hours?: number; raised_by: string; job_id: string; locality: string; worker: string; customer: string;
  amount_inr: number; resolution: string | null; escrow_state?: string | null; kind?: string; urgent?: boolean;
  dispute_kind?: string; cash_payment?: boolean; balance?: BalanceView | null; refix?: RefixInfo | null;
};
/** Re-fix escalation (dispute_kind "refix"): why support got it. */
type RefixInfo = { state: string | null; escalation: string | null; decline_reason: string | null; problem: string | null; requested_at: string | null; rounds: number; released: boolean; trades: string[] };
type Candidate = { id: string; name: string; rating: number; rating_count: number; km: number | null; refix_declines: number };

const ESCALATION: Record<string, string> = {
  declined: "worker said he can't do it", no_response: "worker did not answer in 24 h", too_many_rounds: "no time agreed after 3 proposals",
  no_show: "worker did not come at the agreed time", window_passed: "no visit inside the 3-day window",
};
const DECLINE: Record<string, string> = { busy: "busy", unwell: "unwell", too_far: "too far", other: "other reason" };
const refixLabel = (r?: RefixInfo | null) => (r?.escalation ? ESCALATION[r.escalation] ?? r.escalation : "re-fix");
type Rate = { is_auto?: boolean; overall: number; quality?: number | null; timeliness?: number | null; behaviour?: number | null; value_for_money?: number | null; clarity?: number | null; timely_payment?: number | null; comment: string | null };
type Evidence = DisputeRow & {
  job: { work_items: WorkItem[]; address: string; trades: string[] };
  assignment: { price_inr: number; payment: Payment; balance?: BalanceView | null; attendance: { in: string; out: string | null; offline: boolean; geofence_ok: boolean; selfie?: string | null }[]; started_at: string | null; completed_at: string | null };
  customer: { name: string; phone: string; rating: number | null; ratings: { overall: number; comment: string | null }[] };
  worker: { name: string; phone: string; rating: number; rating_count: number; strikes: number; selfie?: string | null; breakdown: Record<string, number> };
  chat: { from: string; body: string; at: string }[];
  resolved_at?: string | null;
  evidence?: {
    before_photos: (string | null)[]; proof_photos: (string | null)[]; worker_note: string | null;
    sendbacks: { at: string; reasons: string[]; note: string | null; photos: (string | null)[] }[];
    timeline: TimelineEvent[]; ratings: Record<string, Rate>;
  };
  payment?: Payment | null;
};

/** One-tap messages ops send to a party (copied or opened in the SMS app). {name} is replaced per recipient. */
const TEMPLATES: { id: string; label: string; to: "customer" | "worker"; text: string }[] = [
  { id: "c_ack", label: "Customer: we are reviewing", to: "customer", text: "Hi {name}, this is BuildCrew support. We have your complaint and are reviewing the photos and chat. Your payment stays safe in escrow. We will update you within 24 hours." },
  { id: "c_photo", label: "Customer: need more photos", to: "customer", text: "Hi {name}, to settle your complaint please send 2-3 clear photos of the problem (close-up and wide) on this number or in the BuildCrew app." },
  { id: "w_call", label: "Worker: call us back", to: "worker", text: "Hi {name}, the customer has reported a problem with your job. Please call BuildCrew support today so we can hear your side. Payment is on hold until then." },
  { id: "w_revisit", label: "Worker: please re-visit", to: "worker", text: "Hi {name}, the customer is not happy with the work. Please visit the site and fix it (free re-fix). Reply here with the time you will go." },
  { id: "w_strike", label: "Worker: warning", to: "worker", text: "Hi {name}, this is a warning from BuildCrew. Not answering the customer or not showing up gives a strike; 3 strikes suspends your account." },
];

/** Photos + text + the customer's AUDIO with an inline player, transcript side by side,
 *  and moderation (flag / mute from worker feed — the file is retained for the audit log). */
export function WorkItemEvidence({ wi, onChanged }: { wi: WorkItem; onChanged?: () => void }) {
  const moderate = async (body: { flagged?: boolean; muted?: boolean }) => { await post(`/admin/work-items/${wi.id}/audio`, body); onChanged?.(); };
  return (
    <Card title={<span>Work {wi.index} · {tradeLabel(wi.trade)}</span>}>
      {wi.photos.length > 0 && (
        <div className="flex gap-2 overflow-x-auto mb-3">
          {wi.photos.map((p) => <Photo key={p} src={p} />)}
        </div>
      )}
      {wi.text && <p className="text-[15px] leading-relaxed">{wi.text}</p>}
      {wi.audio && (
        <div className="mt-3 grid md:grid-cols-2 gap-3">
          <div className="rounded-xl bg-orange-50 border border-orange-100 p-3">
            <div className="text-xs font-bold text-orange-800 mb-2">🔊 Customer voice note · {wi.audio.duration_sec}s · {wi.audio.size_kb} KB
              {wi.audio.flagged && <span className="ml-2 text-red-600">FLAGGED</span>}{wi.audio.muted && <span className="ml-2 text-stone-600">MUTED IN FEED</span>}</div>
            <audio controls preload="none" src={wi.audio.url} className="w-full" />
            <div className="mt-2 flex gap-2">
              <Btn small kind="ghost" onClick={() => moderate({ flagged: !wi.audio!.flagged })}>{wi.audio.flagged ? "Unflag" : "Flag"}</Btn>
              <Btn small kind="ghost" onClick={() => moderate({ muted: !wi.audio!.muted })}>{wi.audio.muted ? "Unmute in feed" : "Mute from worker feed"}</Btn>
            </div>
          </div>
          <div className="rounded-xl bg-stone-50 border border-stone-200 p-3">
            <div className="text-xs font-bold text-stone-500 mb-1">Auto-transcript (customer-reviewed)</div>
            <p className="text-[15px] leading-relaxed">{wi.transcript ?? "—"}</p>
          </div>
        </div>
      )}
    </Card>
  );
}

function Timeline({ events }: { events: TimelineEvent[] }) {
  if (!events.length) return <Empty>No events recorded.</Empty>;
  const tone: Record<string, string> = { rework_requested: "bg-amber-500", disputed: "bg-red-500", dispute_resolved: "bg-emerald-500", confirmed: "bg-emerald-500", worker_done: "bg-sky-500", released: "bg-stone-500" };
  return (
    <ol className="relative border-l-2 border-stone-200 ml-2 space-y-4">
      {events.map((e, i) => (
        <li key={i} className="ml-4">
          <i className={`absolute -left-[7px] mt-1.5 size-3 rounded-full ring-2 ring-white ${tone[e.kind] ?? "bg-stone-400"}`} />
          <div className="text-sm"><b>{label(e.kind)}</b> <Chip>{e.by}</Chip> <span className="text-xs text-stone-500">{fmtTime(e.at)}</span></div>
          {e.reasons?.length > 0 && <div className="mt-1 flex flex-wrap gap-1">{e.reasons.map((r) => <Chip key={r} tone="bg-amber-100 text-amber-800">{label(r)}</Chip>)}</div>}
          {e.note && <p className="text-sm text-stone-700 mt-1">“{e.note}”</p>}
          {e.photos?.length > 0 && <div className="mt-2"><PhotoRow photos={e.photos} /></div>}
        </li>
      ))}
    </ol>
  );
}

function RatingCard({ title, r }: { title: string; r?: Rate }) {
  if (!r) return <Card title={title}><Empty>Not rated yet.</Empty></Card>;
  const parts = ["quality", "timeliness", "behaviour", "value_for_money", "clarity", "timely_payment"] as const;
  return (
    <Card title={title}>
      <div className="flex items-center gap-2"><Stars v={r.overall} />{r.is_auto && <Chip>auto · neutral</Chip>}</div>
      <div className="mt-2 grid grid-cols-2 gap-x-3 text-xs">
        {parts.filter((k) => r[k] != null).map((k) => <div key={k} className="flex justify-between"><span className="text-stone-500">{k.replaceAll("_", " ")}</span><b>{r[k]}</b></div>)}
      </div>
      {r.comment && <p className="text-sm mt-2">“{r.comment}”</p>}
    </Card>
  );
}

/** Escrow math mirrors the server: worker gets pct% of their payout; the platform fee is kept only if the worker gets something. */
function splitPreview(p: Payment, pct: number) {
  const worker = Math.floor((p.worker_payout_inr * pct) / 100);
  const fee = pct > 0 ? p.platform_fee_inr : 0;
  return { worker, fee, refund: pct >= 100 ? 0 : Math.max(0, p.amount_inr - worker - fee) };
}

export default function Disputes() {
  const [open, setOpen] = useState<string | null>(null);
  const [f, setF] = useState({ status: "open", age: "", amount: "" });
  const qs = new URLSearchParams({
    status: f.status,
    ...(f.age ? { older_than_hours: f.age } : {}),
    ...(f.amount === "lt2" ? { max_amount: "2000" } : f.amount === "2to5" ? { min_amount: "2000", max_amount: "5000" } : f.amount === "gt5" ? { min_amount: "5000" } : {}),
  }).toString();
  const list = useData(() => api<DisputeRow[]>(`/admin/disputes?${qs}`), [qs]);
  const [toast, setToast] = useState("");
  const rows = list.data ?? [];
  const oldest = rows.filter((d) => d.status !== "resolved").reduce((m, d) => Math.max(m, d.age_hours ?? 0), 0);

  return (
    <div>
      <PageHead title="Disputes" sub="Review all evidence, then release, refund or split the escrow" />
      <div className="grid sm:grid-cols-3 gap-3 mb-4">
        <div className="rounded-2xl bg-white border border-stone-200 p-4"><div className="text-xs text-stone-500 font-semibold">Showing</div><div className="text-2xl font-extrabold">{rows.length}</div></div>
        <div className="rounded-2xl bg-white border border-stone-200 p-4"><div className="text-xs text-stone-500 font-semibold">Money frozen</div><div className="text-2xl font-extrabold">{inr(rows.filter((d) => d.status !== "resolved").reduce((s, d) => s + d.amount_inr, 0))}</div></div>
        <div className="rounded-2xl bg-white border border-stone-200 p-4"><div className="text-xs text-stone-500 font-semibold">Oldest open</div><div className={`text-2xl font-extrabold ${oldest > 48 ? "text-red-600" : ""}`}>{oldest ? ageText(oldest) : "—"}</div></div>
      </div>
      <div className="flex flex-wrap gap-2 mb-4 items-center">
        <Tabs value={f.status} onChange={(status) => setF({ ...f, status })} tabs={[{ id: "open", label: "Open" }, { id: "resolved", label: "Resolved" }, { id: "all", label: "All" }]} />
        <select value={f.age} onChange={(e) => setF({ ...f, age: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm mb-4">
          <option value="">Any age</option><option value="24">Older than 24h</option><option value="48">Older than 48h</option><option value="120">Older than 5 days</option>
        </select>
        <select value={f.amount} onChange={(e) => setF({ ...f, amount: e.target.value })} className="rounded-xl border border-stone-300 px-3 py-2 text-sm mb-4">
          <option value="">Any amount</option><option value="lt2">Under ₹2,000</option><option value="2to5">₹2,000 – ₹5,000</option><option value="gt5">Over ₹5,000</option>
        </select>
      </div>
      <Card>
        <ErrorBox msg={list.error} />
        {!list.data ? <Loading /> : rows.length === 0 ? <p className="text-stone-500">No disputes match.</p> : (
          <table className="w-full text-sm">
            <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Raised</th><th>Age</th><th>Reason</th><th>Customer → Worker</th><th>Escrow</th><th>Status</th></tr></thead>
            <tbody>{rows.map((d) => (
              <tr key={d.id} onClick={() => setOpen(d.id)} className="border-b border-stone-100 hover:bg-stone-50 cursor-pointer">
                <td className="py-3 whitespace-nowrap">{fmtTime(d.created_at)}</td>
                <td className={`whitespace-nowrap font-bold tabular-nums ${d.status !== "resolved" && (d.age_hours ?? 0) > 48 ? "text-red-600" : ""}`}>{d.age_hours != null ? ageText(d.age_hours) : "—"}</td>
                <td className="max-w-md truncate">{d.urgent && <Urgent />} {d.kind === "team" && <Chip tone="bg-indigo-100 text-indigo-800">team</Chip>} {d.dispute_kind === "cash_unpaid" && <Chip tone="bg-red-100 text-red-700">cash wage: Nahi mila</Chip>} {d.dispute_kind === "balance_unpaid" && <Chip tone="bg-red-100 text-red-700">direct balance: Nahi mila</Chip>} {d.dispute_kind === "refix" && <Chip tone="bg-violet-100 text-violet-800">re-fix: {refixLabel(d.refix)}</Chip>} {d.reason}</td>
                <td>{d.customer} → {d.worker}<div className="text-xs text-stone-400">{d.locality}</div></td>
                <td className="tabular-nums font-bold">{inr(d.amount_inr)}</td>
                <td><Pill s={d.status} /></td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </Card>
      {open && <DisputeDrawer id={open} onClose={() => setOpen(null)} onChanged={(m) => { setToast(m); list.reload(); }} />}
      <Toast msg={toast} onDone={() => setToast("")} />
    </div>
  );
}

function DisputeDrawer({ id, onClose, onChanged }: { id: string; onClose: () => void; onChanged: (msg: string) => void }) {
  const ev = useData(() => api<Evidence>(`/admin/disputes/${id}`), [id]);
  const [share, setShare] = useState(50);
  const [penalise, setPenalise] = useState(false);
  const [note, setNote] = useState("");
  const [tpl, setTpl] = useState(TEMPLATES[0].id);
  const [msg, setMsg] = useState(TEMPLATES[0].text);
  const [copied, setCopied] = useState(false);
  const e = ev.data;
  const pay = e?.payment ?? e?.assignment.payment ?? null;
  const pv = pay ? splitPreview(pay, share) : null;
  const t = TEMPLATES.find((x) => x.id === tpl)!;
  const person = e ? (t.to === "customer" ? e.customer : e.worker) : null;
  const first = person?.name.split(" ")[0] ?? "";
  const text = msg;
  // the textarea holds the finished text for the chosen template + recipient (editable before sending)
  useEffect(() => { setMsg(TEMPLATES.find((x) => x.id === tpl)!.text.replaceAll("{name}", first)); setCopied(false); }, [tpl, first]);
  const pickTemplate = (tid: string) => setTpl(tid);
  const copy = async () => { try { await navigator.clipboard.writeText(text); setCopied(true); } catch { setCopied(false); } };

  const bal = e?.assignment.balance ?? null;
  const isBalance = e?.dispute_kind === "balance_unpaid";
  const resolveBalance = async (release: boolean) => {
    const what = release ? `release the held advance ${inr(bal?.advance_inr)} to the worker` : `refund the held advance ${inr(bal?.advance_inr)} (+ its Govt GST on work) to the customer`;
    if (!(await ask(`Confirm: ${what}? BuildCrew keeps its visiting + platform fee. This cannot be undone.`))) return;
    try {
      await post(`/admin/disputes/${id}/resolve`, { worker_share_pct: release ? 100 : 0, penalise: false, note });
      onChanged(release ? "Advance released to the worker" : "Advance refunded to the customer"); ev.reload();
    } catch (x) { onChanged(x instanceof Error ? x.message : "Could not resolve"); }
  };

  const resolve = async () => {
    const what = share >= 100 ? "release the full payment to the worker" : share === 0 ? "refund the customer in full" : `split: worker ${share}% (${inr(pv!.worker)}), customer refund ${inr(pv!.refund)}`;
    if (!(await ask(`Confirm: ${what}${penalise ? " and add a strike to the worker" : ""}? This cannot be undone.`))) return;
    try {
      await post(`/admin/disputes/${id}/resolve`, { worker_share_pct: share, penalise, note });
      onChanged("Dispute resolved"); ev.reload();
    } catch (x) { onChanged(x instanceof Error ? x.message : "Could not resolve"); }
  };

  return (
    <Drawer open onClose={onClose} title={e ? `Dispute · ${e.locality ?? e.job.address}` : "Dispute"}>
      {ev.error && <ErrorBox msg={ev.error} />}
      {!e ? <Loading /> : (
        <>
          <Card>
            <div className="flex items-start justify-between gap-4">
              <div>
                <div className="text-xs font-bold text-stone-500">Raised by {e.raised_by} · {fmtTime(e.created_at)}{e.age_hours != null && ` · open ${ageText(e.age_hours)}`}</div>
                <p className="mt-1 text-[15px]">{e.reason}</p>
                <div className="mt-2 flex gap-2 flex-wrap">{e.urgent && <Urgent />}{e.job && <Chip>{[...new Set(e.job.trades)].map(tradeLabel).join(", ")}</Chip>}</div>
              </div>
              <Pill s={e.status} />
            </div>
            {e.resolution && <p className="mt-3 text-sm rounded-lg bg-emerald-50 text-emerald-800 px-3 py-2">Resolution: {e.resolution}</p>}
            <div className="mt-4 flex flex-wrap gap-2 items-center border-t border-stone-100 pt-3">
              <CallLink phone={e.customer.phone} label={`Call customer · ${e.customer.name}`} />
              <CallLink phone={e.worker.phone} label={`Call worker · ${e.worker.name}`} />
            </div>
          </Card>

          <div className="grid grid-cols-2 gap-4">
            <Card title="Customer">
              <div className="flex items-center gap-3"><Avatar name={e.customer.name} /><div><div className="font-bold">{e.customer.name}</div><div className="text-sm text-stone-500">{e.customer.phone}</div></div></div>
              <div className="mt-2 text-sm">As rated by workers: <Stars v={e.customer.rating ?? 0} /></div>
              {e.customer.ratings.map((r, i) => <div key={i} className="text-xs text-stone-500 mt-1">★{r.overall} {r.comment && `“${r.comment}”`}</div>)}
            </Card>
            <Card title="Worker">
              <div className="flex items-center gap-3"><Avatar name={e.worker.name} src={e.worker.selfie} /><div><div className="font-bold">{e.worker.name} <Stars v={e.worker.rating} /></div><div className="text-sm text-stone-500">{e.worker.phone} · strikes: {e.worker.strikes}</div></div></div>
              <div className="mt-2 grid grid-cols-2 gap-x-3 text-xs">
                {Object.entries(e.worker.breakdown).filter(([k]) => !["overall", "count"].includes(k)).map(([k, v]) => <div key={k} className="flex justify-between"><span className="text-stone-500">{k.replaceAll("_", " ")}</span><b>{Number(v).toFixed(1)}</b></div>)}
              </div>
            </Card>
          </div>

          <div className="grid grid-cols-2 gap-4">
            <Card title="BEFORE · customer's job photos">
              <PhotoRow photos={e.evidence?.before_photos ?? e.job.work_items.flatMap((w) => w.photos)} empty="Customer attached no photos" label="before" />
            </Card>
            <Card title="AFTER · worker's proof of completion">
              <PhotoRow photos={e.evidence?.proof_photos} empty="Worker uploaded no proof photos" label="after" />
              {e.evidence?.worker_note && <p className="mt-2 text-sm rounded-lg bg-sky-50 text-sky-900 px-3 py-2">Worker: “{e.evidence.worker_note}”</p>}
            </Card>
          </div>

          {(e.evidence?.sendbacks.length ?? 0) > 0 && (
            <Card title={`Sent back by the customer (${e.evidence!.sendbacks.length})`}>
              <div className="space-y-4">{e.evidence!.sendbacks.map((s, i) => (
                <div key={i}>
                  <div className="text-xs font-bold text-stone-500">Round {i + 1} · {fmtTime(s.at)}</div>
                  <div className="mt-1 flex flex-wrap gap-1">{s.reasons.map((r) => <Chip key={r} tone="bg-amber-100 text-amber-800">{label(r)}</Chip>)}</div>
                  {s.note && <p className="text-sm mt-1">“{s.note}”</p>}
                  <div className="mt-2"><PhotoRow photos={s.photos} empty="No photos attached" label="send-back" /></div>
                </div>))}</div>
            </Card>
          )}

          <Card title="Timeline"><Timeline events={e.evidence?.timeline ?? []} /></Card>

          <div className="grid grid-cols-2 gap-4">
            <RatingCard title="Customer → worker rating" r={e.evidence?.ratings?.customer_to_worker} />
            <RatingCard title="Worker → customer rating" r={e.evidence?.ratings?.worker_to_customer} />
          </div>

          {pay && (
            <Card title="Payment & escrow">
              <div className="grid grid-cols-4 gap-3 text-sm">
                <Fact label="Charged">{inr(pay.amount_inr)}</Fact><Fact label="Worker payout">{inr(pay.worker_payout_inr)}</Fact>
                <Fact label="Platform fee">{inr(pay.platform_fee_inr)}</Fact><Fact label="State"><Pill s={pay.escrow_state} /></Fact>
                <Fact label="Refunded">{pay.refund_inr ? inr(pay.refund_inr) : "—"}</Fact><Fact label="Method">{pay.method ?? "—"}</Fact>
                <Fact label="Razorpay payment"><span className="font-mono text-xs break-all">{pay.razorpay_payment_id ?? pay.ref ?? "—"}</span></Fact>
                <Fact label="Refund ref"><span className="font-mono text-xs break-all">{pay.refund_ref ?? "—"}</span></Fact>
                {pay.urgent_fee_inr != null && <Fact label="Urgent fee">{inr(pay.urgent_fee_inr)}</Fact>}
                {pay.referral_discount_inr != null && <Fact label="Referral discount">−{inr(pay.referral_discount_inr)}</Fact>}
                {pay.scheme === "advance" && <><Fact label="Advance (25%) held">{inr(pay.advance_inr)}</Fact><Fact label="Visiting fee">{inr(pay.visiting_fee_inr)}</Fact>
                  <Fact label="Paid directly to worker">{inr(pay.balance_inr)}</Fact></>}
              </div>
            </Card>
          )}

          {e.job.work_items.map((wi) => <WorkItemEvidence key={wi.id} wi={wi} onChanged={ev.reload} />)}

          <div className="grid grid-cols-2 gap-4">
            <Card title={`Chat transcript (${e.chat.length})`}>
              {e.chat.length === 0 ? <Empty>No messages between the parties.</Empty> : (
                <div className="space-y-2">{e.chat.map((m, i) => (
                  <div key={i} className={`flex ${m.from === "customer" ? "justify-start" : "justify-end"}`}>
                    <div className={`max-w-[85%] rounded-2xl px-3 py-2 text-sm ${m.from === "customer" ? "bg-stone-100" : "bg-orange-100"}`}>
                      <div className="text-[10px] font-bold uppercase text-stone-500">{m.from} · {fmtTime(m.at)}</div>{m.body}
                    </div>
                  </div>))}</div>
              )}
            </Card>
            <Card title="Attendance">
              {e.assignment.attendance.length === 0 ? <p className="text-sm text-stone-500">No check-ins recorded.</p> : e.assignment.attendance.map((a, i) => (
                <div key={i} className="flex items-center gap-3 py-1.5 text-sm">
                  <Avatar name={e.worker.name} src={a.selfie} />
                  <div>{fmtTime(a.in)} → {a.out ? fmtTime(a.out) : "…"}<div className="text-xs text-stone-500">{a.offline && "synced later · "}{a.geofence_ok ? "at site ✓" : <b className="text-amber-700">away from site</b>}</div></div>
                </div>))}
              <div className="text-xs text-stone-500 mt-2">Started {fmtTime(e.assignment.started_at)} · completed {fmtTime(e.assignment.completed_at)}</div>
            </Card>
          </div>

          <Card title="Message the parties">
            <div className="flex flex-wrap gap-2">
              <select value={tpl} onChange={(x) => pickTemplate(x.target.value)} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
                {TEMPLATES.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}
              </select>
              <span className="text-xs text-stone-500 self-center">To: <b>{person?.name}</b> ({person?.phone})</span>
            </div>
            <textarea value={msg} onChange={(x) => { setMsg(x.target.value); setCopied(false); }} rows={3} className="mt-2 w-full rounded-xl border border-stone-300 p-3 text-sm" />
            <div className="mt-2 flex flex-wrap gap-2">
              <Btn kind="ghost" onClick={copy}>{copied ? "Copied ✓" : "Copy text"}</Btn>
              <a href={`sms:+91${person?.phone.slice(-10)}?body=${encodeURIComponent(text)}`} className="rounded-xl bg-white border border-stone-300 hover:bg-stone-50 px-4 py-2.5 text-sm font-bold">✉️ Open in SMS</a>
              <a href={`https://wa.me/91${person?.phone.slice(-10)}?text=${encodeURIComponent(text)}`} target="_blank" rel="noreferrer" className="rounded-xl bg-white border border-stone-300 hover:bg-stone-50 px-4 py-2.5 text-sm font-bold">WhatsApp</a>
            </div>
          </Card>

          {isBalance && bal && (
            <Card title="Direct balance (paid outside BuildCrew)">
              <div className="grid grid-cols-2 gap-4 text-sm">
                <div className="rounded-xl bg-stone-50 p-3">
                  <div className="text-xs font-bold text-stone-500">Customer says</div>
                  {bal.marked_at ? <p className="mt-1">Paid {inr(bal.amount_inr)} by <b>{bal.method === "upi" ? "UPI" : "cash"}</b> · {fmtTime(bal.marked_at)}
                    {bal.utr && <span className="block font-mono text-xs mt-1">UPI ref {bal.utr}</span>}</p> : <p className="mt-1 text-amber-700 font-semibold">Has not marked it paid</p>}
                </div>
                <div className="rounded-xl bg-red-50 p-3">
                  <div className="text-xs font-bold text-red-700">Worker says</div>
                  <p className="mt-1">{bal.answer === "not_paid" ? `"Nahi mila" — ${inr(bal.amount_inr)} not received` : bal.answer === "paid" ? "\"Paisa mila\" — received" : "No answer yet"}{bal.answered_at && ` · ${fmtTime(bal.answered_at)}`}</p>
                </div>
              </div>
              <div className="mt-3 grid grid-cols-3 gap-3 text-sm">
                <Fact label="Worker's full price">{inr(bal.price_inr)}</Fact><Fact label="Advance held by BuildCrew">{inr(bal.advance_inr)}</Fact>
                <Fact label="Advance"><Pill s={bal.advance_state} /></Fact>
              </div>
              {e.status !== "resolved" && (
                <>
                  <textarea value={note} onChange={(x) => setNote(x.target.value)} placeholder="Resolution note (kept in the audit log, required)" className="mt-3 w-full rounded-xl border border-stone-300 p-3 text-sm" rows={2} />
                  <div className="mt-3 flex gap-2">
                    <Btn kind="ok" disabled={note.trim().length < 3} onClick={() => resolveBalance(true)}>Release advance to worker</Btn>
                    <Btn kind="danger" disabled={note.trim().length < 3} onClick={() => resolveBalance(false)}>Refund advance to customer</Btn>
                  </div>
                  <p className="text-xs text-stone-500 mt-2">Refunding forfeits the worker's visit bonus for this job. The customer stays blocked from posting while 2+ of these are open.</p>
                </>
              )}
            </Card>
          )}

          {e.dispute_kind === "refix" && <RefixEscalation id={id} e={e} onChanged={(m) => { onChanged(m); ev.reload(); }} />}

          {!isBalance && e.dispute_kind !== "refix" && e.status !== "resolved" && pay && pv && (
            <Card title="Resolve">
              <div className="flex justify-between text-sm font-semibold">
                <span className="text-emerald-700">Worker {share}% · {inr(pv.worker)}</span>
                <span className="text-red-700">Customer refund {100 - share}% · {inr(pv.refund)}</span>
              </div>
              <input type="range" min={0} max={100} step={5} value={share} onChange={(x) => setShare(Number(x.target.value))} className="w-full accent-orange-600 mt-2" aria-label="Worker share percent" />
              <div className="flex gap-2 mt-1">{[0, 25, 50, 75, 100].map((p) => <button key={p} onClick={() => setShare(p)} className={`rounded-lg px-2.5 py-1 text-xs font-bold ${share === p ? "bg-stone-900 text-white" : "bg-stone-100"}`}>{p === 0 ? "Full refund" : p === 100 ? "Full release" : `${p}%`}</button>)}</div>
              <p className="text-xs text-stone-500 mt-2">Platform fee {share > 0 ? `${inr(pv.fee)} is kept` : "is returned to the customer"}. The refund goes back through Razorpay to the original payment method.</p>
              <div className="flex items-center gap-2 mt-3"><input id="pen" type="checkbox" checked={penalise} onChange={(x) => setPenalise(x.target.checked)} /><label htmlFor="pen" className="text-sm">Penalise worker (adds a strike · 3 strikes = auto-suspend)</label></div>
              <textarea value={note} onChange={(x) => setNote(x.target.value)} placeholder="Resolution note (kept in the audit log, required)" className="mt-3 w-full rounded-xl border border-stone-300 p-3 text-sm" rows={2} />
              <div className="mt-3"><Btn kind={share === 0 ? "danger" : share === 100 ? "ok" : "primary"} disabled={note.trim().length < 3} onClick={resolve}>
                {share === 100 ? "Release full payment to worker" : share === 0 ? "Refund customer in full" : `Resolve: ${share}% worker / ${100 - share}% refund`}
              </Btn></div>
            </Card>
          )}
        </>
      )}
    </Drawer>
  );
}

/** Re-fix escalation: the worker declined / never answered / no time agreed / did not come. Support gives the visit to another
 *  worker of the same trade (he chooses a time with the customer), or closes it with a note (and a refund note if money is returned). */
function RefixEscalation({ id, e, onChanged }: { id: string; e: Evidence; onChanged: (msg: string) => void }) {
  const r = e.refix;
  const open = e.status !== "resolved";
  const cands = useData(() => (open ? api<Candidate[]>(`/admin/disputes/${id}/refix-candidates`) : Promise.resolve([] as Candidate[])), [id, open]);
  const [pick, setPick] = useState("");
  const [note, setNote] = useState("");
  const [refund, setRefund] = useState("");
  const reassign = async () => {
    const w = cands.data?.find((c) => c.id === pick);
    if (!w || !(await ask(`Give this re-fix to ${w.name}? He will be asked to choose a time with the customer.`))) return;
    try { await post(`/admin/disputes/${id}/refix-reassign`, { worker_id: w.id, note: note.trim() || undefined }); onChanged(`Re-fix reassigned to ${w.name}`); }
    catch (x) { onChanged(x instanceof Error ? x.message : "Could not reassign"); }
  };
  const close = async () => {
    if (!(await ask("Close this re-fix? The visit is cancelled and your note is kept on the record."))) return;
    try { await post(`/admin/disputes/${id}/refix-close`, { note: note.trim(), refund_note: refund.trim() || undefined }); onChanged("Re-fix closed"); }
    catch (x) { onChanged(x instanceof Error ? x.message : "Could not close"); }
  };
  return (
    <Card title="Re-fix escalation">
      <div className="grid grid-cols-2 gap-3 text-sm">
        <Fact label="Why support got it">{refixLabel(r)}{r?.decline_reason && ` (${DECLINE[r.decline_reason] ?? r.decline_reason})`}</Fact>
        <Fact label="Requested">{r?.requested_at ? fmtTime(r.requested_at) : "—"}</Fact>
        <Fact label="Problem reported">{r?.problem ?? "—"}</Fact>
        <Fact label="Times proposed">{r?.rounds ?? 0} of 3</Fact>
      </div>
      {open ? (
        <>
          <div className="mt-4 text-xs font-bold text-stone-500">Reassign to another {(r?.trades ?? []).map(tradeLabel).join(" / ")} worker</div>
          {cands.error && <ErrorBox msg={cands.error} />}
          {!cands.data ? <Loading /> : cands.data.length === 0 ? <Empty>No other worker of this trade is available.</Empty> : (
            <select value={pick} onChange={(x) => setPick(x.target.value)} className="mt-1 w-full rounded-xl border border-stone-300 px-3 py-2 text-sm" aria-label="Worker to reassign to">
              <option value="">Choose a worker…</option>
              {cands.data.map((c) => <option key={c.id} value={c.id}>{c.name} · ★{c.rating.toFixed(1)} ({c.rating_count}){c.km != null ? ` · ${c.km} km` : ""}{c.refix_declines ? ` · ${c.refix_declines} re-fix declines` : ""}</option>)}
            </select>
          )}
          <textarea value={note} onChange={(x) => setNote(x.target.value)} placeholder="Note (kept on the record; required to close)" className="mt-3 w-full rounded-xl border border-stone-300 p-3 text-sm" rows={2} />
          <input value={refund} onChange={(x) => setRefund(x.target.value)} placeholder="Refund note (optional), e.g. Rs 200 goodwill refund arranged" className="mt-2 w-full rounded-xl border border-stone-300 px-3 py-2 text-sm" />
          <div className="mt-3 flex flex-wrap gap-2">
            <Btn kind="primary" disabled={!pick} onClick={reassign}>Reassign re-fix</Btn>
            <Btn kind="ghost" disabled={note.trim().length < 3} onClick={close}>Mark resolved (close the visit)</Btn>
          </div>
          <p className="text-xs text-stone-500 mt-2">A re-fix is free for the customer, so there is no escrow to split. Money returned as goodwill is arranged by support; write it in the refund note.</p>
        </>
      ) : <p className="mt-3 text-sm text-stone-500">Already handled.</p>}
    </Card>
  );
}

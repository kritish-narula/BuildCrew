import { useState } from "react";
import { api, fmtDate, fmtTime, inr, post, type JobRow, type Payment, type TimelineEvent, type WorkItem } from "../api";
import { ask, Avatar, Btn, CallLink, Card, Chip, Drawer, Empty, ErrorBox, Fact, label, Loading, PageHead, Photo, Pill, Stars, Tabs, Toast, tradeLabel, Urgent, useData } from "../ui";
import { WorkItemEvidence } from "./Disputes";

const STATUSES = ["", "open", "bidding", "assigned", "in_progress", "completed", "disputed", "cancelled"];
type Att = { day?: string; in: string; out: string | null; offline: boolean; geofence_ok: boolean; code_status?: string; selfie?: string | null };
type RosterRow = {
  assignment_id: string; worker: { id: string; name: string; rating: number; selfie?: string | null; level?: string }; trade: string | null; daily_wage_inr: number;
  days_planned: number; days_worked: number; present_today: boolean; amount_due_inr: number; total_inr: number; payment: Payment | null; settled: boolean;
  attendance?: Att[]; settlement_inr?: number | null; rated?: boolean;
};
type Hire = { assignment_id: string; worker: string; worker_id: string; kind: string; started_at: string | null; released_at: string | null; release_reason: string | null; refix_reason?: string | null };
type JobDetail = JobRow & {
  customer_phone?: string;
  work_items: (WorkItem & { headcount?: number; days?: number; daily_wage_inr?: number | null })[];
  bids: { id: string; price_inr: number; status: string; created_at: string; worker: { name: string; rating: number; completed_jobs: number } }[];
  assignment: { worker: { name: string }; price_inr: number; payment: Payment | null; attendance: Att[] } | null;
  team_roster?: { summary: NonNullable<JobRow["team"]>; workers: RosterRow[]; payment_due_inr: number; payment_due_count: number } | null;
  hires?: Hire[];
  events?: (TimelineEvent & { worker?: string | null })[];
  refix_parent_job_id?: string | null; refix_reason?: string | null; refix_jobs?: { job_id: string; reason: string; worker: string }[];
  direct_request?: { state: string; until: string | null; quoted: boolean; worker: { name: string } } | null;
  audit: { action: string; at: string }[];
};

const slotLabel = (j: Pick<JobRow, "scheduled_for" | "time_slot" | "start_date">) =>
  j.scheduled_for ? `${fmtTime(j.scheduled_for)}${j.time_slot && j.time_slot !== "exact" ? ` (${j.time_slot})` : ""}` : `${fmtDate(j.start_date)}${j.time_slot ? ` · ${j.time_slot}` : ""}`;

export default function Jobs() {
  const [status, setStatus] = useState("");
  const [kind, setKind] = useState("");
  const [only, setOnly] = useState<"" | "urgent" | "direct" | "refix">("");
  const [open, setOpen] = useState<string | null>(null);
  const [toast, setToast] = useState("");
  const list = useData(() => api<JobRow[]>(`/admin/jobs?${new URLSearchParams({ ...(status ? { status } : {}), ...(kind ? { kind } : {}) })}`), [status, kind]);
  const detail = useData(() => (open ? api<JobDetail>(`/admin/jobs/${open}`) : Promise.resolve(null)), [open]);
  const stuck = (j: JobRow) => ["open", "bidding"].includes(j.status) && Date.now() - new Date(j.created_at).getTime() > 3 * 86400_000;
  const rows = (list.data ?? []).filter((j) => (only === "urgent" ? j.urgent : only === "direct" ? j.direct : only === "refix" ? j.refix_of_job_id : true));
  const d = detail.data;

  return (
    <div>
      <PageHead title="Jobs & bids" sub="Every job, team site and re-fix, with bids, hires and history. Intervene on stuck jobs." />
      <div className="flex flex-wrap gap-2 mb-3">
        {STATUSES.map((s) => (
          <button key={s} onClick={() => setStatus(s)} className={`rounded-xl px-3.5 py-2 text-sm font-bold ${status === s ? "bg-stone-900 text-white" : "bg-white border border-stone-200"}`}>
            {s ? s.replace("_", " ") : "All"}
          </button>
        ))}
      </div>
      <div className="flex flex-wrap gap-2 mb-4 items-center">
        <select value={kind} onChange={(e) => setKind(e.target.value)} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
          <option value="">Single + team sites</option><option value="single">Single jobs</option><option value="team">Team sites</option>
        </select>
        <select value={only} onChange={(e) => setOnly(e.target.value as typeof only)} className="rounded-xl border border-stone-300 px-3 py-2 text-sm">
          <option value="">Any flag</option><option value="urgent">⚡ Urgent</option><option value="direct">Direct requests</option><option value="refix">Warranty re-fixes</option>
        </select>
        <span className="text-sm text-stone-500">{rows.length} jobs</span>
      </div>
      <Card>
        <ErrorBox msg={list.error} />
        {!list.data ? <Loading /> : (
          <table className="w-full text-sm">
            <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Job</th><th>Customer</th><th>Locality</th><th>Scheduled</th><th>Posted</th><th>Bids</th><th>Status</th></tr></thead>
            <tbody>{rows.map((j) => (
              <tr key={j.id} onClick={() => setOpen(j.id)} className="border-b border-stone-100 hover:bg-stone-50 cursor-pointer">
                <td className="py-2.5"><div className="flex items-center gap-3">
                  <Photo src={j.thumbnail} className="size-10 rounded-lg object-cover bg-stone-100" />
                  <div><span className="font-semibold">{[...new Set(j.trades)].map(tradeLabel).join(", ")}</span>
                    <div className="flex gap-1 mt-0.5 flex-wrap">
                      {j.urgent && <Urgent />}
                      {j.kind === "team" && j.team && <Chip tone="bg-indigo-100 text-indigo-800">👥 team {j.team.filled}/{j.team.headcount}</Chip>}
                      {j.refix_of_job_id && <Chip tone="bg-violet-100 text-violet-800">re-fix</Chip>}
                      {j.direct && <Chip tone="bg-sky-100 text-sky-800">direct · {j.direct}</Chip>}
                      {(j.hires_ended ?? 0) > 0 && <Chip tone="bg-amber-100 text-amber-800">{j.hires_ended} hire ended</Chip>}
                    </div></div></div></td>
                <td>{j.customer}</td><td>{j.locality}</td><td className="whitespace-nowrap">{slotLabel(j)}</td><td>{fmtDate(j.created_at)}</td><td className="tabular-nums">{j.bid_count}</td>
                <td><Pill s={j.status} />{stuck(j) && <span className="ml-2 text-xs font-bold text-red-600">stuck</span>}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </Card>
      <Drawer open={!!open} onClose={() => setOpen(null)} title={d ? `${d.locality} · ${d.customer}` : "Job"}>
        {!d ? <Loading /> : (
          <>
            <div className="flex items-center gap-2 flex-wrap">
              <Pill s={d.status} />{d.urgent && <Urgent />}{d.kind === "team" && <Pill s="team">team site</Pill>}
              <span className="text-sm text-stone-500">{d.address}</span>
            </div>
            <Card>
              <div className="grid grid-cols-3 gap-3 text-sm">
                <Fact label="Scheduled">{slotLabel(d)}</Fact>
                <Fact label="Posted">{fmtTime(d.created_at)}</Fact>
                <Fact label="Customer">{d.customer} {d.customer_phone && <span className="text-stone-500 font-normal">· {d.customer_phone}</span>}</Fact>
                {d.urgent_fee_inr != null && <Fact label="Urgent fee">{inr(d.urgent_fee_inr)}</Fact>}
              </div>
              {d.customer_phone && <div className="mt-3"><CallLink phone={d.customer_phone} label="Call customer" /></div>}
            </Card>

            {(d.refix_parent_job_id || (d.refix_jobs?.length ?? 0) > 0) && (
              <Card title="Warranty re-fix">
                {d.refix_parent_job_id && (
                  <p className="text-sm">This is a <b>free re-fix</b> of an earlier job{d.refix_reason && <>: “{d.refix_reason}”</>}. <button className="font-bold text-brand underline" onClick={() => setOpen(d.refix_parent_job_id!)}>Open parent job →</button></p>
                )}
                {d.refix_jobs?.map((r) => (
                  <p key={r.job_id} className="text-sm">Re-fix visit by {r.worker}: “{r.reason}” <button className="font-bold text-brand underline" onClick={() => setOpen(r.job_id)}>Open →</button></p>
                ))}
              </Card>
            )}
            {d.direct_request && (
              <Card title="Direct request (hire again)">
                <p className="text-sm">Offered only to <b>{d.direct_request.worker.name}</b> — <Pill s={d.direct_request.state === "pending" ? "pending" : "cancelled"}>{d.direct_request.state}</Pill>
                  {d.direct_request.until && <> until {fmtTime(d.direct_request.until)}</>}{d.direct_request.quoted && <> · worker has quoted</>}. {d.direct_request.state !== "pending" && "Now open to every worker."}</p>
              </Card>
            )}

            {d.team_roster && <TeamSite t={d.team_roster} />}

            {d.assignment && (
              <Card title="Assignment">
                <div className="flex justify-between"><span>{d.assignment.worker.name}</span><b>{inr(d.assignment.price_inr)}</b></div>
                {d.assignment.payment && <div className="mt-2 flex gap-2 items-center text-sm"><Pill s={d.assignment.payment.escrow_state} /> {inr(d.assignment.payment.amount_inr)} charged · fee {inr(d.assignment.payment.platform_fee_inr)}</div>}
                {d.assignment.attendance.map((a, i) => <div key={i} className="text-sm text-stone-600 mt-1">Day {i + 1}: {fmtTime(a.in)} → {a.out ? fmtTime(a.out) : "…"} {a.offline && "· synced later"} {!a.geofence_ok && <b className="text-amber-700">· away from site</b>}</div>)}
              </Card>
            )}

            {(d.hires?.length ?? 0) > 0 && (
              <Card title={`Hires (${d.hires!.length}) — cancellations, no-shows, withdrawals`}>
                {d.hires!.map((h) => (
                  <div key={h.assignment_id} className="flex items-center justify-between py-2 border-b last:border-0 border-stone-100 text-sm">
                    <div><b>{h.worker}</b> {h.kind === "refix" && <Chip tone="bg-violet-100 text-violet-800">re-fix</Chip>}
                      <div className="text-xs text-stone-500">{h.started_at ? `started ${fmtTime(h.started_at)}` : "not started"}</div></div>
                    {h.released_at
                      ? <div className="text-right"><Chip tone={h.release_reason === "no_show" || h.release_reason === "worker_withdrew" ? "bg-red-100 text-red-700" : "bg-amber-100 text-amber-800"}>{label(h.release_reason ?? "cancelled")}</Chip><div className="text-xs text-stone-500 mt-0.5">{fmtTime(h.released_at)}</div></div>
                      : <Pill s="accepted">active</Pill>}
                  </div>
                ))}
              </Card>
            )}

            <Card title={`Bids (${d.bids.length})`}>
              {d.bids.length === 0 ? <p className="text-stone-500 text-sm">No bids yet.</p> : d.bids.map((b) => (
                <div key={b.id} className="flex items-center justify-between py-2 border-b last:border-0 border-stone-100">
                  <div><b>{b.worker.name}</b> <Stars v={b.worker.rating} /> <span className="text-xs text-stone-500">{b.worker.completed_jobs} jobs</span></div>
                  <div className="flex items-center gap-3"><b className="tabular-nums">{inr(b.price_inr)}{d.kind === "team" && <span className="text-xs text-stone-400 font-normal">/day</span>}</b><Pill s={b.status} /></div>
                </div>
              ))}
            </Card>
            {d.work_items.map((wi) => <WorkItemEvidence key={wi.id} wi={wi} onChanged={detail.reload} />)}
            {(d.events?.length ?? 0) > 0 && (
              <Card title="Completion events">
                {d.events!.map((e, i) => <div key={i} className="text-sm py-1 flex justify-between gap-3"><span><b>{label(e.kind)}</b> <Chip>{e.by}</Chip>{e.worker && <span className="text-stone-500"> · {e.worker}</span>}{e.reasons?.length > 0 && <span className="text-stone-500"> · {e.reasons.map(label).join(", ")}</span>}{e.note && <span className="text-stone-500"> · “{e.note}”</span>}</span><span className="text-stone-500 whitespace-nowrap">{fmtTime(e.at)}</span></div>)}
              </Card>
            )}
            <Card title="Audit trail">
              {d.audit.map((a, i) => <div key={i} className="text-sm flex justify-between py-1"><code>{a.action}</code><span className="text-stone-500">{fmtTime(a.at)}</span></div>)}
            </Card>
            {!["completed", "cancelled"].includes(d.status) && (
              <Btn kind="danger" onClick={async () => {
                if (!(await ask("Cancel this job? Any escrow is refunded to the customer in full."))) return;
                await post(`/admin/jobs/${open}/cancel`); setToast("Job cancelled, escrow refunded"); detail.reload(); list.reload();
              }}>Cancel job & refund</Btn>
            )}
          </>
        )}
      </Drawer>
      <Toast msg={toast} onDone={() => setToast("")} />
    </div>
  );
}

/** Contractor team site: headcount filled per trade, the roster, attendance per day and each worker's settlement. */
function TeamSite({ t }: { t: NonNullable<JobDetail["team_roster"]> }) {
  const [tab, setTab] = useState<"roster" | "attendance">("roster");
  const days = [...new Set(t.workers.flatMap((w) => (w.attendance ?? []).map((a) => a.day ?? a.in.slice(0, 10))))].sort();
  return (
    <Card title={`Team site · ${t.summary.filled}/${t.summary.headcount} hired · ${t.summary.present_today} present today`}>
      <div className="space-y-2 mb-4">
        {t.summary.items.map((l) => (
          <div key={l.item_id} className="flex items-center gap-3 text-sm">
            <span className="w-28 font-semibold">{tradeLabel(l.trade)}</span>
            <div className="flex-1 h-2.5 rounded-full bg-stone-100"><div className={`h-full rounded-full ${l.filled >= l.headcount ? "bg-emerald-500" : "bg-amber-500"}`} style={{ width: `${Math.min(100, (l.filled / Math.max(1, l.headcount)) * 100)}%` }} /></div>
            <span className="w-16 text-right tabular-nums font-bold">{l.filled}/{l.headcount}</span>
            <span className="w-32 text-right text-stone-500">{inr(l.daily_wage_inr)}/day · {l.days}d</span>
          </div>
        ))}
      </div>
      <Tabs value={tab} onChange={setTab} tabs={[{ id: "roster", label: "Roster & settlement" }, { id: "attendance", label: "Attendance by day" }]} />
      {t.workers.length === 0 ? <Empty>No workers hired yet.</Empty> : tab === "roster" ? (
        <table className="w-full text-sm">
          <thead><tr className="text-left text-stone-500 border-b"><th className="py-2">Worker</th><th>Trade</th><th>Wage/day</th><th>Days</th><th>Today</th><th className="text-right">Settlement</th></tr></thead>
          <tbody>{t.workers.map((w) => (
            <tr key={w.assignment_id} className="border-b border-stone-100">
              <td className="py-2"><div className="flex items-center gap-2"><Avatar name={w.worker.name} src={w.worker.selfie} /><div><div className="font-bold">{w.worker.name}</div><Stars v={w.worker.rating} /></div></div></td>
              <td>{w.trade ? tradeLabel(w.trade) : "—"}</td><td className="tabular-nums">{inr(w.daily_wage_inr)}</td>
              <td className="tabular-nums">{w.days_worked}/{w.days_planned}</td>
              <td>{w.present_today ? <Pill s="accepted">present</Pill> : <Pill s="cancelled">absent</Pill>}</td>
              <td className="text-right">{w.payment ? <><Pill s={w.payment.escrow_state} /><div className="text-xs text-stone-500 mt-0.5">{w.settled ? `paid ${inr(w.settlement_inr ?? w.payment.worker_payout_inr)}` : `due ${inr(w.amount_due_inr)} of ${inr(w.total_inr)}`}</div></> : <span className="text-xs text-stone-400">awaiting payment</span>}</td>
            </tr>))}</tbody>
        </table>
      ) : days.length === 0 ? <Empty>No check-ins yet.</Empty> : (
        <div className="overflow-x-auto">
          <table className="text-sm">
            <thead><tr className="text-left text-stone-500 border-b"><th className="py-2 pr-4">Worker</th>{days.map((d) => <th key={d} className="px-2 text-center whitespace-nowrap">{fmtDate(d)}</th>)}</tr></thead>
            <tbody>{t.workers.map((w) => (
              <tr key={w.assignment_id} className="border-b border-stone-100">
                <td className="py-2 pr-4 font-bold whitespace-nowrap">{w.worker.name}</td>
                {days.map((d) => {
                  const a = (w.attendance ?? []).find((x) => (x.day ?? x.in.slice(0, 10)) === d);
                  return <td key={d} className="px-2 text-center">{!a ? <span className="text-stone-300">—</span> : (
                    <span title={`${fmtTime(a.in)} → ${a.out ? fmtTime(a.out) : "…"}`} className={`inline-block rounded-md px-2 py-0.5 text-xs font-bold ${!a.geofence_ok || a.code_status === "failed" ? "bg-amber-100 text-amber-800" : "bg-emerald-100 text-emerald-800"}`}>
                      {!a.geofence_ok ? "away" : a.code_status === "failed" ? "bad code" : "✓"}{a.offline && " ⇡"}</span>)}</td>;
                })}
              </tr>))}</tbody>
          </table>
          <p className="text-xs text-stone-400 mt-2">✓ checked in at site · away = outside geofence · ⇡ synced later from offline</p>
        </div>
      )}
      {t.payment_due_count > 0 && <p className="mt-3 text-sm rounded-lg bg-amber-50 text-amber-800 px-3 py-2">{t.payment_due_count} worker(s) still to be paid by the contractor · {inr(t.payment_due_inr)} due</p>}
    </Card>
  );
}

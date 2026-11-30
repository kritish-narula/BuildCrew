import { useState } from "react";
import { api, DEMO, fmtTime, post } from "../api";
import { Btn, Card, Chip, Empty, ErrorBox, Loading, PageHead, Pill, Stat, Tabs, Toast, useData } from "../ui";

type Ticket = { id: string; user: string; phone: string; role: string; channel: string; subject: string; status: string; transcript: string | null; created_at: string };
type Support = {
  tickets: Ticket[];
  notifications: { window_days: number; total: number; by_kind: { kind: string; count: number; read: number }[]; recent: { kind: string; user: string; at: string; read: boolean }[] };
};
const CHAN: Record<string, string> = { app: "📱 App", whatsapp: "💬 WhatsApp", voice: "📞 Voice" };
const NEXT: Record<string, string> = { open: "closed", pending_user: "closed", closed: "open" };

export default function Support() {
  const [tab, setTab] = useState<"tickets" | "notifications" | "announce">("tickets");
  const [toast, setToast] = useState("");
  const [openId, setOpenId] = useState<string | null>(null);
  const [f, setF] = useState("open");
  const s = useData(() => api<Support>("/admin/support"));
  const tickets = (s.data?.tickets ?? []).filter((t) => f === "all" || (f === "open" ? t.status !== "closed" : t.status === "closed"));
  const [a, setA] = useState({ audience: "workers", title: "", body: "" });
  const [sent, setSent] = useState<{ at: string; audience: string; title: string }[]>([]);
  const maxCount = Math.max(1, ...(s.data?.notifications.by_kind.map((k) => k.count) ?? [1]));

  const setStatus = async (t: Ticket) => { await post(`/admin/support/${t.id}/status`, { status: NEXT[t.status] }); setToast(`Ticket ${NEXT[t.status]}`); s.reload(); };
  const send = () => {
    if (!DEMO) { setToast("Announcements are a demo-only stub: no broadcast endpoint exists on the API yet."); return; }
    setSent([{ at: new Date().toISOString(), audience: a.audience, title: a.title }, ...sent]);
    setA({ ...a, title: "", body: "" });
    setToast(`Announcement queued for ${a.audience} (demo only, nothing was sent)`);
  };

  return (
    <div>
      <PageHead title="Support & notifications" sub="Support tickets from the apps, what we sent users this week, and announcements" />
      <ErrorBox msg={s.error} />
      <div className="grid grid-cols-2 xl:grid-cols-4 gap-4 mb-4">
        <Stat label="Open tickets" value={s.data ? s.data.tickets.filter((t) => t.status !== "closed").length : "—"} tone="text-amber-700" />
        <Stat label="Waiting on user" value={s.data ? s.data.tickets.filter((t) => t.status === "pending_user").length : "—"} />
        <Stat label="Notifications (7d)" value={s.data?.notifications.total ?? "—"} />
        <Stat label="Read rate" value={s.data && s.data.notifications.total ? `${Math.round((100 * s.data.notifications.by_kind.reduce((x, k) => x + k.read, 0)) / s.data.notifications.total)}%` : "—"} />
      </div>
      <Tabs value={tab} onChange={setTab} tabs={[{ id: "tickets", label: "Tickets" }, { id: "notifications", label: "Notifications sent" }, { id: "announce", label: "Send announcement" }]} />
      {!s.data ? <Loading /> : tab === "tickets" ? (
        <Card>
          <div className="mb-3"><select value={f} onChange={(e) => setF(e.target.value)} className="rounded-xl border border-stone-300 px-3 py-2 text-sm"><option value="open">Open</option><option value="closed">Closed</option><option value="all">All</option></select></div>
          {tickets.length === 0 ? <Empty>No tickets.</Empty> : tickets.map((t) => (
            <div key={t.id} className="border-t first:border-0 border-stone-100 py-3">
              <div className="flex items-start justify-between gap-3">
                <button className="text-left" onClick={() => setOpenId(openId === t.id ? null : t.id)}>
                  <div className="font-bold">{t.subject}</div>
                  <div className="text-xs text-stone-500">{t.user} · {t.role} · {t.phone} · {CHAN[t.channel] ?? t.channel} · {fmtTime(t.created_at)}</div>
                </button>
                <div className="flex items-center gap-2"><Pill s={t.status} /><a href={`tel:+91${t.phone.slice(-10)}`} className="rounded-xl border border-stone-300 px-3 py-1.5 text-xs font-bold">📞 Call</a><Btn small kind="ghost" onClick={() => setStatus(t)}>{t.status === "closed" ? "Reopen" : "Close"}</Btn></div>
              </div>
              {openId === t.id && <p className="mt-2 text-sm rounded-xl bg-stone-50 border border-stone-200 p-3 whitespace-pre-wrap">{t.transcript ?? "No transcript."}</p>}
            </div>
          ))}
        </Card>
      ) : tab === "notifications" ? (
        <div className="grid lg:grid-cols-2 gap-4">
          <Card title="By kind (last 7 days)">
            {s.data.notifications.by_kind.length === 0 && <Empty>Nothing sent.</Empty>}
            {s.data.notifications.by_kind.map((k) => (
              <div key={k.kind} className="flex items-center gap-3 py-1.5 text-sm">
                <code className="w-36 truncate">{k.kind}</code>
                <div className="flex-1 h-2.5 rounded-full bg-stone-100"><div className="h-full rounded-full bg-brand" style={{ width: `${(k.count / maxCount) * 100}%` }} /></div>
                <b className="w-10 text-right tabular-nums">{k.count}</b><span className="w-16 text-right text-xs text-stone-400">{k.read} read</span>
              </div>))}
          </Card>
          <Card title="Latest">
            {s.data.notifications.recent.map((n, i) => <div key={i} className="flex justify-between py-1.5 text-sm border-t first:border-0 border-stone-100"><span><code>{n.kind}</code> <span className="text-stone-500">→ {n.user}</span></span><span className="text-xs text-stone-500">{n.read ? "read · " : <Chip tone="bg-amber-100 text-amber-800">unread</Chip>} {fmtTime(n.at)}</span></div>)}
          </Card>
        </div>
      ) : (
        <div className="grid lg:grid-cols-2 gap-4">
          <Card title="New announcement">
            <p className="text-xs rounded-lg bg-sky-50 text-sky-800 px-3 py-2 mb-3">Stub: this form is only wired in demo mode. A broadcast API is not part of the backend yet.</p>
            <label className="text-sm font-semibold">Audience
              <select value={a.audience} onChange={(e) => setA({ ...a, audience: e.target.value })} className="mt-1 block w-full rounded-xl border border-stone-300 px-3 py-2 text-sm"><option value="workers">All workers</option><option value="customers">All customers</option><option value="everyone">Everyone</option></select></label>
            <label className="mt-3 block text-sm font-semibold">Title<input value={a.title} onChange={(e) => setA({ ...a, title: e.target.value })} maxLength={60} className="mt-1 w-full rounded-xl border border-stone-300 px-3 py-2 text-sm" placeholder="Diwali week: higher demand in Pune" /></label>
            <label className="mt-3 block text-sm font-semibold">Message<textarea value={a.body} onChange={(e) => setA({ ...a, body: e.target.value })} rows={3} maxLength={240} className="mt-1 w-full rounded-xl border border-stone-300 px-3 py-2 text-sm" /></label>
            <div className="mt-3"><Btn disabled={a.title.trim().length < 3 || a.body.trim().length < 3} onClick={send}>Send announcement</Btn></div>
          </Card>
          <Card title="Sent (this session)">{sent.length === 0 ? <Empty>Nothing sent yet.</Empty> : sent.map((x, i) => <div key={i} className="py-1.5 text-sm border-t first:border-0 border-stone-100"><b>{x.title}</b> <span className="text-stone-500">→ {x.audience} · {fmtTime(x.at)}</span></div>)}</Card>
        </div>
      )}
      <Toast msg={toast} onDone={() => setToast("")} />
    </div>
  );
}

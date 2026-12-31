import { demoHandle } from "./demo";

// Admin token lives in sessionStorage (cleared when the tab closes) — never localStorage.
const BASE: string = import.meta.env.VITE_API_BASE_URL ?? "";
export const DEMO = !BASE || BASE === "demo";

export class ApiError extends Error {
  constructor(public code: string, message: string) { super(message); }
}

export function getToken() { return sessionStorage.getItem("bc_admin_token"); }
export function setToken(t: string | null) {
  if (t) sessionStorage.setItem("bc_admin_token", t); else sessionStorage.removeItem("bc_admin_token");
}

export async function api<T>(path: string, init: RequestInit = {}): Promise<T> {
  if (DEMO) {
    try {
      return (await demoHandle(path, init)) as T;
    } catch (e) {
      const x = e as Error & { code?: string };
      throw new ApiError(x.code ?? "unknown", x.message);
    }
  }
  const token = getToken();
  let res: Response;
  try {
    res = await fetch(BASE + path, {
      ...init,
      headers: { "Content-Type": "application/json", "Accept-Language": "en",
        ...(token ? { Authorization: `Bearer ${token}` } : {}), ...init.headers },
    });
  } catch {
    throw new ApiError("network", `Cannot reach the API at ${BASE}`);
  }
  if (res.headers.get("content-type")?.includes("text/csv")) return (await res.text()) as T;
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    if (res.status === 401) setToken(null);
    throw new ApiError(body?.error?.code ?? "unknown", body?.error?.message ?? res.statusText);
  }
  return body as T;
}

export const post = <T,>(path: string, body?: unknown) => api<T>(path, { method: "POST", body: body ? JSON.stringify(body) : undefined });

export const inr = (n: number | null | undefined) => "₹" + (n ?? 0).toLocaleString("en-IN", { maximumFractionDigits: 0 });
export const fmtDate = (s?: string | null) => (s ? new Date(s).toLocaleDateString("en-IN", { day: "numeric", month: "short" }) : "—");
export const fmtTime = (s?: string | null) => (s ? new Date(s).toLocaleString("en-IN", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "—");

// ---- shapes (subset of the API responses used by the UI)
export type Kpis = {
  active_jobs: number; workers_online: number; workers_total: number; bids_today: number; gmv_inr: number; in_escrow_inr: number;
  platform_revenue_inr: number; open_disputes: number; pending_bids: number; kyc_pending: number; police_pending: number; jobs_by_status: Record<string, number>;
  // v2 (optional: an older backend may not send them)
  jobs_today?: number; open_jobs?: number; urgent_jobs?: number; avg_first_quote_min?: number | null; hire_rate_pct?: number;
  gmv_today_inr?: number; gmv_7d_inr?: number; payouts_pending_count?: number; payouts_pending_inr?: number; payouts_failed_count?: number;
  top_localities?: { locality: string; city: string; jobs: number }[];
  // money v2: revenue excludes GST; GST collected (fee GST + Govt GST on work) is a liability
  gst_collected_inr?: number; labour_gst_collected_inr?: number; fee_gst_collected_inr?: number; offers_given_inr?: number;
  wallet_balances_inr?: number; cash_complaints_open?: number;
  // payment v3 (25% advance, single jobs): revenue = platform fees + visiting fees - workers' visit bonuses (GST excluded)
  visiting_fees_inr?: number; visit_bonus_cost_inr?: number; advances_held_inr?: number; balance_disputes_open?: number;
  direct_balances?: Record<string, { count: number; amount_inr: number }>;
  visit_bonus?: VisitBonusSummary;
};
export type VisitBonusSummary = {
  month: string; pending_inr: number; pending_count: number; earned_this_month_inr: number; earned_this_month_count: number;
  payable_now_inr: number; payable_now_count: number; paid_inr: number; paid_count: number; forfeited_inr: number; forfeited_count: number;
  awaiting_rating_count?: number; max_per_job_inr?: number;  // v1.1.1: bonus = max x stars / 5, paid only once rated
};
export type VisitBonusRow = {
  id: string; job_id: string | null; locality: string | null; customer_name: string | null; amount_inr: number;
  status: "pending" | "earned" | "forfeited" | "paid"; reason: string | null; month: string | null; date: string; pay_on: string | null;
  worker: string | null; worker_id: string;
  // v1.1.1 rating-based: basis null = pending rating ("up to" max_inr); rating | auto | cancel (full max) | legacy (flat)
  max_inr?: number; stars?: number | null; basis?: "rating" | "auto" | "cancel" | "legacy" | null; rated?: boolean;
};
export type BalanceView = {
  state: "due" | "marked" | "confirmed" | "auto" | "not_paid" | "settled"; amount_inr: number; advance_inr: number; price_inr: number;
  marked_at: string | null; method: string | null; utr: string | null; answer: string | null; answered_at: string | null;
  advance_state: string; advance_outcome: string | null; dispute_open: boolean;
};
export type CityRow = {
  key: string; display_name: string; state_code: string | null; fee_per_worker_inr: number; fee_per_day_inr: number;
  visiting_fee_inr?: number; visit_bonus_inr?: number;
  min_wage: { unskilled: number; semi_skilled: number; skilled: number }; note: string | null; placeholder: boolean;
};
export type TradeFlag = { trade: string; gst_on_labour: boolean; labour_gst_bp?: number; labour_gst_pct?: number; note: string | null; warranty_days?: number; warranty_default_days?: number };
export type WalletTxn = { id: string; kind: string; amount_inr: number; fee_inr: number; gst_inr: number; offer_code: string | null; offer_inr: number; day: string | null; at: string };
export type WalletRow = {
  user_id: string; name: string | null; phone: string; business: string | null; balance_inr: number; topups_inr: number; fees_inr: number; gst_inr: number;
  open_complaints: number; cash_blocked: boolean; recent: WalletTxn[];
};
export const put = <T,>(path: string, body: unknown) => api<T>(path, { method: "PUT", body: JSON.stringify(body) });
export type WorkerRow = {
  id: string; name: string; phone: string; trades: string[]; rating: number; rating_count: number; completed_jobs: number; badges: string[];
  kyc_level: number; city: string; suspended: boolean; strikes: number; online: boolean; aadhaar: string; pan: string; eshram: boolean; earned_inr: number;
  selfie?: string | null; doc_url?: string | null; doc_type?: string;
  level?: string; streak_weeks?: number; refix_count?: number; refix_rate?: number; availability?: string | null; police_status?: string;
};
export type PoliceRow = {
  id: string; name: string; phone: string; trades: string[]; rating: number; rating_count: number; completed_jobs: number; kyc_level: number;
  city: string; police_status: "pending" | "verified" | "rejected"; requested_at: string | null; note: string | null; earned_inr: number;
};
export type Audio = { url: string; duration_sec: number; size_kb: number; flagged: boolean; muted: boolean } | null;
export type WorkItem = { id: string; index: number; trade: string; photos: string[]; text: string | null; transcript: string | null; translated: boolean; original_language: string; audio: Audio };
export type Payment = {
  id: string; amount_inr: number; platform_fee_inr: number; worker_payout_inr: number; refund_inr: number; escrow_state: string; released_at: string | null; ref: string | null;
  method?: string | null; paid_at?: string | null; razorpay_payment_id?: string | null; refund_ref?: string | null; transfer_ref?: string | null;
  urgent_fee_inr?: number | null; referral_discount_inr?: number | null;
  scheme?: "full" | "advance"; advance_inr?: number; balance_inr?: number; visiting_fee_inr?: number; labour_gst_inr?: number; fee_gst_inr?: number;
};
export type TimelineEvent = { kind: string; by: string; at: string; reasons: string[]; note: string | null; photos: (string | null)[] };
export type JobRow = {
  id: string; status: string; locality: string; address: string; start_date: string; created_at: string; trades: string[]; thumbnail: string | null; bid_count: number; customer: string; lat: number; lng: number;
  kind?: "single" | "team"; scheduled_for?: string | null; time_slot?: string | null; urgent?: boolean; urgent_fee_inr?: number | null; direct?: string | null;
  hires_ended?: number; refix_of_job_id?: string | null; city?: string;
  team?: { headcount: number; filled: number; present_today: number; items: { item_id: string; trade: string; headcount: number; filled: number; days: number; daily_wage_inr: number }[] } | null;
};

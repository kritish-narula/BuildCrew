"""City config (fees + minimum wages) and per-trade GST flags: DB tables -> in-process tables used by the pure modules
(domain/pricing.CITY_ROWS, domain/fees.TRADE_GST). Refreshed at most every REFRESH_SECONDS per process (get_db calls
ensure_fresh) and immediately after an admin edit."""
from __future__ import annotations

import time

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..config import get_settings
from ..enums import Trade
from ..errors import AppError
from ..models import CityConfig, TradeSetting, User
from . import fees, pricing, trust

REFRESH_SECONDS = 30.0
_loaded_at = 0.0
FIELDS = ("display_name", "state_code", "fee_per_worker_paise", "fee_per_day_paise", "visiting_fee_paise", "visit_bonus_paise",
          "min_wage_unskilled_inr",
          "min_wage_semi_skilled_inr", "min_wage_skilled_inr", "note")


def _row(c: CityConfig) -> dict:
    return {"key": c.key, **{f: getattr(c, f) for f in FIELDS}}


def refresh(db: Session) -> None:
    global _loaded_at
    rows = db.scalars(select(CityConfig)).all()
    if rows:
        pricing.set_city_rows(_row(c) for c in rows)
    trades = list(db.scalars(select(TradeSetting)))
    fees.set_trade_flags({t.trade: bool(t.gst_on_labour) for t in trades},
                         {t.trade: int(t.labour_gst_bp) for t in trades if t.labour_gst_bp is not None})
    trust.set_warranty_days({t.trade: int(t.warranty_days) for t in trades if t.warranty_days is not None})
    _loaded_at = time.monotonic()


def ensure_fresh(db: Session) -> None:
    if time.monotonic() - _loaded_at >= REFRESH_SECONDS:
        try:
            with db.begin_nested():
                refresh(db)
        except Exception:  # table not migrated yet (fresh DB during a migration): keep the seed values
            pass


def view(row: dict) -> dict:
    """App / admin shape (rupees for display; the server keeps paise)."""
    return {"key": row["key"], "display_name": row["display_name"], "state_code": row["state_code"],
            "fee_per_worker_inr": row["fee_per_worker_paise"] / 100, "fee_per_day_inr": row["fee_per_day_paise"] / 100,
            "fee_per_worker_paise": row["fee_per_worker_paise"], "fee_per_day_paise": row["fee_per_day_paise"],
            "visiting_fee_paise": int(row.get("visiting_fee_paise", 2000)), "visiting_fee_inr": int(row.get("visiting_fee_paise", 2000)) / 100,
            "visit_bonus_paise": int(row.get("visit_bonus_paise", 2000)), "visit_bonus_inr": int(row.get("visit_bonus_paise", 2000)) / 100,
            "min_wage": {"unskilled": row["min_wage_unskilled_inr"], "semi_skilled": row["min_wage_semi_skilled_inr"],
                         "skilled": row["min_wage_skilled_inr"]},
            "note": row["note"], "placeholder": "placeholder" in (row["note"] or "").lower()}


def public_config(city: str | None) -> dict:
    """GET /meta/city-config: everything the app needs to show prices for a city."""
    s = get_settings()
    row = pricing.city_row(city)
    return {**view(row), "city": city, "gst_rate_pct": s.gst_rate_pct, "fee_gst_exclusive": True,
            "card_charge_pct": s.card_charge_pct, "advance_pct": s.advance_pct, "trade_gst_on_labour": dict(fees.TRADE_GST),
            "trade_labour_gst_bp": {t.value: fees.trade_gst_bp(t.value) for t in Trade}, "labour_gst_bp": s.labour_gst_bp,
            "trade_skill": dict(pricing.TRADE_SKILL), "trade_warranty_days": {t.value: trust.WARRANTY_DAYS.get(t.value, 0) for t in Trade},
            "warranty_max_days": max(trust.WARRANTY_DAYS.values(), default=0)}


def list_cities(db: Session) -> list[dict]:
    refresh(db)
    return [view(r) for r in sorted(pricing.CITY_ROWS.values(), key=lambda r: (r["key"] != "default", r["key"]))]


def upsert_city(db: Session, admin: User, key: str, body: dict) -> dict:
    key = " ".join(key.strip().lower().split())
    if not key or len(key) > 40:
        raise AppError("err.validation", 422)
    c = db.get(CityConfig, key)
    if c is None:
        base = pricing.CITY_ROWS["default"]
        c = CityConfig(key=key, **{f: base[f] for f in FIELDS})
        c.display_name = key.title()
        db.add(c)
    for f in FIELDS:
        if f in body and body[f] is not None:
            setattr(c, f, body[f])
    if "state_code" in body:
        c.state_code = body["state_code"] or None
    if c.state_code and not (len(c.state_code) == 2 and c.state_code.isdigit()):
        raise AppError("err.validation", 422)
    for f in ("fee_per_worker_paise", "fee_per_day_paise", "visiting_fee_paise", "visit_bonus_paise"):
        if not 0 <= int(getattr(c, f)) <= 100_000:
            raise AppError("err.validation", 422)
    if int(c.visit_bonus_paise) > int(c.visiting_fee_paise):  # the worker's share can never exceed the visiting fee
        raise AppError("err.validation", 422)
    for f in ("min_wage_unskilled_inr", "min_wage_semi_skilled_inr", "min_wage_skilled_inr"):
        if not 100 <= int(getattr(c, f)) <= 10_000:
            raise AppError("err.validation", 422)
    db.flush()
    audit(db, actor_id=admin.id, action="city_config.updated", entity="city_config", entity_id=key,
          **{f: getattr(c, f) for f in FIELDS})
    refresh(db)
    return view(_row(c))


def list_trades(db: Session) -> list[dict]:
    refresh(db)
    notes = {t.trade: t.note for t in db.scalars(select(TradeSetting))}
    return [_trade_view(t.value, fees.TRADE_GST.get(t.value, False), fees.trade_gst_bp(t.value), notes.get(t.value),
                        trust.WARRANTY_DAYS.get(t.value, 0)) for t in Trade]


MAX_WARRANTY_DAYS = 90


def _trade_view(trade: str, flag: bool, bp: int, note: str | None, warranty_days: int = 0) -> dict:
    return {"trade": trade, "gst_on_labour": bool(flag), "labour_gst_bp": int(bp), "labour_gst_pct": int(bp) / 100,
            "note": note or "pending CA confirmation", "warranty_days": int(warranty_days),
            "warranty_default_days": trust.WARRANTY_DEFAULTS.get(trade, 0)}


def set_trade(db: Session, admin: User, trade: str, gst_on_labour: bool | None = None, labour_gst_bp: int | None = None,
              warranty_days: int | None = None) -> dict:
    """Flag a trade for "Govt GST on work" and/or set its rate (bp, 0-2800; default 500 = 5%, pending CA confirmation)
    and/or its free re-fix guarantee (days, 0-90). Only NEW payments use the new rate and only NEW hires get the new
    guarantee; stored payments keep their amounts and every earlier hire keeps the guarantee it was sold with."""
    if trade not in Trade._value2member_map_:
        raise AppError("err.not_found", 404)
    if labour_gst_bp is not None and not 0 <= int(labour_gst_bp) <= 2800:
        raise AppError("err.validation", 422)
    if warranty_days is not None and not 0 <= int(warranty_days) <= MAX_WARRANTY_DAYS:
        raise AppError("err.validation", 422)
    t = db.get(TradeSetting, trade)
    if t is None:
        t = TradeSetting(trade=trade, note="pending CA confirmation", gst_on_labour=fees.TRADE_GST.get(trade, False),
                         labour_gst_bp=get_settings().labour_gst_bp, warranty_days=trust.WARRANTY_DEFAULTS.get(trade, 0))
        db.add(t)
    if gst_on_labour is not None:
        t.gst_on_labour = bool(gst_on_labour)
    if labour_gst_bp is not None:
        t.labour_gst_bp = int(labour_gst_bp)
    if t.labour_gst_bp is None:
        t.labour_gst_bp = get_settings().labour_gst_bp
    if warranty_days is not None:
        t.warranty_days = int(warranty_days)
    if t.warranty_days is None:
        t.warranty_days = trust.WARRANTY_DEFAULTS.get(trade, 0)
    db.flush()
    audit(db, actor_id=admin.id, action="trade_setting.updated", entity="trade_setting", entity_id=trade,
          gst_on_labour=t.gst_on_labour, labour_gst_bp=t.labour_gst_bp, warranty_days=t.warranty_days)
    refresh(db)
    return _trade_view(trade, t.gst_on_labour, t.labour_gst_bp, t.note, t.warranty_days)

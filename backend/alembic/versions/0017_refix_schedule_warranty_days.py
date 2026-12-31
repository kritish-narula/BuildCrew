"""v1.2.3: shorter per-trade re-fix guarantee (admin-editable, frozen on each hire) + scheduled re-fix visits

* trade_settings.warranty_days: plumber / electrician / mason 7, carpenter / painter 3, helper 0.
* assignments.warranty_days: the guarantee a hire was SOLD with. Every existing hire is frozen here with the OLD
  per-trade days (plumber/electrician 30, carpenter/mason 15, painter 7, helper 0), so jobs sold before this change
  keep their 30-day guarantee and never silently shrink.
* assignments.refix_*: the re-fix scheduling state machine (domain/refix.py). Open re-fix visits created before this
  change were "instant" (the worker could set off at once): they become `scheduled` for "now" so nothing in flight breaks.
* worker_profiles.refix_declines: re-fix requests the worker said "can't do" to (or let lapse).

Revision ID: 0017
Revises: 0016
"""
from alembic import op
import sqlalchemy as sa


revision = '0017'
down_revision = '0016'
branch_labels = None
depends_on = None

NEW_DAYS = {"plumber": 7, "electrician": 7, "mason": 7, "carpenter": 3, "painter": 3, "helper": 0}
OLD_DAYS = {"plumber": 30, "electrician": 30, "carpenter": 15, "mason": 15, "painter": 7, "helper": 0}


def upgrade() -> None:
    op.add_column('trade_settings', sa.Column('warranty_days', sa.SmallInteger(), nullable=False, server_default='0'))
    for t, d in NEW_DAYS.items():
        op.execute(sa.text("UPDATE trade_settings SET warranty_days = :d WHERE trade = :t").bindparams(d=d, t=t))
    # a trade row that does not exist yet is created by the admin edit (domain/cities.set_trade) with the new default

    op.add_column('assignments', sa.Column('warranty_days', sa.SmallInteger(), nullable=True))
    for name, col in (
        ('refix_state', sa.String(16)), ('refix_requested_at', sa.DateTime(timezone=True)),
        ('refix_respond_by', sa.DateTime(timezone=True)), ('refix_reminded_at', sa.DateTime(timezone=True)),
        ('refix_window_until', sa.Date()), ('refix_slot', sa.String(10)),
        ('refix_slot_start', sa.DateTime(timezone=True)), ('refix_slot_end', sa.DateTime(timezone=True)),
        ('refix_pref', sa.String(40)), ('refix_decline_reason', sa.String(20)), ('refix_escalation', sa.String(20)),
    ):
        op.add_column('assignments', sa.Column(name, col, nullable=True))
    op.add_column('assignments', sa.Column('refix_rounds', sa.SmallInteger(), nullable=False, server_default='0'))
    op.add_column('assignments', sa.Column('refix_reschedules', sa.SmallInteger(), nullable=False, server_default='0'))
    op.add_column('assignments', sa.Column('refix_day_reminded', sa.Boolean(), nullable=False, server_default='false'))
    op.add_column('worker_profiles', sa.Column('refix_declines', sa.Integer(), nullable=False, server_default='0'))

    # Freeze the guarantee every existing hire was sold with (old per-trade days, max over the trades he did).
    conn = op.get_bind()
    rows = conn.execute(sa.text(
        "SELECT a.id, a.work_item_id, a.job_id, wp.trades FROM assignments a "
        "LEFT JOIN worker_profiles wp ON wp.user_id = a.worker_id WHERE a.kind = 'job'")).fetchall()
    items = conn.execute(sa.text("SELECT id, job_id, trade FROM work_items")).fetchall()
    by_id = {r[0]: str(r[2]) for r in items}
    by_job: dict = {}
    for r in items:
        by_job.setdefault(r[1], []).append(str(r[2]))
    for aid, wi, jid, mine in rows:
        if wi is not None:
            trades = [by_id[wi]] if wi in by_id else []
        else:
            job_trades = by_job.get(jid, [])
            trades = [t for t in job_trades if t in set(mine or [])] or job_trades
        days = max((OLD_DAYS.get(t, 0) for t in trades), default=0)
        conn.execute(sa.text("UPDATE assignments SET warranty_days = :d WHERE id = :i").bindparams(d=days, i=aid))
    # Re-fix visits already open (old instant flow): treat them as scheduled for now, so the worker can still go.
    conn.execute(sa.text(
        "UPDATE assignments SET refix_state = 'scheduled', refix_slot = 'exact', refix_requested_at = now(), "
        "refix_slot_start = now(), refix_slot_end = now() + interval '1 hour', refix_window_until = (now() AT TIME ZONE 'Asia/Kolkata')::date + 3 "
        "WHERE kind = 'refix' AND released_at IS NULL AND completed_at IS NULL"))


def downgrade() -> None:
    op.drop_column('worker_profiles', 'refix_declines')
    for name in ('refix_day_reminded', 'refix_reschedules', 'refix_rounds', 'refix_escalation', 'refix_decline_reason', 'refix_pref',
                 'refix_slot_end', 'refix_slot_start', 'refix_slot', 'refix_window_until', 'refix_reminded_at', 'refix_respond_by',
                 'refix_requested_at', 'refix_state', 'warranty_days'):
        op.drop_column('assignments', name)
    op.drop_column('trade_settings', 'warranty_days')

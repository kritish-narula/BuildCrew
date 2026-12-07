"""Money v2: city config, trade GST flags, fee breakdown on payments, worker GSTIN, cash wages + fee wallet, wage confirms

Revision ID: 0014
Revises: 0013
"""
from alembic import op
import sqlalchemy as sa


revision = '0014'
down_revision = '0013'
branch_labels = None
depends_on = None

# Seed copied from app/domain/pricing.CITY_SEED (migrations must not import app code that may change later).
CITIES = [
    ("default", "Other cities", None, 3000, 500, 783, 868, 954, "central-sphere placeholder - confirm"),
    ("delhi", "Delhi", "07", 5000, 500, 710, 784, 862, None),
    ("gurgaon", "Gurugram", "06", 5000, 500, 585, 645, 712, "Haryana: unskilled Rs 15,221/month / 26 days; semi/skilled derived - confirm"),
    ("faridabad", "Faridabad", "06", 5000, 500, 585, 645, 712, "Haryana: unskilled Rs 15,221/month / 26 days; semi/skilled derived - confirm"),
    ("noida", "Noida", "09", 5000, 500, 500, 550, 620, "placeholder - confirm"),
    ("ghaziabad", "Ghaziabad", "09", 5000, 500, 500, 550, 620, "placeholder - confirm"),
    ("jalandhar", "Jalandhar", "03", 3000, 500, 519, 560, 610, "placeholder - confirm"),
]
TRADES = [("plumber", True), ("carpenter", True), ("mason", False), ("electrician", False), ("painter", False), ("helper", False)]


def upgrade() -> None:
    now = sa.text("now()")
    city = op.create_table(
        'city_configs',
        sa.Column('key', sa.String(40), primary_key=True),
        sa.Column('display_name', sa.String(60), nullable=False),
        sa.Column('state_code', sa.String(2), nullable=True),
        sa.Column('fee_per_worker_paise', sa.BigInteger(), nullable=False),
        sa.Column('fee_per_day_paise', sa.BigInteger(), nullable=False),
        sa.Column('min_wage_unskilled_inr', sa.Integer(), nullable=False),
        sa.Column('min_wage_semi_skilled_inr', sa.Integer(), nullable=False),
        sa.Column('min_wage_skilled_inr', sa.Integer(), nullable=False),
        sa.Column('note', sa.String(200), nullable=True),
        sa.Column('updated_at', sa.DateTime(timezone=True), server_default=now, nullable=False),
    )
    op.bulk_insert(city, [dict(key=k, display_name=n, state_code=sc, fee_per_worker_paise=fw, fee_per_day_paise=fd,
                               min_wage_unskilled_inr=u, min_wage_semi_skilled_inr=ss, min_wage_skilled_inr=sk, note=note)
                          for k, n, sc, fw, fd, u, ss, sk, note in CITIES])
    trade = op.create_table(
        'trade_settings',
        sa.Column('trade', sa.String(20), primary_key=True),
        sa.Column('gst_on_labour', sa.Boolean(), nullable=False, server_default='false'),
        sa.Column('note', sa.String(200), nullable=True),
        sa.Column('updated_at', sa.DateTime(timezone=True), server_default=now, nullable=False),
    )
    op.bulk_insert(trade, [dict(trade=t, gst_on_labour=f, note="pending CA confirmation") for t, f in TRADES])

    for col in ('labour_paise', 'base_fee_paise', 'offer_discount_paise', 'fee_gst_paise', 'labour_gst_paise', 'card_charge_paise'):
        op.add_column('payments', sa.Column(col, sa.BigInteger(), nullable=False, server_default='0'))
    op.add_column('payments', sa.Column('days', sa.SmallInteger(), nullable=False, server_default='1'))
    op.add_column('payments', sa.Column('offer_code', sa.String(20), nullable=True))
    # Old rows: fee was GST-inclusive and flat; keep their totals readable (labour = payout, base fee = platform fee).
    op.execute("UPDATE payments SET labour_paise = worker_payout_paise, base_fee_paise = platform_fee_paise - urgent_fee_paise")

    op.add_column('worker_profiles', sa.Column('gstin', sa.String(15), nullable=True))
    op.add_column('jobs', sa.Column('wage_mode', sa.String(8), nullable=False, server_default='escrow'))
    op.add_column('disputes', sa.Column('kind', sa.String(14), nullable=False, server_default='work'))

    op.create_table(
        'fee_wallets',
        sa.Column('user_id', sa.Uuid(), sa.ForeignKey('users.id', ondelete='CASCADE'), primary_key=True),
        sa.Column('balance_paise', sa.BigInteger(), nullable=False, server_default='0'),
        sa.Column('updated_at', sa.DateTime(timezone=True), server_default=now, nullable=False),
    )
    op.create_table(
        'wallet_txns',
        sa.Column('id', sa.Uuid(), primary_key=True),
        sa.Column('user_id', sa.Uuid(), sa.ForeignKey('users.id', ondelete='CASCADE'), nullable=False),
        sa.Column('kind', sa.String(10), nullable=False),
        sa.Column('amount_paise', sa.BigInteger(), nullable=False),
        sa.Column('fee_paise', sa.BigInteger(), nullable=False, server_default='0'),
        sa.Column('gst_paise', sa.BigInteger(), nullable=False, server_default='0'),
        sa.Column('offer_code', sa.String(20), nullable=True),
        sa.Column('offer_paise', sa.BigInteger(), nullable=False, server_default='0'),
        sa.Column('job_id', sa.Uuid(), sa.ForeignKey('jobs.id', ondelete='SET NULL'), nullable=True),
        sa.Column('assignment_id', sa.Uuid(), sa.ForeignKey('assignments.id', ondelete='SET NULL'), nullable=True),
        sa.Column('day', sa.Date(), nullable=True),
        sa.Column('status', sa.String(8), nullable=False, server_default='done'),
        sa.Column('ref', sa.String(80), nullable=True),
        sa.Column('created_at', sa.DateTime(timezone=True), server_default=now, nullable=False),
    )
    op.create_index('ix_wallet_txns_user_id', 'wallet_txns', ['user_id'])
    op.create_index('uq_wallet_day_fee', 'wallet_txns', ['assignment_id', 'kind', 'day'], unique=True,
                    postgresql_where=sa.text("kind IN ('hire_fee', 'day_fee')"))
    op.create_table(
        'wage_confirms',
        sa.Column('id', sa.Uuid(), primary_key=True),
        sa.Column('assignment_id', sa.Uuid(), sa.ForeignKey('assignments.id', ondelete='CASCADE'), nullable=False),
        sa.Column('day', sa.Date(), nullable=False),
        sa.Column('amount_paise', sa.BigInteger(), nullable=False),
        sa.Column('status', sa.String(8), nullable=False),
        sa.Column('dispute_id', sa.Uuid(), sa.ForeignKey('disputes.id', ondelete='SET NULL'), nullable=True),
        sa.Column('created_at', sa.DateTime(timezone=True), server_default=now, nullable=False),
        sa.Column('updated_at', sa.DateTime(timezone=True), server_default=now, nullable=False),
        sa.UniqueConstraint('assignment_id', 'day', name='uq_wage_confirm_day'),
    )
    op.create_index('ix_wage_confirms_assignment_id', 'wage_confirms', ['assignment_id'])


def downgrade() -> None:
    op.drop_table('wage_confirms')
    op.drop_index('uq_wallet_day_fee', table_name='wallet_txns')
    op.drop_table('wallet_txns')
    op.drop_table('fee_wallets')
    op.drop_column('disputes', 'kind')
    op.drop_column('jobs', 'wage_mode')
    op.drop_column('worker_profiles', 'gstin')
    for col in ('offer_code', 'days', 'card_charge_paise', 'labour_gst_paise', 'fee_gst_paise', 'offer_discount_paise',
                'base_fee_paise', 'labour_paise'):
        op.drop_column('payments', col)
    op.drop_table('trade_settings')
    op.drop_table('city_configs')

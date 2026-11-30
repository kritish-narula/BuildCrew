"""worker availability, referrals + wallet credits, GST bills, billing details

Revision ID: 0010
Revises: 0009
"""
from alembic import op
import sqlalchemy as sa


revision = '0010'
down_revision = '0009'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column('users', sa.Column('referral_code', sa.String(length=16), nullable=True))
    op.add_column('users', sa.Column('device_id', sa.String(length=64), nullable=True))
    op.create_index('ix_users_referral_code', 'users', ['referral_code'], unique=True)
    op.create_index('ix_users_device_id', 'users', ['device_id'])
    op.add_column('customer_profiles', sa.Column('gstin', sa.String(length=15), nullable=True))
    op.add_column('customer_profiles', sa.Column('billing_address', sa.String(length=300), nullable=True))
    op.add_column('payments', sa.Column('referral_discount_paise', sa.BigInteger(), server_default='0', nullable=False))

    op.create_table(
        'worker_availability',
        sa.Column('id', sa.Uuid(), nullable=False),
        sa.Column('worker_id', sa.Uuid(), nullable=False),
        sa.Column('day', sa.Date(), nullable=False),
        sa.Column('state', sa.String(length=10), nullable=False),
        sa.Column('source', sa.String(length=10), server_default='manual', nullable=False),
        sa.Column('assignment_id', sa.Uuid(), nullable=True),
        sa.Column('updated_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
        sa.ForeignKeyConstraint(['worker_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['assignment_id'], ['assignments.id'], ondelete='SET NULL'),
        sa.PrimaryKeyConstraint('id'),
        sa.UniqueConstraint('worker_id', 'day', name='uq_worker_avail_day'),
    )
    op.create_index('ix_worker_availability_worker_id', 'worker_availability', ['worker_id'])

    op.create_table(
        'referrals',
        sa.Column('id', sa.Uuid(), nullable=False),
        sa.Column('referrer_id', sa.Uuid(), nullable=False),
        sa.Column('referee_id', sa.Uuid(), nullable=False),
        sa.Column('code', sa.String(length=16), nullable=False),
        sa.Column('role', sa.String(length=10), nullable=False),
        sa.Column('status', sa.String(length=14), server_default='joined', nullable=False),
        sa.Column('referee_device', sa.String(length=64), nullable=True),
        sa.Column('referrer_reward_paise', sa.BigInteger(), server_default='0', nullable=False),
        sa.Column('referee_reward_paise', sa.BigInteger(), server_default='0', nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
        sa.Column('first_job_at', sa.DateTime(timezone=True), nullable=True),
        sa.Column('rewarded_at', sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(['referrer_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['referee_id'], ['users.id'], ondelete='CASCADE'),
        sa.PrimaryKeyConstraint('id'),
        sa.UniqueConstraint('referee_id'),
    )
    op.create_index('ix_referrals_referrer_id', 'referrals', ['referrer_id'])
    op.create_index('ix_referrals_referee_device', 'referrals', ['referee_device'])

    op.create_table(
        'wallet_credits',
        sa.Column('id', sa.Uuid(), nullable=False),
        sa.Column('user_id', sa.Uuid(), nullable=False),
        sa.Column('kind', sa.String(length=24), nullable=False),
        sa.Column('amount_paise', sa.BigInteger(), nullable=False),
        sa.Column('referral_id', sa.Uuid(), nullable=True),
        sa.Column('payment_id', sa.Uuid(), nullable=True),
        sa.Column('created_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['referral_id'], ['referrals.id'], ondelete='SET NULL'),
        sa.ForeignKeyConstraint(['payment_id'], ['payments.id'], ondelete='SET NULL'),
        sa.PrimaryKeyConstraint('id'),
    )
    op.create_index('ix_wallet_credits_user_id', 'wallet_credits', ['user_id'])

    op.create_table(
        'bills',
        sa.Column('id', sa.Uuid(), nullable=False),
        sa.Column('bill_no', sa.String(length=24), nullable=False),
        sa.Column('fy', sa.String(length=4), nullable=False),
        sa.Column('seq', sa.Integer(), nullable=False),
        sa.Column('job_id', sa.Uuid(), nullable=False),
        sa.Column('assignment_id', sa.Uuid(), nullable=True),
        sa.Column('issued_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
        sa.ForeignKeyConstraint(['job_id'], ['jobs.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['assignment_id'], ['assignments.id'], ondelete='CASCADE'),
        sa.PrimaryKeyConstraint('id'),
        sa.UniqueConstraint('fy', 'seq', name='uq_bill_fy_seq'),
        sa.UniqueConstraint('job_id', 'assignment_id', name='uq_bill_scope'),
    )
    op.create_index('ix_bills_bill_no', 'bills', ['bill_no'], unique=True)
    op.create_index('ix_bills_job_id', 'bills', ['job_id'])
    op.create_index('uq_bill_job_scope', 'bills', ['job_id'], unique=True, postgresql_where=sa.text('assignment_id IS NULL'))


def downgrade() -> None:
    op.drop_table('bills')
    op.drop_table('wallet_credits')
    op.drop_table('referrals')
    op.drop_table('worker_availability')
    op.drop_column('payments', 'referral_discount_paise')
    op.drop_column('customer_profiles', 'billing_address')
    op.drop_column('customer_profiles', 'gstin')
    op.drop_index('ix_users_device_id', table_name='users')
    op.drop_index('ix_users_referral_code', table_name='users')
    op.drop_column('users', 'device_id')
    op.drop_column('users', 'referral_code')

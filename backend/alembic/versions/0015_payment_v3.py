"""Payment v3 ("25% advance" for single/homeowner jobs): visiting fee per city, advance/balance columns on payments

Revision ID: 0015
Revises: 0014
"""
from alembic import op
import sqlalchemy as sa


revision = '0015'
down_revision = '0014'
branch_labels = None
depends_on = None

BIG = ('advance_paise', 'balance_paise', 'visiting_fee_paise')


def upgrade() -> None:
    op.add_column('city_configs', sa.Column('visiting_fee_paise', sa.BigInteger(), nullable=False, server_default='5000'))
    op.add_column('city_configs', sa.Column('visit_bonus_paise', sa.BigInteger(), nullable=False, server_default='3000'))
    op.add_column('payments', sa.Column('scheme', sa.String(8), nullable=False, server_default='full'))
    for col in BIG:
        op.add_column('payments', sa.Column(col, sa.BigInteger(), nullable=False, server_default='0'))
    op.add_column('payments', sa.Column('balance_marked_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('payments', sa.Column('balance_method', sa.String(6), nullable=True))
    op.add_column('payments', sa.Column('balance_utr', sa.String(40), nullable=True))
    op.add_column('payments', sa.Column('balance_answer', sa.String(8), nullable=True))
    op.add_column('payments', sa.Column('balance_answered_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('payments', sa.Column('balance_reminded_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('payments', sa.Column('balance_dispute_id', sa.Uuid(), sa.ForeignKey('disputes.id', ondelete='SET NULL'), nullable=True))
    op.add_column('payments', sa.Column('advance_outcome', sa.String(14), nullable=True))
    op.create_table(
        'visit_bonuses',
        sa.Column('id', sa.Uuid(), primary_key=True),
        sa.Column('assignment_id', sa.Uuid(), sa.ForeignKey('assignments.id', ondelete='CASCADE'), nullable=False, unique=True),
        sa.Column('worker_id', sa.Uuid(), sa.ForeignKey('users.id'), nullable=False),
        sa.Column('amount_paise', sa.BigInteger(), nullable=False),
        sa.Column('status', sa.String(10), nullable=False, server_default='pending'),
        sa.Column('reason', sa.String(20), nullable=True),
        sa.Column('month', sa.String(7), nullable=True),
        sa.Column('earned_at', sa.DateTime(timezone=True), nullable=True),
        sa.Column('payout_id', sa.Uuid(), sa.ForeignKey('payouts.id', ondelete='SET NULL'), nullable=True),
        sa.Column('created_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
        sa.Column('updated_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
    )
    op.create_index('ix_visit_bonuses_worker_id', 'visit_bonuses', ['worker_id'])
    op.create_index('ix_visit_bonuses_month', 'visit_bonuses', ['month'])
    # Old rows keep scheme = 'full' (the whole price was escrowed): their release rules do not change.


def downgrade() -> None:
    op.drop_table('visit_bonuses')
    op.drop_column('city_configs', 'visit_bonus_paise')
    for col in ('advance_outcome', 'balance_dispute_id', 'balance_reminded_at', 'balance_answered_at', 'balance_answer',
                'balance_utr', 'balance_method', 'balance_marked_at', *BIG, 'scheme'):
        op.drop_column('payments', col)
    op.drop_column('city_configs', 'visiting_fee_paise')

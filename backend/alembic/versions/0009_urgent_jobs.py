"""urgent same-day jobs: job urgency window, quote expiry, urgent fee + created_at on payments

Revision ID: 0009
Revises: 0008
"""
from alembic import op
import sqlalchemy as sa


revision = '0009'
down_revision = '0008'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column('jobs', sa.Column('urgent', sa.Boolean(), server_default='false', nullable=False))
    op.add_column('jobs', sa.Column('urgent_until', sa.DateTime(timezone=True), nullable=True))
    op.add_column('jobs', sa.Column('urgent_lapsed_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('bids', sa.Column('expires_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('payments', sa.Column('urgent_fee_paise', sa.BigInteger(), server_default='0', nullable=False))
    op.add_column('payments', sa.Column('created_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False))
    op.create_index('ix_jobs_urgent', 'jobs', ['urgent'])


def downgrade() -> None:
    op.drop_index('ix_jobs_urgent', table_name='jobs')
    op.drop_column('payments', 'created_at')
    op.drop_column('payments', 'urgent_fee_paise')
    op.drop_column('bids', 'expires_at')
    op.drop_column('jobs', 'urgent_lapsed_at')
    op.drop_column('jobs', 'urgent_until')
    op.drop_column('jobs', 'urgent')

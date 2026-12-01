"""edit a posted job (jobs.edited_at, bids.edit_ack_at) + per-user notification preferences

Revision ID: 0011
Revises: 0010
"""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


revision = '0011'
down_revision = '0010'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column('jobs', sa.Column('edited_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('bids', sa.Column('edit_ack_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('users', sa.Column('notif_prefs', postgresql.JSONB(astext_type=sa.Text()), nullable=True))


def downgrade() -> None:
    op.drop_column('users', 'notif_prefs')
    op.drop_column('bids', 'edit_ack_at')
    op.drop_column('jobs', 'edited_at')

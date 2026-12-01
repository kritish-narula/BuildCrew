"""AI job summary columns on work_items

Revision ID: 0013
Revises: 0012
"""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


revision = '0013'
down_revision = '0012'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column('work_items', sa.Column('ai_summary', postgresql.JSONB(), nullable=True))
    op.add_column('work_items', sa.Column('ai_details', postgresql.JSONB(), nullable=True))
    op.add_column('work_items', sa.Column('ai_source', sa.String(length=10), nullable=True))
    op.add_column('work_items', sa.Column('ai_at', sa.DateTime(timezone=True), nullable=True))
    op.add_column('work_items', sa.Column('ai_summary_override', postgresql.JSONB(), nullable=True))
    op.add_column('work_items', sa.Column('ai_input_hash', sa.String(length=64), nullable=True))


def downgrade() -> None:
    for c in ('ai_input_hash', 'ai_summary_override', 'ai_at', 'ai_source', 'ai_details', 'ai_summary'):
        op.drop_column('work_items', c)

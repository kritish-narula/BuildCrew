"""worker job marks: hidden ("not interested" + reason) and saved-for-later jobs

Revision ID: 0012
Revises: 0011
"""
from alembic import op
import sqlalchemy as sa


revision = '0012'
down_revision = '0011'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        'worker_job_marks',
        sa.Column('id', sa.Uuid(), nullable=False),
        sa.Column('worker_id', sa.Uuid(), nullable=False),
        sa.Column('job_id', sa.Uuid(), nullable=False),
        sa.Column('kind', sa.String(length=8), nullable=False),
        sa.Column('reason', sa.String(length=16), nullable=True),
        sa.Column('created_at', sa.DateTime(timezone=True), server_default=sa.text('now()'), nullable=False),
        sa.ForeignKeyConstraint(['worker_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['job_id'], ['jobs.id'], ondelete='CASCADE'),
        sa.PrimaryKeyConstraint('id'),
        sa.UniqueConstraint('worker_id', 'job_id', 'kind', name='uq_worker_job_mark'),
    )
    op.create_index('ix_worker_job_marks_worker_id', 'worker_job_marks', ['worker_id'])
    op.create_index('ix_worker_job_marks_job_id', 'worker_job_marks', ['job_id'])


def downgrade() -> None:
    op.drop_index('ix_worker_job_marks_job_id', table_name='worker_job_marks')
    op.drop_index('ix_worker_job_marks_worker_id', table_name='worker_job_marks')
    op.drop_table('worker_job_marks')

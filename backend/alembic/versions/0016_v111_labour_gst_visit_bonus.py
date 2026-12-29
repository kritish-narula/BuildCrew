"""v1.1.1: per-trade labour GST rate (5%, CGST s.9(5)), visiting fee Rs 20, rating-based visit bonus (max Rs 20)

Revision ID: 0016
Revises: 0015
"""
from alembic import op
import sqlalchemy as sa


revision = '0016'
down_revision = '0015'
branch_labels = None
depends_on = None


def upgrade() -> None:
    # Labour GST rate per trade: every existing row (flagged or not) gets 500 bp = 5% (pending CA confirmation).
    op.add_column('trade_settings', sa.Column('labour_gst_bp', sa.Integer(), nullable=False, server_default='500'))
    op.execute("UPDATE trade_settings SET labour_gst_bp = 500")
    # The rate used on each payment. Old payments keep their stored amounts: their labour GST was 18%.
    op.add_column('payments', sa.Column('labour_gst_bp', sa.Integer(), nullable=False, server_default='0'))
    op.execute("UPDATE payments SET labour_gst_bp = 1800 WHERE labour_gst_paise > 0")
    # Visiting fee Rs 20 and max visit bonus Rs 20 in every city.
    op.execute("UPDATE city_configs SET visiting_fee_paise = 2000, visit_bonus_paise = 2000")
    op.alter_column('city_configs', 'visiting_fee_paise', server_default='2000')
    op.alter_column('city_configs', 'visit_bonus_paise', server_default='2000')
    # Rating-based visit bonus: max, stars, basis. Old earned / paid rows keep their flat amount (basis legacy);
    # old pending / forfeited rows become rating-based with their old amount as the max.
    op.add_column('visit_bonuses', sa.Column('max_paise', sa.BigInteger(), nullable=True))
    op.add_column('visit_bonuses', sa.Column('stars', sa.Float(), nullable=True))
    op.add_column('visit_bonuses', sa.Column('basis', sa.String(8), nullable=True))
    op.execute("UPDATE visit_bonuses SET max_paise = amount_paise")
    op.execute("UPDATE visit_bonuses SET basis = 'legacy' WHERE status IN ('earned', 'paid')")


def downgrade() -> None:
    op.drop_column('visit_bonuses', 'basis')
    op.drop_column('visit_bonuses', 'stars')
    op.drop_column('visit_bonuses', 'max_paise')
    op.alter_column('city_configs', 'visit_bonus_paise', server_default='3000')
    op.alter_column('city_configs', 'visiting_fee_paise', server_default='5000')
    op.drop_column('payments', 'labour_gst_bp')
    op.drop_column('trade_settings', 'labour_gst_bp')

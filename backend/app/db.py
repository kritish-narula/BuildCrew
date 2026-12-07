from collections.abc import Iterator

from sqlalchemy import create_engine
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from .config import get_settings

engine = create_engine(get_settings().database_url, pool_pre_ping=True)
SessionLocal = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)


class Base(DeclarativeBase):
    pass


def get_db() -> Iterator[Session]:
    db = SessionLocal()
    try:
        from .domain import cities  # local import: domain modules import db
        cities.ensure_fresh(db)  # city fees / wage floors / trade GST flags edited in admin (cached <= 30 s)
        yield db
    finally:
        db.close()

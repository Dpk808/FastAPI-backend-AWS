
import os
from dotenv import load_dotenv
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import NullPool

load_dotenv()

db_url = os.environ["DATABASE_URL"]

engine = create_engine(
    db_url,
    poolclass=NullPool
)

session = sessionmaker(
    autocommit=False,
    autoflush=False,
    bind=engine
)

"""Convert MovieLens 1M .dat files (Latin-1, "::") to UTF-8 CSV in ./import."""

from pathlib import Path

import pandas as pd
from tqdm import tqdm

DATA_DIR = Path("data")
IMPORT_DIR = Path("import")

FILES = [
    ("movies.dat", "movies.csv",
     ["movieId", "title", "genres"],
     ["movieId", "title", "genres"]),
    ("ratings.dat", "ratings.csv",
     ["userId", "movieId", "rating", "timestamp"],
     ["userId", "movieId", "rating", "timestamp"]),
    ("users.dat", "users.csv",
     ["userId", "gender", "age", "occupation", "zip"],
     ["userId", "gender", "age", "occupation"]),
]


def find_source(name: str) -> Path:
    """Locate the .dat file called name anywhere under ./data."""
    matches = list(DATA_DIR.rglob(name))
    if not matches:
        raise FileNotFoundError(f"{name} not found under {DATA_DIR}/")
    return matches[0]


def main() -> None:
    """Rewrite every .dat file as a UTF-8 CSV with a header row."""
    IMPORT_DIR.mkdir(exist_ok=True)

    for src_name, dst_name, columns, keep in tqdm(FILES, desc="Converting"):
        frame = pd.read_csv(
            find_source(src_name),
            sep="::",
            engine="python",
            encoding="latin-1",
            header=None,
            names=columns,
        )
        frame[keep].to_csv(IMPORT_DIR / dst_name, index=False,
                           encoding="utf-8")
        print(f"{src_name}: {len(frame)} rows -> import/{dst_name}")


if __name__ == "__main__":
    main()

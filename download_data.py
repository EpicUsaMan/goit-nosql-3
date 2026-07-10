"""Download MovieLens 1M from Kaggle into ./data (credentials via kaggle.json or .env)."""

import zipfile
from pathlib import Path

from dotenv import load_dotenv

load_dotenv()

DATASET = "odedgolden/movielens-1m-dataset"
DATA_DIR = Path("data")


def main() -> None:
    """Fetch and unpack the dataset; kaggle is imported after load_dotenv() so .env credentials apply."""
    from kaggle.api.kaggle_api_extended import KaggleApi

    api = KaggleApi()
    api.authenticate()

    DATA_DIR.mkdir(exist_ok=True)
    api.dataset_download_files(DATASET, path=str(DATA_DIR), quiet=False)

    archive = next(DATA_DIR.glob("*.zip"))
    with zipfile.ZipFile(archive) as zf:
        zf.extractall(DATA_DIR)
    archive.unlink()

    print(f"Dataset extracted to {DATA_DIR.resolve()}")


if __name__ == "__main__":
    main()

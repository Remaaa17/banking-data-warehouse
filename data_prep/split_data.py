"""Turn the Kaggle files into the project's source files.

    python data_prep/split_data.py --raw data/raw --out data

Add --from-month 2018_01 (and --to-month) to keep only part of the full dataset.

Reads from --raw:
    transactions_data.csv, train_fraud_labels.json, users_data.csv,
    cards_data.csv, mcc_codes.json

Writes to --out:
    landing/transactions/transactions_YYYY_MM.csv
    landing/fraud_labels/fraud_labels_YYYY_MM.json
    landing/reference/mcc_codes.json
    source/users.csv, source/cards.csv      (loaded into BankSource)
"""
import argparse
import csv
import re
import shutil
import sys
from pathlib import Path

HEADERS = {
    "transactions_data.csv": [
        "id", "date", "client_id", "card_id", "amount", "use_chip",
        "merchant_id", "merchant_city", "merchant_state", "zip", "mcc", "errors",
    ],
    "users_data.csv": [
        "id", "current_age", "retirement_age", "birth_year", "birth_month",
        "gender", "address", "latitude", "longitude", "per_capita_income",
        "yearly_income", "total_debt", "credit_score", "num_credit_cards",
    ],
    "cards_data.csv": [
        "id", "client_id", "card_brand", "card_type", "card_number", "expires",
        "cvv", "has_chip", "num_cards_issued", "credit_limit",
        "acct_open_date", "year_pin_last_changed", "card_on_dark_web",
    ],
}
JSON_FILES = ["train_fraud_labels.json", "mcc_codes.json"]
LABEL = re.compile(r'"(\d+)"\s*:\s*"(Yes|No)"')
MONTH = re.compile(r"\d{4}-(0[1-9]|1[0-2])-\d{2}")


def check_raw_files(raw: Path) -> None:
    """Stop early, with a clear message, if a file is missing or different."""
    missing = [n for n in [*HEADERS, *JSON_FILES] if not (raw / n).is_file()]
    if missing:
        raise SystemExit(f"Missing in {raw}: {', '.join(missing)}")
    for name, expected in HEADERS.items():
        with open(raw / name, newline="", encoding="utf-8-sig") as f:
            found = next(csv.reader(f), [])
        if found != expected:
            raise SystemExit(
                f"{name} has unexpected columns.\n  expected: {expected}\n  found:    {found}"
            )


def read_labels(path: Path, chunk_size: int = 1 << 22) -> bytearray:
    """Return an array where labels[transaction_id] is 0 none, 1 No, 2 Yes.

    The real file holds millions of labels in one JSON object. Reading it in
    pieces into one byte per id needs far less memory than json.load.
    """
    labels = bytearray()
    rest = ""
    with open(path, encoding="utf-8") as f:
        while chunk := f.read(chunk_size):
            text = rest + chunk
            end = 0
            for match in LABEL.finditer(text):
                tid = int(match[1])
                if tid >= len(labels):
                    labels.extend(bytes(tid + 1_000_000 - len(labels)))
                labels[tid] = 2 if match[2] == "Yes" else 1
                end = match.end()
            rest = text[end:]
    return labels


def split_transactions(raw: Path, landing: Path, labels: bytearray,
                       from_month: str = "0001_01", to_month: str = "9999_12") -> dict:
    """Write one CSV and one label file per month. Returns row counts."""
    tx_dir, label_dir = landing / "transactions", landing / "fraud_labels"
    tx_dir.mkdir(parents=True, exist_ok=True)
    label_dir.mkdir(parents=True, exist_ok=True)
    months = {}  # "2010_01" -> [csv file, csv writer, label file, label count]
    counts = {"transactions": 0, "labels": 0, "skipped": 0}
    header = HEADERS["transactions_data.csv"]
    try:
        with open(raw / "transactions_data.csv", newline="", encoding="utf-8-sig") as f:
            reader = csv.reader(f)
            next(reader)
            for row in reader:
                if len(row) != len(header) or not MONTH.match(row[1]):
                    raise SystemExit(f"Bad row near line {reader.line_num}: {row}")
                month = row[1][:7].replace("-", "_")
                if not from_month <= month <= to_month:
                    counts["skipped"] += 1
                    continue
                target = months.get(month)
                if target is None:
                    tx_file = open(tx_dir / f"transactions_{month}.csv", "w",
                                   newline="", encoding="utf-8")
                    label_file = open(label_dir / f"fraud_labels_{month}.json", "w",
                                      encoding="utf-8")
                    label_file.write("[")
                    target = months[month] = [tx_file, csv.writer(tx_file), label_file, 0]
                    target[1].writerow(header)
                target[1].writerow(row)
                counts["transactions"] += 1

                tid = int(row[0])
                label = labels[tid] if tid < len(labels) else 0
                if label:
                    target[2].write(
                        f'{"," if target[3] else ""}\n'
                        f'{{"transaction_id":{tid},"is_fraud":"{"Yes" if label == 2 else "No"}"}}'
                    )
                    target[3] += 1
                    counts["labels"] += 1
    finally:
        for tx_file, _, label_file, _ in months.values():
            tx_file.close()
            label_file.write("\n]\n")
            label_file.close()
    counts["months"] = len(months)
    return counts


def month_arg(text: str) -> str:
    if not re.fullmatch(r"\d{4}_(0[1-9]|1[0-2])", text):
        raise argparse.ArgumentTypeError(f"{text!r} is not a month like 2018_01")
    return text


def main(argv=None) -> dict:
    parser = argparse.ArgumentParser(description="Split the Kaggle files into monthly files.")
    parser.add_argument("--raw", type=Path, default=Path("data/raw"))
    parser.add_argument("--out", type=Path, default=Path("data"))
    parser.add_argument("--overwrite", action="store_true",
                        help="replace monthly files from an earlier run")
    parser.add_argument("--from-month", type=month_arg, default="0001_01",
                        help="first month to keep, for example 2018_01")
    parser.add_argument("--to-month", type=month_arg, default="9999_12",
                        help="last month to keep, for example 2019_12")
    args = parser.parse_args(argv)

    check_raw_files(args.raw)
    landing, source = args.out / "landing", args.out / "source"

    old = [*landing.glob("transactions/transactions_*.csv"),
           *landing.glob("fraud_labels/fraud_labels_*.json")]
    if old and not args.overwrite:
        raise SystemExit(f"{len(old)} monthly files already exist in {landing}. "
                         "Add --overwrite to replace them.")
    for path in old:
        path.unlink()

    print("Reading fraud labels ...")
    labels = read_labels(args.raw / "train_fraud_labels.json")
    print("Splitting transactions (the full dataset takes a few minutes) ...")
    counts = split_transactions(args.raw, landing, labels, args.from_month, args.to_month)

    (landing / "reference").mkdir(parents=True, exist_ok=True)
    source.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(args.raw / "mcc_codes.json", landing / "reference" / "mcc_codes.json")
    shutil.copyfile(args.raw / "users_data.csv", source / "users.csv")
    shutil.copyfile(args.raw / "cards_data.csv", source / "cards.csv")

    print(f"Done: {counts['transactions']:,} transactions and {counts['labels']:,} "
          f"labels in {counts['months']} months. "
          f"Skipped {counts['skipped']:,} transactions from other months.")
    return counts


if __name__ == "__main__":
    sys.exit(0 if main() else 1)

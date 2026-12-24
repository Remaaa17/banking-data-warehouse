"""Create a small invented dataset with the same format as the Kaggle files.

    python data_prep/make_sample.py --raw data/raw

It covers November 2012 to February 2013, so it has two months for the full
load and two for the incremental load. All people and cards are made up.
"""
import argparse
import csv
import json
import random
from datetime import datetime, timedelta
from pathlib import Path

from split_data import HEADERS, JSON_FILES

MCC = {
    "5411": "Grocery Stores, Supermarkets",
    "5541": "Service Stations",
    "5812": "Eating Places and Restaurants",
    "5912": "Drug Stores and Pharmacies",
    "4829": "Money Transfer",
}
CITIES = [("Houston", "TX", "77002.0"), ("Miami", "FL", "33101.0"),
          ("Chicago", "IL", "60601.0"), ("ONLINE", "", "")]
ERRORS = ["Insufficient Balance", "Bad PIN", "Bad PIN,Insufficient Balance"]


def write_csv(path: Path, header: list, rows: list) -> None:
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(header)
        writer.writerows(rows)


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(description="Create a small sample dataset.")
    parser.add_argument("--raw", type=Path, default=Path("data/raw"))
    raw = parser.parse_args(argv).raw
    existing = [n for n in [*HEADERS, *JSON_FILES] if (raw / n).exists()]
    if existing:
        raise SystemExit(f"{raw} already has {', '.join(existing)}. "
                         "Move them first so real data is not replaced.")
    raw.mkdir(parents=True, exist_ok=True)
    rnd = random.Random(42)

    users, cards = [], []
    for uid in range(1, 51):
        income = rnd.randint(20_000, 120_000)
        birth_year = rnd.randint(1940, 1992)
        users.append([
            uid, 2019 - birth_year, rnd.randint(60, 70), birth_year, rnd.randint(1, 12),
            rnd.choice(["Male", "Female"]), f"{rnd.randint(1, 999)} Sample Street",
            f"{rnd.uniform(25, 48):.2f}", f"{rnd.uniform(-122, -71):.2f}",
            f"${income // 2}", f"${income}", f"${rnd.randint(0, 150_000)}",
            rnd.randint(500, 850), 2,
        ])
        for _ in range(2):
            cards.append([
                len(cards) + 1, uid, rnd.choice(["Visa", "Mastercard"]),
                rnd.choice(["Debit", "Credit"]), f"0000{rnd.randrange(10**12):012d}",
                f"{rnd.randint(1, 12):02d}/2022", rnd.randint(100, 999), "YES", 1,
                f"${rnd.randint(1_000, 30_000)}", f"{rnd.randint(1, 12):02d}/2008",
                rnd.randint(2009, 2012), "No",
            ])

    transactions, labels = [], {}
    when, end, tid = datetime(2012, 11, 1), datetime(2013, 3, 1), 1000
    while when < end:
        card = rnd.choice(cards)
        merchant = rnd.randint(1, 40)
        city, state, zip_code = CITIES[merchant % len(CITIES)]
        amount = rnd.uniform(1, 300) * (-1 if rnd.random() < 0.05 else 1)
        transactions.append([
            tid, when.strftime("%Y-%m-%d %H:%M:%S"), card[1], card[0], f"${amount:.2f}",
            "Online Transaction" if city == "ONLINE" else "Swipe Transaction",
            merchant, city, state, zip_code, rnd.choice(list(MCC)),
            rnd.choice(ERRORS) if rnd.random() < 0.03 else "",
        ])
        if rnd.random() < 0.67:
            labels[str(tid)] = "Yes" if rnd.random() < 0.01 else "No"
        tid += 1
        when += timedelta(minutes=rnd.randint(10, 110))

    write_csv(raw / "users_data.csv", HEADERS["users_data.csv"], users)
    write_csv(raw / "cards_data.csv", HEADERS["cards_data.csv"], cards)
    write_csv(raw / "transactions_data.csv", HEADERS["transactions_data.csv"], transactions)
    (raw / "train_fraud_labels.json").write_text(json.dumps({"target": labels}), encoding="utf-8")
    (raw / "mcc_codes.json").write_text(json.dumps(MCC, indent=2), encoding="utf-8")
    print(f"Sample created in {raw}: {len(users)} customers, {len(cards)} cards, "
          f"{len(transactions):,} transactions.")


if __name__ == "__main__":
    main()

"""Run from the project folder: python -m unittest discover -s data_prep -v"""
import csv
import json
import tempfile
import unittest
from pathlib import Path

import make_sample
import split_data


def read_rows(path):
    with open(path, newline="", encoding="utf-8") as f:
        return list(csv.reader(f))


class SplitDataTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.raw, self.out = Path(temp.name, "raw"), Path(temp.name, "out")
        make_sample.main(["--raw", str(self.raw)])

    def split(self, *extra):
        return split_data.main(["--raw", str(self.raw), "--out", str(self.out), *extra])

    def test_no_transaction_is_lost_or_changed(self):
        self.split()
        original = read_rows(self.raw / "transactions_data.csv")[1:]
        files = sorted(self.out.glob("landing/transactions/*.csv"))
        self.assertEqual([f.stem[-7:] for f in files],
                         ["2012_11", "2012_12", "2013_01", "2013_02"])
        self.assertEqual([r for f in files for r in read_rows(f)[1:]], original)

    def test_each_file_holds_only_its_own_month(self):
        self.split()
        for f in self.out.glob("landing/transactions/*.csv"):
            month = f.stem[-7:].replace("_", "-")
            self.assertEqual({r[1][:7] for r in read_rows(f)[1:]}, {month})

    def test_labels_match_and_missing_labels_stay_missing(self):
        self.split()
        original = json.loads((self.raw / "train_fraud_labels.json").read_text())["target"]
        result = {}
        for f in self.out.glob("landing/fraud_labels/*.json"):
            for item in json.loads(f.read_text()):
                result[str(item["transaction_id"])] = item["is_fraud"]
        self.assertEqual(result, original)
        self.assertLess(len(result), len(read_rows(self.raw / "transactions_data.csv")) - 1)

    def test_labels_cut_between_chunks_are_still_read(self):
        path = self.raw / "train_fraud_labels.json"
        self.assertEqual(split_data.read_labels(path, chunk_size=7), split_data.read_labels(path))

    def test_unsorted_transactions_still_split(self):
        path = self.raw / "transactions_data.csv"
        rows = read_rows(path)
        make_sample.write_csv(path, rows[0], rows[:0:-1])
        self.assertEqual(self.split()["transactions"], len(rows) - 1)

    def test_month_filter_keeps_only_the_chosen_months(self):
        everything = self.split()["transactions"]
        self.out = self.out.with_name("filtered")
        counts = self.split("--from-month", "2012_12", "--to-month", "2013_01")
        files = sorted(f.stem[-7:] for f in self.out.glob("landing/*/*_20*"))
        self.assertEqual(files, ["2012_12", "2012_12", "2013_01", "2013_01"])
        self.assertEqual(counts["transactions"] + counts["skipped"], everything)

    def test_wrong_month_format_is_reported(self):
        with self.assertRaises(SystemExit):
            self.split("--from-month", "2012-12")

    def test_second_run_needs_overwrite(self):
        first = self.split()
        with self.assertRaises(SystemExit):
            self.split()
        self.assertEqual(self.split("--overwrite"), first)

    def test_changed_columns_are_reported(self):
        path = self.raw / "cards_data.csv"
        path.write_text(path.read_text().replace("cvv", "cvc", 1))
        with self.assertRaisesRegex(SystemExit, "cards_data.csv has unexpected columns"):
            self.split()

    def test_sample_never_replaces_existing_files(self):
        with self.assertRaises(SystemExit):
            make_sample.main(["--raw", str(self.raw)])


if __name__ == "__main__":
    unittest.main()

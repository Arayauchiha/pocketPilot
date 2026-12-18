from __future__ import annotations

import json
from pathlib import Path

from backend.models import RailType, Transaction, TxnType


DATA_PATH = Path(__file__).resolve().parents[1] / "data" / "sample_transactions.json"


def test_sample_transactions_schema_and_scenarios() -> None:
    raw = json.loads(DATA_PATH.read_text(encoding="utf-8"))
    assert raw["schema"] == "ReBIT-AA-deposit_v2.0.0"
    txns = [Transaction.model_validate(item) for item in raw["transactions"]]

    assert len(txns) == 30

    # ₹18,000 allowance from parents on the 1st (CREDIT, BANK)
    allowance = [
        t for t in txns
        if t.type == TxnType.CREDIT and t.rail == RailType.BANK and t.amount_paisa == 1_800_000 and t.timestamp.day == 1
    ]
    assert len(allowance) == 1

    # ₹8,000 rent on the 5th (DEBIT, BANK)
    rent = [
        t for t in txns
        if t.type == TxnType.DEBIT and t.rail == RailType.BANK and t.amount_paisa == 800_000 and t.timestamp.day == 5
    ]
    assert len(rent) == 1

    # ₹700 Wi-Fi/broadband (MCC 4814)
    wifi = [t for t in txns if t.mcc == "4814" and t.amount_paisa == 70_000]
    assert len(wifi) == 1

    # Late-night food delivery (MCC 5814 / 5812)
    late_food = [
        t for t in txns
        if t.mcc in ("5814", "5812") and (t.timestamp.hour >= 22 or t.timestamp.hour <= 2)
    ]
    assert len(late_food) >= 4

    # Metro/auto commutes (MCC 4111 / 4121)
    commutes = [t for t in txns if t.mcc in ("4111", "4121")]
    assert len(commutes) >= 4

    # At least 4 ambiguous kirana (MCC 5411) and P2P (MCC 0000) transactions
    kirana = [t for t in txns if t.mcc == "5411"]
    p2p_debits = [t for t in txns if t.mcc == "0000" and t.type == TxnType.DEBIT]
    assert len(kirana) >= 4
    assert len(p2p_debits) >= 4

    # 1 big impulse purchase (₹2,400–₹3,500)
    impulse = [t for t in txns if 240_000 <= t.amount_paisa <= 350_000]
    assert len(impulse) == 1

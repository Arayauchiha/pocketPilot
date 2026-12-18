from __future__ import annotations

import json
from datetime import date, datetime, timezone
from pathlib import Path
from types import SimpleNamespace
from typing import Any, List

import pytest
from pydantic import ValidationError

from backend.ai.copilot import (
    CategorizationResult,
    MissingGeminiAPIKeyError,
    OnboardingPlan,
    RealityCheckResponse,
    disambiguate_transaction,
    generate_reality_check,
    parse_onboarding_prompt,
)
from backend.engine.wallet_engine import (
    allocate_onboarding_envelopes,
    calculate_safe_to_spend,
    create_wallet,
    spend_from_envelope,
)
from backend.models import EnvelopeName, SpendStatus, Transaction


class _MockModels:
    def __init__(self, response_text: str | None = None, parsed: Any = None) -> None:
        self._response_text = response_text
        self._parsed = parsed
        self.calls: List[dict[str, Any]] = []

    def generate_content(self, *, model: str, contents: str, config: Any) -> Any:
        self.calls.append({"model": model, "contents": contents, "config": config})
        return SimpleNamespace(text=self._response_text, parsed=self._parsed)


class _MockGeminiClient:
    def __init__(self, response_text: str | None = None, parsed: Any = None) -> None:
        self.models = _MockModels(response_text=response_text, parsed=parsed)


def test_missing_api_key_raises(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    with pytest.raises(MissingGeminiAPIKeyError):
        parse_onboarding_prompt("18k milta hai mahine ka")

    monkeypatch.setenv("GEMINI_API_KEY", "your_key_here")
    with pytest.raises(MissingGeminiAPIKeyError):
        parse_onboarding_prompt("18k milta hai mahine ka")


def test_parse_onboarding_prompt_and_wire_to_engine() -> None:
    mock_json = json.dumps(
        {
            "monthly_allowance_paisa": 1800000,
            "fixed_bills": [
                {"name": "PG Rent", "amount_paisa": 800000},
                {"name": "Wi-Fi", "amount_paisa": 70000},
            ],
            "goal_name": "Goa Trip",
            "goal_amount_paisa": 300000,
            "goal_deadline_days": 30,
            "spending_weakness": "Late-night Swiggy/Zomato orders",
            "reasoning_summary": "Parsed ₹18,000 allowance, ₹8,700 fixed bills, and ₹3,000 Goa goal.",
        }
    )
    client = _MockGeminiClient(response_text=mock_json)
    plan = parse_onboarding_prompt(
        "Bhai mahine ka 18k aata hai ghar se, 8k PG rent aur 700 wifi. Goa ke liye 3k bachana hai.",
        client=client,
        model="gemini-2.5-flash",
    )

    assert isinstance(plan, OnboardingPlan)
    assert plan.monthly_allowance_paisa == 1_800_000
    assert sum(b.amount_paisa for b in plan.fixed_bills) == 870_000
    assert client.models.calls[0]["config"].response_schema is OnboardingPlan

    # Wire parsed numbers deterministically into wallet_engine
    wallet = create_wallet("u_demo", bank_vault_paisa=plan.monthly_allowance_paisa)
    spendable = plan.monthly_allowance_paisa - sum(b.amount_paisa for b in plan.fixed_bills) - plan.goal_amount_paisa
    assert spendable == 630_000
    wallet = allocate_onboarding_envelopes(
        wallet,
        {
            EnvelopeName.FOOD: 300_000,
            EnvelopeName.COMMUTE: 100_000,
            EnvelopeName.ESSENTIALS: 80_000,
            EnvelopeName.LIFESTYLE: 100_000,
            EnvelopeName.BUFFER: 50_000,
            EnvelopeName.GOAL_POCKET: plan.goal_amount_paisa,
        },
    )
    assert wallet.bank_vault_paisa == 870_000  # Rent + Wi-Fi isolated in Bank Vault
    assert wallet.wallet_balance_paisa == 930_000


def test_disambiguate_transaction_late_night_kirana() -> None:
    data_path = Path(__file__).resolve().parents[1] / "data" / "sample_transactions.json"
    raw = json.loads(data_path.read_text(encoding="utf-8"))
    txns = [Transaction.model_validate(item) for item in raw["transactions"]]
    late_kirana = next(t for t in txns if t.txn_id == "txn_011")

    mock_json = json.dumps(
        {
            "envelope": "LIFESTYLE",
            "confidence": 0.88,
            "reason": "11:18 PM kirana purchase for late-night snacks rather than morning groceries.",
        }
    )
    client = _MockGeminiClient(response_text=mock_json)
    result = disambiguate_transaction(late_kirana, txns[:10], client=client)

    assert isinstance(result, CategorizationResult)
    assert result.envelope == EnvelopeName.LIFESTYLE
    assert 0.0 <= result.confidence <= 1.0
    assert "local hour: 23" in client.models.calls[0]["contents"]
    assert client.models.calls[0]["config"].response_schema is CategorizationResult


def test_generate_reality_check_uses_engine_numbers() -> None:
    now = datetime(2026, 12, 18, 19, 20, tzinfo=timezone.utc)
    wallet = create_wallet(
        "u_demo",
        bank_vault_paisa=1_800_000,
        month_end_date=date(2026, 12, 31),
    )
    wallet = allocate_onboarding_envelopes(
        wallet,
        {
            EnvelopeName.FOOD: 150_000,
            EnvelopeName.LIFESTYLE: 50_000,
            EnvelopeName.BUFFER: 30_000,
            EnvelopeName.GOAL_POCKET: 300_000,
        },
        now=now,
    )
    _, spend_res = spend_from_envelope(
        wallet,
        amount_paisa=289_900,
        target_envelope=EnvelopeName.LIFESTYLE,
        description="Snitch Apparel Jacket",
        now=now,
    )
    assert spend_res.status == SpendStatus.REQUIRES_REALITY_CHECK
    safe_summary = calculate_safe_to_spend(wallet, as_of_date=date(2026, 12, 18))

    mock_json = json.dumps(
        {
            "message": (
                "This ₹2,899.00 jacket exceeds your Lifestyle + Buffer envelopes by ₹2,099.00. "
                "With 14 days left and ₹164.28/day safe-to-spend, buying it now would dip into your Goal Pocket."
            ),
            "options": [
                {
                    "title": "Cool-off for 48 hours",
                    "action_hint": "Keep Goal Pocket untouched and revisit after weekend.",
                    "amount_paisa": 0,
                },
                {
                    "title": "Shift from Food & delay",
                    "action_hint": "Rebalance ₹1,000.00 from Food only if you cook at PG this week.",
                    "amount_paisa": 100000,
                },
            ],
        }
    )
    client = _MockGeminiClient(response_text=mock_json)
    rc = generate_reality_check("Snitch Apparel Jacket", spend_res, safe_summary, client=client)

    assert isinstance(rc, RealityCheckResponse)
    assert len(rc.options) == 2
    prompt_sent = client.models.calls[0]["contents"]
    assert "₹2899.00" in prompt_sent
    assert "Days remaining in month: 14" in prompt_sent
    assert client.models.calls[0]["config"].response_schema is RealityCheckResponse


def test_invalid_copilot_schema_raises_validation_error() -> None:
    bad_json = json.dumps({"envelope": "FOOD", "confidence": 1.5, "reason": "Bad confidence"})
    client = _MockGeminiClient(response_text=bad_json)
    txn = Transaction(
        txn_id="t1",
        timestamp=datetime(2026, 12, 18, 23, 0, tzinfo=timezone.utc),
        type="DEBIT",
        mode="UPI",
        rail="WALLET",
        amount_paisa=14000,
        mcc="5411",
        merchant_name="Sharma Kirana",
        narration="Snacks",
    )
    with pytest.raises(ValidationError):
        disambiguate_transaction(txn, [], client=client)

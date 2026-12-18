from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from backend.ai import copilot
from backend.ai.copilot import (
    CategorizationResult,
    FixedBill,
    MissingGeminiAPIKeyError,
    OnboardingPlan,
    RealityCheckOption,
    RealityCheckResponse,
)
from backend.api.main import app, reset_wallet_state
from backend.models import EMandateStatus, EnvelopeName, SpendStatus, TrustMode


@pytest.fixture(autouse=True)
def _reset_state() -> None:
    reset_wallet_state()


client = TestClient(app)


def test_health_and_initial_state() -> None:
    res = client.get("/health")
    assert res.status_code == 200
    assert res.json()["status"] == "ok"

    state_res = client.get("/state")
    assert state_res.status_code == 200
    body = state_res.json()
    assert body["wallet"]["bank_vault_paisa"] == 800_000
    assert body["wallet"]["wallet_balance_paisa"] == 1_000_000
    assert body["safe_to_spend"]["days_remaining"] >= 1


def test_onboard_endpoint(monkeypatch: pytest.MonkeyPatch) -> None:
    fake_plan = OnboardingPlan(
        monthly_allowance_paisa=1_800_000,
        fixed_bills=[
            FixedBill(name="Rent", amount_paisa=800_000),
            FixedBill(name="Wi-Fi", amount_paisa=70_000),
        ],
        goal_name="Goa Trip",
        goal_amount_paisa=300_000,
        goal_deadline_days=30,
        spending_weakness="Late-night Swiggy",
        reasoning_summary="Parsed ₹18k allowance with ₹8.7k fixed bills and ₹3k Goa goal.",
    )
    monkeypatch.setattr(copilot, "parse_onboarding_prompt", lambda raw_text: fake_plan)

    res = client.post(
        "/onboard",
        json={"raw_text": "18k milta hai, 8k rent, 700 wifi, 3k Goa", "kyc_level": "FULL_KYC"},
    )
    assert res.status_code == 200
    data = res.json()
    assert data["plan"]["monthly_allowance_paisa"] == 1_800_000
    assert data["wallet"]["bank_vault_paisa"] == 870_000
    assert data["wallet"]["wallet_balance_paisa"] == 930_000


def test_onboard_without_api_key_uses_offline_stub(monkeypatch: pytest.MonkeyPatch) -> None:
    # TEMP(no-gemini): when Gemini is set up, restore the old test that expects a 503 here.
    def _raise(_: str) -> OnboardingPlan:
        raise MissingGeminiAPIKeyError("Missing GEMINI_API_KEY")

    monkeypatch.setattr(copilot, "parse_onboarding_prompt", _raise)
    res = client.post(
        "/onboard",
        json={"raw_text": "Ghar se 18k aata hai. 8k PG rent aur 700 wifi. Goa trip ke liye 30 din mein 3k bachana hai."},
    )
    assert res.status_code == 200
    plan = res.json()["plan"]
    assert plan["monthly_allowance_paisa"] == 1_800_000
    assert sum(b["amount_paisa"] for b in plan["fixed_bills"]) == 870_000
    assert plan["goal_amount_paisa"] == 300_000

    res = client.post("/onboard", json={"raw_text": "I want to save for a trip"})
    assert res.status_code == 422


def test_new_user_and_demo_dev_endpoints() -> None:
    # TEMP(new-user-testing)
    state = client.post("/dev/reset-new-user").json()["wallet"]
    assert state["wallet_balance_paisa"] == 0
    assert state["action_log"] == []
    state = client.post("/dev/load-demo").json()["wallet"]
    assert state["action_log"][0]["action_type"] == "ONBOARDING_ALLOCATION"


def test_transactions_and_categorize(monkeypatch: pytest.MonkeyPatch) -> None:
    list_res = client.get("/transactions?limit=5")
    assert list_res.status_code == 200
    assert len(list_res.json()["transactions"]) == 5

    monkeypatch.setattr(
        copilot,
        "disambiguate_transaction",
        lambda txn, recent: CategorizationResult(
            envelope=EnvelopeName.LIFESTYLE,
            confidence=0.91,
            reason="Late-night kirana snack spend.",
        ),
    )
    cat_res = client.post("/transactions/categorize", json={"txnId": "txn_011"})
    assert cat_res.status_code == 200
    assert cat_res.json()["envelope"] == "LIFESTYLE"

    not_found = client.post("/transactions/categorize", json={"txnId": "does_not_exist"})
    assert not_found.status_code == 404


def test_simulate_purchase_and_revert(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        copilot,
        "generate_reality_check",
        lambda desc, spend_res, safe: RealityCheckResponse(
            message="This ₹2,400 spend exceeds Lifestyle + Buffer by ₹900. Wait 48h to protect your Goa goal.",
            options=[
                RealityCheckOption(title="Cool-off 48h", action_hint="Skip for now", amount_paisa=0),
                RealityCheckOption(title="Shift from Food", action_hint="Rebalance ₹900", amount_paisa=90_000),
            ],
        ),
    )

    # Dry-run impulse purchase exceeding LIFESTYLE (₹1,000) + BUFFER (₹500)
    sim_res = client.post(
        "/simulate-purchase",
        json={
            "purchase_desc": "Snitch sneakers",
            "amount_paisa": 240_000,
            "envelope": "LIFESTYLE",
            "remaining_days": 13,
        },
    )
    assert sim_res.status_code == 200
    sim_data = sim_res.json()
    assert sim_data["spend_result"]["status"] == SpendStatus.REQUIRES_REALITY_CHECK.value
    assert sim_data["spend_result"]["shortfall_paisa"] == 90_000
    assert len(sim_data["reality_check"]["options"]) == 2

    # Commit a smaller valid purchase and then 1-tap revert it
    commit_res = client.post(
        "/simulate-purchase",
        json={
            "purchase_desc": "Coffee",
            "amount_paisa": 20_000,
            "envelope": "LIFESTYLE",
            "remaining_days": 13,
            "commit": True,
        },
    )
    assert commit_res.status_code == 200
    action_id = commit_res.json()["spend_result"]["action_ids"][0]
    assert commit_res.json()["wallet"]["wallet_balance_paisa"] == 980_000

    rev_res = client.post(f"/revert/{action_id}")
    assert rev_res.status_code == 200
    assert rev_res.json()["wallet"]["wallet_balance_paisa"] == 1_000_000

    # Reverting again returns 400; unknown action returns 404
    assert client.post(f"/revert/{action_id}").status_code == 400
    assert client.post("/revert/act_missing").status_code == 404


def test_trust_mode_and_emandate_24h_flow() -> None:
    trust_res = client.post("/trust-mode", json={"trust_mode": TrustMode.AUTOPILOT.value})
    assert trust_res.status_code == 200
    assert trust_res.json()["wallet"]["trust_mode"] == "AUTOPILOT"

    # Exceeding ₹15,000/tx cap returns 400
    bad_sched = client.post(
        "/emandate/schedule",
        json={"amount_paisa": 1_500_001, "target_envelope": "FOOD", "one_time_pin_verified": True},
    )
    assert bad_sched.status_code == 400

    sched_res = client.post(
        "/emandate/schedule",
        json={"amount_paisa": 200_000, "target_envelope": "FOOD", "one_time_pin_verified": True},
    )
    assert sched_res.status_code == 200
    mandate_id = sched_res.json()["mandate"]["mandate_id"]
    assert sched_res.json()["mandate"]["status"] == EMandateStatus.PENDING_NOTICE.value

    # Immediate execution blocked by 24h pre-debit notice (400)
    early_exec = client.post(f"/emandate/{mandate_id}/execute", json={"simulate_hours_elapsed": 1})
    assert early_exec.status_code == 400

    # Execution after +24h succeeds
    ok_exec = client.post(f"/emandate/{mandate_id}/execute", json={"simulate_hours_elapsed": 24})
    assert ok_exec.status_code == 200
    assert ok_exec.json()["mandate"]["status"] == EMandateStatus.COMPLETED.value
    assert ok_exec.json()["wallet"]["wallet_balance_paisa"] == 1_200_000

    # Unknown mandate returns 404
    assert client.post("/emandate/em_missing/execute").status_code == 404


def test_mandate_cap_pause_and_skip() -> None:
    # Lower the per-reload limit: a reload above it is refused
    res = client.post("/mandate-settings", json={"autopay_cap_paisa": 500_000})
    assert res.status_code == 200
    assert res.json()["wallet"]["autopay_cap_paisa"] == 500_000
    res = client.post(
        "/emandate/schedule",
        json={"amount_paisa": 600_000, "target_envelope": "FOOD", "one_time_pin_verified": True},
    )
    assert res.status_code == 400

    # Out-of-range limits are rejected
    assert client.post("/mandate-settings", json={"autopay_cap_paisa": 10_000}).status_code == 400
    assert client.post("/mandate-settings", json={"autopay_cap_paisa": 2_000_000}).status_code == 400

    # Schedule within the limit, then skip it: no debit, cannot execute afterwards
    res = client.post(
        "/emandate/schedule",
        json={"amount_paisa": 400_000, "target_envelope": "FOOD", "one_time_pin_verified": True},
    )
    assert res.status_code == 200
    mandate_id = res.json()["mandate"]["mandate_id"]
    vault_before = res.json()["wallet"]["bank_vault_paisa"]

    res = client.post(f"/emandate/{mandate_id}/skip")
    assert res.status_code == 200
    assert res.json()["mandate"]["status"] == EMandateStatus.CANCELLED.value
    assert res.json()["wallet"]["bank_vault_paisa"] == vault_before
    assert res.json()["wallet"]["action_log"][-1]["action_type"] == "TOPUP_SKIPPED"

    res = client.post(f"/emandate/{mandate_id}/execute", json={"simulate_hours_elapsed": 24})
    assert res.status_code == 400
    assert client.post("/emandate/does_not_exist/skip").status_code == 404

    # Pausing blocks new reloads; resuming allows them again
    res = client.post("/mandate-settings", json={"paused": True})
    assert res.json()["wallet"]["mandate_paused"] is True
    res = client.post(
        "/emandate/schedule",
        json={"amount_paisa": 100_000, "target_envelope": "FOOD", "one_time_pin_verified": True},
    )
    assert res.status_code == 400
    client.post("/mandate-settings", json={"paused": False})
    res = client.post(
        "/emandate/schedule",
        json={"amount_paisa": 100_000, "target_envelope": "FOOD", "one_time_pin_verified": True},
    )
    assert res.status_code == 200

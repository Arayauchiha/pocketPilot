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
    monkeypatch.setattr(copilot, "parse_onboarding_prompt", lambda raw_text, **kwargs: fake_plan)

    res = client.post(
        "/onboard",
        json={"raw_text": "18k milta hai, 8k rent, 700 wifi, 3k Goa", "kyc_level": "FULL_KYC"},
    )
    assert res.status_code == 200
    data = res.json()
    assert data["plan"]["monthly_allowance_paisa"] == 1_800_000
    assert data["bank_reserve_paisa"] == 180_000
    assert data["wallet"]["bank_vault_paisa"] == 1_050_000
    assert data["wallet"]["wallet_balance_paisa"] == 750_000


def test_onboard_without_api_key_uses_offline_stub(monkeypatch: pytest.MonkeyPatch) -> None:
    # TEMP(no-gemini): when Gemini is set up, restore the old test that expects a 503 here.
    def _raise(_: str, **kwargs: object) -> OnboardingPlan:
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

    # Commit a smaller valid purchase (real merchant payments are NOT reversible)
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
    spend_action_id = commit_res.json()["spend_result"]["action_ids"][0]
    assert commit_res.json()["wallet"]["wallet_balance_paisa"] == 980_000
    assert client.post(f"/revert/{spend_action_id}").status_code == 400

    # Internal envelope shift IS 1-tap reversible
    shift_res = client.post(
        "/shift",
        json={
            "from_envelope": "LIFESTYLE",
            "to_envelope": "FOOD",
            "amount_paisa": 30_000,
            "reason": "Rebalance",
        },
    )
    assert shift_res.status_code == 200
    shift_action_id = shift_res.json()["wallet"]["action_log"][-1]["action_id"]

    rev_res = client.post(f"/revert/{shift_action_id}")
    assert rev_res.status_code == 200
    assert rev_res.json()["wallet"]["envelopes"]["LIFESTYLE"]["balance_paisa"] == 80_000

    # Reverting again returns 400; unknown action returns 404
    assert client.post(f"/revert/{shift_action_id}").status_code == 400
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


def test_goals_and_ai_pulse_and_shift(monkeypatch: pytest.MonkeyPatch) -> None:
    from datetime import date, timedelta
    from backend.ai.copilot import CategorizedHighlight, SpendPulseResponse

    target_date = (date.today() + timedelta(days=60)).isoformat()
    goal_res = client.post(
        "/goals",
        json={
            "name": "PS5",
            "target_amount_paisa": 5_000_000,
            "target_date": target_date,
            "initial_deposit_paisa": 200_000,
        },
    )
    assert goal_res.status_code == 200
    g_data = goal_res.json()
    assert g_data["goal"]["name"] == "PS5"
    assert g_data["goal"]["daily_saving_needed_paisa"] > 0
    assert len(g_data["wallet"]["goals"]) == 1

    monkeypatch.setattr(
        copilot,
        "generate_spend_pulse",
        lambda wallet, safe, txns: SpendPulseResponse(
            headline="Late-night orders are eating your Food envelope.",
            insight="4 of your last 6 food orders were after 11 PM (₹1,183). Shift ₹300 from Lifestyle to stay safe.",
            suggested_action_title="Shift ₹300 from Lifestyle → Food",
            shift_from=EnvelopeName.LIFESTYLE,
            shift_to=EnvelopeName.FOOD,
            shift_amount_paisa=30_000,
            highlights=[
                CategorizedHighlight(
                    txn_id="txn_011",
                    merchant_name="Sharma 24x7 Kirana",
                    amount_paisa=14_000,
                    envelope=EnvelopeName.LIFESTYLE,
                    reason="11:18 PM snacks, not morning groceries.",
                )
            ],
        ),
    )
    pulse_res = client.get("/ai/pulse")
    assert pulse_res.status_code == 200
    assert pulse_res.json()["shift_amount_paisa"] == 30_000

    shift_res = client.post(
        "/shift",
        json={
            "from_envelope": "LIFESTYLE",
            "to_envelope": "FOOD",
            "amount_paisa": 30_000,
            "reason": "AI Spend Pulse rebalance",
        },
    )
    assert shift_res.status_code == 200
    assert shift_res.json()["wallet"]["envelopes"]["FOOD"]["balance_paisa"] == 380_000


def test_ai_chat_endpoint(monkeypatch: pytest.MonkeyPatch) -> None:
    from backend.ai.copilot import PilotChatResponse, PilotIntent, ProposedPurchase

    monkeypatch.setattr(
        copilot,
        "chat_with_pilot",
        lambda **kwargs: PilotChatResponse(
            reply="Sneakers ke liye ₹2,400 Lifestyle + Buffer se ₹900 zyada hai. Goal Pocket bachane ke liye 48h ruk jao.",
            intent=PilotIntent.IMPULSE_CHECK,
            proposed_purchase=ProposedPurchase(
                purchase_desc="Sneakers",
                amount_paisa=240_000,
                envelope=EnvelopeName.LIFESTYLE,
            ),
        ),
    )

    res = client.post("/ai/chat", json={"message": "2400 ke sneakers le lu kya?", "history": []})
    assert res.status_code == 200
    data = res.json()
    assert data["intent"] == "IMPULSE_CHECK"
    assert data["purchase_check"]["requires_reality_check"] is True
    assert data["purchase_check"]["shortfall_paisa"] == 90_000


def test_dpdp_consent_and_cool_off() -> None:
    consent_res = client.post("/dpdp-consent", json={"granted": False})
    assert consent_res.status_code == 200
    assert consent_res.json()["wallet"]["aa_consent_granted"] is False

    cool_res = client.post("/cool-off", json={"purchase_desc": "Snitch sneakers", "amount_paisa": 240_000})
    assert cool_res.status_code == 200
    log = cool_res.json()["wallet"]["action_log"]
    assert any(e["action_type"] == "COOL_OFF_PARKED" for e in log)


def test_fund_goal_from_envelope_and_bank_vault() -> None:
    from datetime import date, timedelta

    target_date = (date.today() + timedelta(days=30)).isoformat()
    create_res = client.post(
        "/goals",
        json={"name": "Goa Trip", "target_amount_paisa": 1_000_000, "target_date": target_date},
    )
    assert create_res.status_code == 200
    goal_id = create_res.json()["goal"]["goal_id"]

    fund_res = client.post(
        f"/goals/{goal_id}/fund",
        json={"amount_paisa": 50_000, "source_envelope": "LIFESTYLE"},
    )
    assert fund_res.status_code == 200
    assert fund_res.json()["goal"]["saved_paisa"] == 50_000
    assert fund_res.json()["wallet"]["envelopes"]["LIFESTYLE"]["balance_paisa"] == 50_000
    assert fund_res.json()["wallet"]["envelopes"]["GOAL_POCKET"]["balance_paisa"] == 280_000

    # Reverting the goal funding action must also roll back goal.saved_paisa
    fund_action_id = fund_res.json()["wallet"]["action_log"][-1]["action_id"]
    rev_res = client.post(f"/revert/{fund_action_id}")
    assert rev_res.status_code == 200
    rev_wallet = rev_res.json()["wallet"]
    assert rev_wallet["envelopes"]["LIFESTYLE"]["balance_paisa"] == 100_000
    assert rev_wallet["envelopes"]["GOAL_POCKET"]["balance_paisa"] == 230_000
    reverted_goal = next(g for g in rev_wallet["goals"] if g["goal_id"] == goal_id)
    assert reverted_goal["saved_paisa"] == 0

    # Auto-sweep sweeps spare Lifestyle/Buffer into the primary goal
    sweep_res = client.post("/ai/auto-sweep")
    assert sweep_res.status_code == 200
    swept_goal = next(g for g in sweep_res.json()["wallet"]["goals"] if g["goal_id"] == goal_id)
    assert swept_goal["saved_paisa"] > 0

    # Over-funding beyond goal target must be rejected with 400
    over_res = client.post(
        f"/goals/{goal_id}/fund",
        json={"amount_paisa": 1_000_000, "source_envelope": "LIFESTYLE"},
    )
    assert over_res.status_code == 400


def test_transcribe_hinglish_audio(monkeypatch: pytest.MonkeyPatch) -> None:
    import base64

    monkeypatch.setattr(
        copilot,
        "transcribe_hinglish_audio",
        lambda audio_bytes, mime_type="audio/mp4": "Mahine ka 18k aata hai ghar se, 8k rent hai.",
    )
    b64 = base64.b64encode(b"fake-aac-audio").decode("ascii")
    res = client.post("/ai/transcribe", json={"audio_base64": b64, "mime_type": "audio/mp4"})
    assert res.status_code == 200
    assert res.json()["transcript"] == "Mahine ka 18k aata hai ghar se, 8k rent hai."


def test_onboard_rejects_zero_income_and_excessive_bills(monkeypatch: pytest.MonkeyPatch) -> None:
    zero_plan = OnboardingPlan(
        monthly_allowance_paisa=0,
        fixed_bills=[],
        goal_name="PS5",
        goal_amount_paisa=5_000_000,
        is_feasible=False,
        feasibility_warning="I can't generate money if you have ₹0 coming in.",
        reasoning_summary="Zero income.",
    )
    monkeypatch.setattr(copilot, "parse_onboarding_prompt", lambda raw_text, **kwargs: zero_plan)
    res_zero = client.post("/onboard", json={"raw_text": "I don't earn anything, save 50k for PS5"})
    assert res_zero.status_code == 422
    assert "₹0" in res_zero.json()["detail"]

    deficit_plan = OnboardingPlan(
        monthly_allowance_paisa=1_000_000,
        fixed_bills=[FixedBill(name="Rent", amount_paisa=1_200_000)],
        is_feasible=True,
        reasoning_summary="Bills exceed income.",
    )
    monkeypatch.setattr(copilot, "parse_onboarding_prompt", lambda raw_text, **kwargs: deficit_plan)
    res_def = client.post("/onboard", json={"raw_text": "10k income, 12k rent"})
    assert res_def.status_code == 422
    assert "fixed bills" in res_def.json()["detail"].lower()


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

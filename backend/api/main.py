from __future__ import annotations

import json
import os
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, ConfigDict, Field

from backend.ai import copilot
from backend.ai.offline_stub import parse_onboarding_offline  # TEMP(no-gemini)
from backend.ai.copilot import (
    CategorizationResult,
    MissingGeminiAPIKeyError,
    OnboardingPlan,
    RealityCheckOption,
    RealityCheckResponse,
)
from backend.engine.wallet_engine import (
    WalletEngineError,
    allocate_onboarding_envelopes,
    calculate_safe_to_spend,
    create_wallet,
    execute_emandate_topup,
    revert_action,
    schedule_emandate_topup,
    skip_emandate_topup,
    spend_from_envelope,
    update_mandate_settings,
)
from backend.models import (
    ActionLogEntry,
    EMandateTopUp,
    EnvelopeName,
    KYCLevel,
    SafeToSpendSummary,
    SpendResult,
    SpendStatus,
    Transaction,
    TrustMode,
    WalletState,
)

SAMPLE_DATA_PATH = Path(__file__).resolve().parents[1] / "data" / "sample_transactions.json"


def build_default_student_wallet() -> WalletState:
    """Default student wallet: ₹18k allowance, ₹8k rent locked in Bank Vault, ₹10k in Wallet."""
    today = date.today()
    month_end = date(today.year, today.month, 28 if today.month == 2 else 30)
    state = create_wallet(
        user_id="student_demo",
        kyc_level=KYCLevel.FULL_KYC,
        trust_mode=TrustMode.COPILOT,
        bank_vault_paisa=1_800_000,
        month_end_date=month_end,
    )
    return allocate_onboarding_envelopes(
        state,
        {
            EnvelopeName.FOOD: 350_000,
            EnvelopeName.COMMUTE: 120_000,
            EnvelopeName.ESSENTIALS: 150_000,
            EnvelopeName.LIFESTYLE: 100_000,
            EnvelopeName.BUFFER: 50_000,
            EnvelopeName.GOAL_POCKET: 230_000,
        },
    )


def build_new_user_wallet() -> WalletState:
    """A brand-new user: no money loaded, no envelopes funded, nothing in the log.
    The iOS app shows its welcome screen until /onboard has run."""
    today = date.today()
    month_end = date(today.year, today.month, 28 if today.month == 2 else 30)
    return create_wallet(
        user_id="new_user",
        kyc_level=KYCLevel.FULL_KYC,
        trust_mode=TrustMode.COPILOT,
        bank_vault_paisa=0,
        month_end_date=month_end,
    )


def _compute_deterministic_allocations(plan: OnboardingPlan) -> Dict[EnvelopeName, int]:
    fixed_total = sum(b.amount_paisa for b in plan.fixed_bills)
    available = max(0, plan.monthly_allowance_paisa - fixed_total)
    goal = min(plan.goal_amount_paisa, available)
    spendable = max(0, available - goal)

    food = (spendable * 40) // 100
    commute = (spendable * 15) // 100
    essentials = (spendable * 20) // 100
    lifestyle = (spendable * 15) // 100
    buffer = spendable - (food + commute + essentials + lifestyle)

    return {
        EnvelopeName.FOOD: food,
        EnvelopeName.COMMUTE: commute,
        EnvelopeName.ESSENTIALS: essentials,
        EnvelopeName.LIFESTYLE: lifestyle,
        EnvelopeName.BUFFER: buffer,
        EnvelopeName.GOAL_POCKET: goal,
    }


def _inr(paisa: int) -> str:
    return f"₹{paisa // 100:,}"


def _fallback_reality_check(
    spend_res: SpendResult, safe_summary: SafeToSpendSummary
) -> RealityCheckResponse:
    """Template Reality Check used when Gemini is unavailable (no LLM, no new maths)."""
    amount = _inr(spend_res.amount_paisa)
    envelope = spend_res.target_envelope.value.replace("_", " ").title()
    daily = _inr(safe_summary.daily_safe_to_spend_paisa)
    backups = " and ".join(
        name.value.title()
        for name in (EnvelopeName.BUFFER, EnvelopeName.LIFESTYLE)
        if name != spend_res.target_envelope
    )

    if spend_res.status == SpendStatus.REQUIRES_REALITY_CHECK:
        if spend_res.target_envelope == EnvelopeName.GOAL_POCKET:
            message = (
                f"This {amount} spend would come straight out of your Goal Pocket. "
                f"You have {daily}/day to spend safely from your other envelopes."
            )
        else:
            message = (
                f"This {amount} spend is {_inr(spend_res.shortfall_paisa)} more than your {envelope} "
                f"envelope plus {backups} can cover. Paying now would dip into your Goal Pocket."
            )
    elif spend_res.status == SpendStatus.COMPLETED_WITH_SPILLOVER:
        message = (
            f"Your {envelope} envelope can't cover all {amount}, so the rest comes from {backups}. "
            f"You have {daily}/day to spend safely right now."
        )
    elif spend_res.status == SpendStatus.COMPLETED:
        message = (
            f"{amount} fits inside your {envelope} envelope. "
            f"You have {daily}/day to spend safely right now."
        )
    else:
        message = "Your wallet doesn't have enough for this, even counting the Goal Pocket."

    return RealityCheckResponse(
        message=message,
        options=[
            RealityCheckOption(
                title="Wait 48 hours",
                action_hint="Sleep on it. If you still want it in two days, it's probably worth it.",
            ),
            RealityCheckOption(
                title="Find a cheaper option",
                action_hint="Look for a sale, a smaller size, or split it with a friend.",
            ),
        ],
    )


def _load_sample_transactions() -> Dict[str, Any]:
    return json.loads(SAMPLE_DATA_PATH.read_text(encoding="utf-8"))


# --- Request / Response Schemas ---


class StateResponse(BaseModel):
    wallet: WalletState
    safe_to_spend: SafeToSpendSummary


class OnboardRequest(BaseModel):
    raw_text: str = Field(min_length=1)
    kyc_level: KYCLevel = KYCLevel.FULL_KYC


class OnboardResponse(BaseModel):
    plan: OnboardingPlan
    wallet: WalletState
    safe_to_spend: SafeToSpendSummary


class CategorizeRequest(BaseModel):
    model_config = ConfigDict(populate_by_name=True)
    txn_id: str = Field(alias="txnId", min_length=1)


class SimulatePurchaseRequest(BaseModel):
    purchase_desc: str = Field(min_length=1)
    amount_paisa: int = Field(gt=0)
    envelope: EnvelopeName = EnvelopeName.LIFESTYLE
    remaining_days: int = Field(default=13, ge=1)
    commit: bool = False
    allow_reality_check_override: bool = False


class SimulatePurchaseResponse(BaseModel):
    spend_result: SpendResult
    safe_to_spend: SafeToSpendSummary
    reality_check: RealityCheckResponse
    wallet: WalletState


class RevertResponse(BaseModel):
    reverted_action: ActionLogEntry
    wallet: WalletState
    safe_to_spend: SafeToSpendSummary


class TrustModeRequest(BaseModel):
    trust_mode: TrustMode


class ScheduleEMandateRequest(BaseModel):
    amount_paisa: int = Field(gt=0)
    target_envelope: EnvelopeName = EnvelopeName.FOOD
    one_time_pin_verified: bool = True


class ExecuteEMandateRequest(BaseModel):
    simulate_hours_elapsed: int = Field(default=0, ge=0)


class MandateSettingsRequest(BaseModel):
    autopay_cap_paisa: Optional[int] = None
    paused: Optional[bool] = None


class EMandateResponse(BaseModel):
    mandate: EMandateTopUp
    wallet: WalletState


# --- App & In-Memory State ---

app = FastAPI(
    title="Paytm PocketPilot API",
    version="0.1.0",
    description="Deterministic PPI wallet ledger + Gemini structured AI copilot.",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# TEMP(new-user-testing): the server starts as a brand-new user so the welcome flow can be
# tested. Set POCKETPILOT_START_STATE=demo to start with the demo student instead.
_START_STATE = os.getenv("POCKETPILOT_START_STATE", "new").strip().lower()
_wallet_state: WalletState = (
    build_default_student_wallet() if _START_STATE == "demo" else build_new_user_wallet()
)


def reset_wallet_state() -> WalletState:
    global _wallet_state
    _wallet_state = build_default_student_wallet()
    return _wallet_state


# --- Endpoints ---


@app.get("/health")
def health() -> Dict[str, str]:
    return {"status": "ok", "service": "pocketpilot-api"}


@app.get("/state", response_model=StateResponse)
def get_state() -> StateResponse:
    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/onboard", response_model=OnboardResponse)
def onboard(req: OnboardRequest) -> OnboardResponse:
    global _wallet_state
    try:
        plan = copilot.parse_onboarding_prompt(req.raw_text)
    except MissingGeminiAPIKeyError:
        # TEMP(no-gemini): fall back to a keyword reader so onboarding can be tested without a key.
        # Remove this branch (restore the 503) and backend/ai/offline_stub.py once Gemini is set up.
        try:
            plan = parse_onboarding_offline(req.raw_text)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc

    allocations = _compute_deterministic_allocations(plan)
    fresh = create_wallet(
        user_id=_wallet_state.user_id,
        kyc_level=req.kyc_level,
        trust_mode=_wallet_state.trust_mode,
        bank_vault_paisa=plan.monthly_allowance_paisa,
        month_end_date=_wallet_state.month_end_date,
    )
    try:
        updated = allocate_onboarding_envelopes(fresh, allocations)
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    return OnboardResponse(
        plan=plan,
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.get("/transactions")
def get_transactions(limit: Optional[int] = Query(default=None, ge=1)) -> Dict[str, Any]:
    raw = _load_sample_transactions()
    txns = raw.get("transactions", [])
    if limit is not None:
        txns = txns[:limit]
    return {
        "schema": raw.get("schema"),
        "account_masked": raw.get("account_masked"),
        "currency": raw.get("currency"),
        "transactions": txns,
    }


@app.post("/transactions/categorize", response_model=CategorizationResult)
def categorize_transaction(req: CategorizeRequest) -> CategorizationResult:
    raw = _load_sample_transactions()
    all_txns = [Transaction.model_validate(item) for item in raw.get("transactions", [])]
    idx = next((i for i, t in enumerate(all_txns) if t.txn_id == req.txn_id), None)
    if idx is None:
        raise HTTPException(status_code=404, detail=f"Transaction '{req.txn_id}' not found")

    target_txn = all_txns[idx]
    recent_txns = all_txns[:idx]
    try:
        return copilot.disambiguate_transaction(target_txn, recent_txns)
    except MissingGeminiAPIKeyError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc


@app.post("/simulate-purchase", response_model=SimulatePurchaseResponse)
def simulate_purchase(req: SimulatePurchaseRequest) -> SimulatePurchaseResponse:
    global _wallet_state
    today = date.today()
    temp_state = _wallet_state.model_copy(
        update={"month_end_date": today + timedelta(days=max(0, req.remaining_days - 1))}
    )
    safe_summary = calculate_safe_to_spend(temp_state, as_of_date=today)

    next_state, spend_res = spend_from_envelope(
        temp_state,
        amount_paisa=req.amount_paisa,
        target_envelope=req.envelope,
        description=req.purchase_desc,
        allow_reality_check_override=req.allow_reality_check_override,
    )

    try:
        reality_check = copilot.generate_reality_check(
            req.purchase_desc, spend_res, safe_summary
        )
    except MissingGeminiAPIKeyError:
        # No Gemini key configured: fall back to a plain template built only
        # from the engine's deterministic numbers, so the demo still works.
        reality_check = _fallback_reality_check(spend_res, safe_summary)

    if req.commit and spend_res.status in (
        SpendStatus.COMPLETED,
        SpendStatus.COMPLETED_WITH_SPILLOVER,
    ):
        _wallet_state = next_state
        safe_summary = calculate_safe_to_spend(_wallet_state, as_of_date=today)

    return SimulatePurchaseResponse(
        spend_result=spend_res,
        safe_to_spend=safe_summary,
        reality_check=reality_check,
        wallet=_wallet_state,
    )


@app.post("/revert/{action_id}", response_model=RevertResponse)
def revert(action_id: str) -> RevertResponse:
    global _wallet_state
    if not any(a.action_id == action_id for a in _wallet_state.action_log):
        raise HTTPException(status_code=404, detail=f"Action '{action_id}' not found")
    try:
        updated, revert_entry = revert_action(_wallet_state, action_id)
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    return RevertResponse(
        reverted_action=revert_entry,
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/trust-mode", response_model=StateResponse)
def update_trust_mode(req: TrustModeRequest) -> StateResponse:
    global _wallet_state
    _wallet_state = _wallet_state.model_copy(update={"trust_mode": req.trust_mode})
    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/emandate/schedule", response_model=EMandateResponse)
def schedule_emandate(req: ScheduleEMandateRequest) -> EMandateResponse:
    global _wallet_state
    try:
        updated, mandate = schedule_emandate_topup(
            _wallet_state,
            amount_paisa=req.amount_paisa,
            target_envelope=req.target_envelope,
            one_time_pin_verified=req.one_time_pin_verified,
        )
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    return EMandateResponse(mandate=mandate, wallet=_wallet_state)


@app.post("/emandate/{mandate_id}/execute", response_model=EMandateResponse)
def execute_emandate(
    mandate_id: str,
    req: Optional[ExecuteEMandateRequest] = None,
) -> EMandateResponse:
    global _wallet_state
    if not any(m.mandate_id == mandate_id for m in _wallet_state.pending_topups):
        raise HTTPException(status_code=404, detail=f"E-mandate '{mandate_id}' not found")

    hours = req.simulate_hours_elapsed if req is not None else 0
    exec_time = datetime.now(timezone.utc) + timedelta(hours=hours)
    try:
        updated, mandate = execute_emandate_topup(_wallet_state, mandate_id, now=exec_time)
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    return EMandateResponse(mandate=mandate, wallet=_wallet_state)


@app.post("/emandate/{mandate_id}/skip", response_model=EMandateResponse)
def skip_emandate(mandate_id: str) -> EMandateResponse:
    global _wallet_state
    try:
        updated, mandate = skip_emandate_topup(_wallet_state, mandate_id)
    except WalletEngineError as exc:
        status = 404 if "not found" in str(exc) else 400
        raise HTTPException(status_code=status, detail=str(exc)) from exc

    _wallet_state = updated
    return EMandateResponse(mandate=mandate, wallet=_wallet_state)


@app.post("/mandate-settings", response_model=StateResponse)
def mandate_settings(req: MandateSettingsRequest) -> StateResponse:
    global _wallet_state
    try:
        _wallet_state = update_mandate_settings(
            _wallet_state,
            autopay_cap_paisa=req.autopay_cap_paisa,
            paused=req.paused,
        )
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


# --- TEMP(new-user-testing): developer endpoints to switch between test states. ---
# Used by the app's "Explore a demo student account" link and the "Start over as a new user"
# button in Autopilot. Remove (or put behind auth) before any real deployment.


@app.post("/dev/load-demo", response_model=StateResponse)
def dev_load_demo() -> StateResponse:
    global _wallet_state
    _wallet_state = build_default_student_wallet()
    return StateResponse(wallet=_wallet_state, safe_to_spend=calculate_safe_to_spend(_wallet_state))


@app.post("/dev/reset-new-user", response_model=StateResponse)
def dev_reset_new_user() -> StateResponse:
    global _wallet_state
    _wallet_state = build_new_user_wallet()
    return StateResponse(wallet=_wallet_state, safe_to_spend=calculate_safe_to_spend(_wallet_state))


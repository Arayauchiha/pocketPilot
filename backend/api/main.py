from __future__ import annotations

import base64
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
    CategorizedHighlight,
    MissingGeminiAPIKeyError,
    OnboardingPlan,
    PilotIntent,
    ProposedGoal,
    ProposedPurchase,
    ProposedShift,
    RealityCheckOption,
    RealityCheckResponse,
    SpendPulseResponse,
)
from backend.engine.wallet_engine import (
    WalletEngineError,
    add_goal,
    allocate_onboarding_envelopes,
    calculate_safe_to_spend,
    create_wallet,
    execute_emandate_topup,
    fund_goal,
    park_cool_off,
    revert_action,
    schedule_emandate_topup,
    set_aa_consent,
    shift_between_envelopes,
    skip_emandate_topup,
    spend_from_envelope,
    update_mandate_settings,
)
from backend.models import (
    ActionLogEntry,
    EMandateTopUp,
    EnvelopeName,
    GoalItem,
    KYCLevel,
    SafeToSpendSummary,
    SpendResult,
    SpendStatus,
    Transaction,
    TrustMode,
    WalletState,
)

SAMPLE_DATA_PATH = Path(__file__).resolve().parents[1] / "data" / "sample_transactions.json"
STATE_FILE_PATH = Path(__file__).resolve().parents[1] / "data" / "wallet_state.json"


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


def _compute_bank_reserve_paisa(plan: OnboardingPlan) -> int:
    """Keep a realistic emergency bank cushion (10% of allowance, min ₹1,000 when affordable) in Bank Vault."""
    fixed_total = sum(b.amount_paisa for b in plan.fixed_bills)
    available = max(0, plan.monthly_allowance_paisa - fixed_total)
    if available <= 200_000:
        return 0
    desired = max(100_000, (plan.monthly_allowance_paisa * 10) // 100)
    return min(desired, available // 3)


def _compute_deterministic_allocations(plan: OnboardingPlan) -> Dict[EnvelopeName, int]:
    fixed_total = sum(b.amount_paisa for b in plan.fixed_bills)
    bank_reserve = _compute_bank_reserve_paisa(plan)
    available = max(0, plan.monthly_allowance_paisa - fixed_total - bank_reserve)

    # Seed GOAL_POCKET with a realistic Day-1 installment rather than 100% of the goal,
    # so the user has an active daily saving target for Pilot AI to help reach.
    if plan.goal_amount_paisa > 0:
        days = plan.goal_deadline_days or 30
        if days > 30:
            seed_target = (plan.goal_amount_paisa * 30) // days
        else:
            seed_target = plan.goal_amount_paisa // 3
        goal = min(max(10_000, seed_target), plan.goal_amount_paisa, available)
    else:
        goal = 0

    spendable = max(0, available - goal)

    w = plan.envelope_weights
    if w is not None and (w.food_pct + w.commute_pct + w.essentials_pct + w.lifestyle_pct + w.buffer_pct) > 0:
        total_w = w.food_pct + w.commute_pct + w.essentials_pct + w.lifestyle_pct + w.buffer_pct
        food = (spendable * w.food_pct) // total_w
        commute = (spendable * w.commute_pct) // total_w
        essentials = (spendable * w.essentials_pct) // total_w
        lifestyle = (spendable * w.lifestyle_pct) // total_w
    else:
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
    analyze_history: bool = True


class AddGoalRequest(BaseModel):
    name: str = Field(min_length=1)
    target_amount_paisa: int = Field(gt=0)
    target_date: date
    initial_deposit_paisa: int = Field(ge=0, default=0)


class GoalResponse(BaseModel):
    goal: GoalItem
    wallet: WalletState
    safe_to_spend: SafeToSpendSummary


class ShiftRequest(BaseModel):
    from_envelope: EnvelopeName
    to_envelope: EnvelopeName
    amount_paisa: int = Field(gt=0)
    reason: str = ""


class PilotChatRequest(BaseModel):
    message: str = Field(min_length=1)
    history: List[str] = Field(default_factory=list)


class DPDPConsentRequest(BaseModel):
    granted: bool


class CoolOffRequest(BaseModel):
    purchase_desc: str = Field(min_length=1)
    amount_paisa: int = Field(gt=0)


class FundGoalRequest(BaseModel):
    amount_paisa: int = Field(gt=0)
    source_envelope: Optional[EnvelopeName] = None


class AudioTranscribeRequest(BaseModel):
    audio_base64: str = Field(min_length=1)
    mime_type: str = "audio/mp4"


class AudioTranscribeResponse(BaseModel):
    transcript: str


class PilotChatAPIResponse(BaseModel):
    reply: str
    intent: PilotIntent
    proposed_shift: Optional[ProposedShift] = None
    proposed_purchase: Optional[ProposedPurchase] = None
    purchase_check: Optional[SpendResult] = None
    safe_to_spend: Optional[SafeToSpendSummary] = None
    proposed_goal: Optional[ProposedGoal] = None
    proposed_goal_target_date: Optional[date] = None
    proposed_goal_daily_paisa: Optional[int] = None
    highlights: List[CategorizedHighlight] = Field(default_factory=list)


class OnboardResponse(BaseModel):
    plan: OnboardingPlan
    wallet: WalletState
    safe_to_spend: SafeToSpendSummary
    bank_reserve_paisa: int = 0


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
    goal_delay_days: Optional[int] = None
    delayed_goal_name: Optional[str] = None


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


def _is_test_env() -> bool:
    return "PYTEST_CURRENT_TEST" in os.environ


def _save_state(state: WalletState) -> None:
    if _is_test_env():
        return
    STATE_FILE_PATH.parent.mkdir(parents=True, exist_ok=True)
    STATE_FILE_PATH.write_text(state.model_dump_json(indent=2), encoding="utf-8")


def _load_initial_state() -> WalletState:
    if not _is_test_env() and STATE_FILE_PATH.exists():
        try:
            return WalletState.model_validate_json(STATE_FILE_PATH.read_text(encoding="utf-8"))
        except Exception:
            pass
    return build_default_student_wallet() if _START_STATE == "demo" else build_new_user_wallet()


_wallet_state: WalletState = _load_initial_state()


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
    recent_txns: Optional[List[Transaction]] = None
    if req.analyze_history:
        raw = _load_sample_transactions()
        recent_txns = [Transaction.model_validate(item) for item in raw.get("transactions", [])]

    try:
        plan = copilot.parse_onboarding_prompt(req.raw_text, recent_txns=recent_txns)
    except MissingGeminiAPIKeyError:
        # TEMP(no-gemini): fall back to a keyword reader so onboarding can be tested without a key.
        # Remove this branch (restore the 503) and backend/ai/offline_stub.py once Gemini is set up.
        try:
            plan = parse_onboarding_offline(req.raw_text)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc

    # Deterministic feasibility guardrails (independent of LLM)
    if not plan.is_feasible:
        raise HTTPException(
            status_code=422,
            detail=plan.feasibility_warning
            or "I can't build a plan from this yet—please share your monthly allowance or starting balance.",
        )
    if plan.monthly_allowance_paisa <= 0:
        raise HTTPException(
            status_code=422,
            detail="I can't help you save or split money if your monthly income/balance is ₹0. Share your pocket money, stipend, or starting balance first.",
        )
    fixed_total = sum(b.amount_paisa for b in plan.fixed_bills)
    if fixed_total >= plan.monthly_allowance_paisa:
        raise HTTPException(
            status_code=422,
            detail=(
                f"Your fixed bills ({_inr(fixed_total)}) already equal or exceed your monthly income "
                f"({_inr(plan.monthly_allowance_paisa)}), leaving ₹0 for spending envelopes or goals."
            ),
        )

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
        updated = updated.model_copy(update={"aa_consent_granted": req.analyze_history})
        if plan.goal_amount_paisa > 0:
            deadline_days = plan.goal_deadline_days or 30
            target_dt = date.today() + timedelta(days=deadline_days)
            saved_so_far = updated.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa + updated.bank_vault_overflow_paisa
            updated, _ = add_goal(
                updated,
                name=plan.goal_name or "Savings Goal",
                target_amount_paisa=plan.goal_amount_paisa,
                target_date=target_dt,
                initial_deposit_paisa=0,
            )
            # Reflect the onboarding allocation already placed in GOAL_POCKET / overflow
            updated.goals[-1].saved_paisa = min(plan.goal_amount_paisa, saved_so_far)
            days_until = max(1, (target_dt - date.today()).days)
            updated.goals[-1].daily_saving_needed_paisa = max(0, plan.goal_amount_paisa - updated.goals[-1].saved_paisa) // days_until
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    _save_state(_wallet_state)
    return OnboardResponse(
        plan=plan,
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
        bank_reserve_paisa=_compute_bank_reserve_paisa(plan),
    )


@app.post("/goals", response_model=GoalResponse)
def create_goal(req: AddGoalRequest) -> GoalResponse:
    global _wallet_state
    try:
        updated, goal = add_goal(
            _wallet_state,
            name=req.name,
            target_amount_paisa=req.target_amount_paisa,
            target_date=req.target_date,
            initial_deposit_paisa=req.initial_deposit_paisa,
        )
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    _save_state(_wallet_state)
    return GoalResponse(
        goal=goal,
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/goals/{goal_id}/fund", response_model=GoalResponse)
def fund_goal_endpoint(goal_id: str, req: FundGoalRequest) -> GoalResponse:
    global _wallet_state
    try:
        updated, goal = fund_goal(
            _wallet_state,
            goal_id=goal_id,
            amount_paisa=req.amount_paisa,
            source_envelope=req.source_envelope,
        )
    except WalletEngineError as exc:
        status = 404 if "not found" in str(exc) else 400
        raise HTTPException(status_code=status, detail=str(exc)) from exc

    _wallet_state = updated
    _save_state(_wallet_state)
    return GoalResponse(
        goal=goal,
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.get("/ai/pulse", response_model=SpendPulseResponse)
def get_spend_pulse() -> SpendPulseResponse:
    txns: List[Transaction] = []
    if _wallet_state.aa_consent_granted:
        raw = _load_sample_transactions()
        txns = [Transaction.model_validate(item) for item in raw.get("transactions", [])]
    safe_summary = calculate_safe_to_spend(_wallet_state)
    try:
        return copilot.generate_spend_pulse(_wallet_state, safe_summary, txns)
    except MissingGeminiAPIKeyError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc


@app.post("/shift", response_model=StateResponse)
def shift_envelopes(req: ShiftRequest) -> StateResponse:
    global _wallet_state
    try:
        updated, _ = shift_between_envelopes(
            _wallet_state,
            from_envelope=req.from_envelope,
            to_envelope=req.to_envelope,
            amount_paisa=req.amount_paisa,
            reason=req.reason,
        )
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    _save_state(_wallet_state)
    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/ai/chat", response_model=PilotChatAPIResponse)
def ai_chat(req: PilotChatRequest) -> PilotChatAPIResponse:
    txns: List[Transaction] = []
    if _wallet_state.aa_consent_granted:
        raw = _load_sample_transactions()
        txns = [Transaction.model_validate(item) for item in raw.get("transactions", [])]
    safe_summary = calculate_safe_to_spend(_wallet_state)
    try:
        ai_res = copilot.chat_with_pilot(
            message=req.message,
            wallet=_wallet_state,
            safe_summary=safe_summary,
            txns=txns,
            history=req.history,
        )
    except MissingGeminiAPIKeyError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc

    purchase_check: Optional[SpendResult] = None
    if ai_res.proposed_purchase is not None:
        _, purchase_check = spend_from_envelope(
            _wallet_state,
            amount_paisa=ai_res.proposed_purchase.amount_paisa,
            target_envelope=ai_res.proposed_purchase.envelope,
            description=ai_res.proposed_purchase.purchase_desc,
        )

    goal_target_date: Optional[date] = None
    goal_daily_paisa: Optional[int] = None
    if ai_res.proposed_goal is not None:
        days = max(1, ai_res.proposed_goal.target_days)
        goal_target_date = date.today() + timedelta(days=days)
        goal_daily_paisa = ai_res.proposed_goal.target_amount_paisa // days

    return PilotChatAPIResponse(
        reply=ai_res.reply,
        intent=ai_res.intent,
        proposed_shift=ai_res.proposed_shift,
        proposed_purchase=ai_res.proposed_purchase,
        purchase_check=purchase_check,
        safe_to_spend=safe_summary,
        proposed_goal=ai_res.proposed_goal,
        proposed_goal_target_date=goal_target_date,
        proposed_goal_daily_paisa=goal_daily_paisa,
        highlights=ai_res.highlights,
    )


@app.post("/ai/transcribe", response_model=AudioTranscribeResponse)
def transcribe_audio(req: AudioTranscribeRequest) -> AudioTranscribeResponse:
    try:
        audio_bytes = base64.b64decode(req.audio_base64, validate=True)
    except Exception as exc:
        raise HTTPException(status_code=400, detail="Invalid base64 audio payload") from exc

    try:
        transcript = copilot.transcribe_hinglish_audio(audio_bytes, mime_type=req.mime_type)
    except MissingGeminiAPIKeyError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Transcription failed: {exc}") from exc

    return AudioTranscribeResponse(transcript=transcript)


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
        _save_state(_wallet_state)
        safe_summary = calculate_safe_to_spend(_wallet_state, as_of_date=today)

    goal_delay_days: Optional[int] = None
    delayed_goal_name: Optional[str] = None
    if _wallet_state.goals and (spend_res.shortfall_paisa > 0 or spend_res.requires_reality_check):
        primary_goal = _wallet_state.goals[0]
        daily_pace = max(1, primary_goal.daily_saving_needed_paisa)
        impact_paisa = spend_res.shortfall_paisa if spend_res.shortfall_paisa > 0 else spend_res.amount_paisa
        goal_delay_days = max(1, (impact_paisa + daily_pace - 1) // daily_pace)
        delayed_goal_name = primary_goal.name

    return SimulatePurchaseResponse(
        spend_result=spend_res,
        safe_to_spend=safe_summary,
        reality_check=reality_check,
        wallet=_wallet_state,
        goal_delay_days=goal_delay_days,
        delayed_goal_name=delayed_goal_name,
    )


@app.post("/ai/auto-sweep", response_model=StateResponse)
def ai_auto_sweep() -> StateResponse:
    """Autonomously sweep a safe micro-saving from spare Lifestyle/Buffer into the primary Goal."""
    global _wallet_state
    if not _wallet_state.goals:
        raise HTTPException(status_code=400, detail="Create a goal first so Pilot can sweep spare cash into it.")

    primary_goal = _wallet_state.goals[0]
    source: Optional[EnvelopeName] = None
    sweep_paisa = 0
    for candidate in (EnvelopeName.LIFESTYLE, EnvelopeName.BUFFER):
        bal = _wallet_state.envelopes[candidate].balance_paisa
        if bal >= 20_000:
            source = candidate
            sweep_paisa = min(50_000, max(10_000, (bal // 4 // 5_000) * 5_000))
            break

    if source is None or sweep_paisa <= 0:
        raise HTTPException(status_code=400, detail="No spare Lifestyle or Buffer balance to sweep right now.")

    try:
        updated, _ = fund_goal(
            _wallet_state,
            goal_id=primary_goal.goal_id,
            amount_paisa=sweep_paisa,
            source_envelope=source,
        )
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    _save_state(_wallet_state)
    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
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
    _save_state(_wallet_state)
    return RevertResponse(
        reverted_action=revert_entry,
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/dpdp-consent", response_model=StateResponse)
def update_dpdp_consent(req: DPDPConsentRequest) -> StateResponse:
    global _wallet_state
    _wallet_state = set_aa_consent(_wallet_state, granted=req.granted)
    _save_state(_wallet_state)
    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/cool-off", response_model=StateResponse)
def create_cool_off(req: CoolOffRequest) -> StateResponse:
    global _wallet_state
    try:
        updated, _ = park_cool_off(
            _wallet_state,
            purchase_desc=req.purchase_desc,
            amount_paisa=req.amount_paisa,
        )
    except WalletEngineError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    _wallet_state = updated
    _save_state(_wallet_state)
    return StateResponse(
        wallet=_wallet_state,
        safe_to_spend=calculate_safe_to_spend(_wallet_state),
    )


@app.post("/trust-mode", response_model=StateResponse)
def update_trust_mode(req: TrustModeRequest) -> StateResponse:
    global _wallet_state
    _wallet_state = _wallet_state.model_copy(update={"trust_mode": req.trust_mode})
    _save_state(_wallet_state)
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
    _save_state(_wallet_state)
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
    _save_state(_wallet_state)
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
    _save_state(_wallet_state)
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

    _save_state(_wallet_state)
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
    _save_state(_wallet_state)
    return StateResponse(wallet=_wallet_state, safe_to_spend=calculate_safe_to_spend(_wallet_state))


@app.post("/dev/reset-new-user", response_model=StateResponse)
def dev_reset_new_user() -> StateResponse:
    global _wallet_state
    _wallet_state = build_new_user_wallet()
    _save_state(_wallet_state)
    return StateResponse(wallet=_wallet_state, safe_to_spend=calculate_safe_to_spend(_wallet_state))


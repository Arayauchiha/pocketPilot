from __future__ import annotations

import os
from typing import Any, List, Optional, Type, TypeVar

from dotenv import load_dotenv
from google import genai
from google.genai import types
from pydantic import BaseModel, Field

from backend.models import (
    EnvelopeName,
    SafeToSpendSummary,
    SpendResult,
    Transaction,
)

load_dotenv()

DEFAULT_GEMINI_MODEL = "gemini-2.5-flash"
T = TypeVar("T", bound=BaseModel)


class MissingGeminiAPIKeyError(RuntimeError):
    """Raised when GEMINI_API_KEY is not configured in environment."""


class FixedBill(BaseModel):
    name: str
    amount_paisa: int = Field(ge=0)


class OnboardingPlan(BaseModel):
    monthly_allowance_paisa: int = Field(ge=0)
    fixed_bills: List[FixedBill] = Field(default_factory=list)
    goal_name: Optional[str] = None
    goal_amount_paisa: int = Field(ge=0, default=0)
    goal_deadline_days: Optional[int] = Field(default=None, ge=1)
    spending_weakness: Optional[str] = None
    reasoning_summary: str


class CategorizationResult(BaseModel):
    envelope: EnvelopeName
    confidence: float = Field(ge=0.0, le=1.0)
    reason: str


class RealityCheckOption(BaseModel):
    title: str
    action_hint: str
    amount_paisa: Optional[int] = Field(default=None, ge=0)


class RealityCheckResponse(BaseModel):
    message: str = Field(
        description="Sharp, empathetic, non-preachy 2-sentence Reality Check."
    )
    options: List[RealityCheckOption] = Field(min_length=2, max_length=2)


def _get_client_and_model(
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> tuple[Any, str]:
    resolved_model = model or os.getenv("GEMINI_MODEL") or DEFAULT_GEMINI_MODEL
    if client is not None:
        return client, resolved_model

    api_key = os.getenv("GEMINI_API_KEY", "").strip()
    if not api_key or api_key == "your_key_here":
        raise MissingGeminiAPIKeyError(
            "GEMINI_API_KEY is missing. Set it in backend/.env or environment variables."
        )
    return genai.Client(api_key=api_key), resolved_model


def _call_structured_gemini(
    prompt: str,
    system_instruction: str,
    schema_cls: Type[T],
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> T:
    resolved_client, resolved_model = _get_client_and_model(client=client, model=model)
    config = types.GenerateContentConfig(
        system_instruction=system_instruction,
        response_mime_type="application/json",
        response_schema=schema_cls,
        temperature=0.1,
    )
    response = resolved_client.models.generate_content(
        model=resolved_model,
        contents=prompt,
        config=config,
    )

    parsed = getattr(response, "parsed", None)
    if isinstance(parsed, schema_cls):
        return parsed
    if isinstance(parsed, dict):
        return schema_cls.model_validate(parsed)

    text = getattr(response, "text", None)
    if text:
        return schema_cls.model_validate_json(text)

    raise ValueError(f"Gemini returned empty response for {schema_cls.__name__}")


def parse_onboarding_prompt(
    raw_text: str,
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> OnboardingPlan:
    """
    Parse messy Hinglish/WhatsApp-style onboarding text into an OnboardingPlan.
    Does NOT compute final envelope balances; deterministic math lives in wallet_engine.
    """
    system_instruction = (
        "You are Paytm PocketPilot's onboarding parser for Indian students and young adults. "
        "Extract monetary amounts in integer paisa (1 INR = 100 paisa; e.g. ₹18,000 = 1800000, "
        "18k = 1800000). Understand Hinglish terms like 'mahine ka', 'kiraya/rent', 'wifi', "
        "'chahiye', 'bachana hai'. Never invent envelope split balances—only extract the user's "
        "allowance, fixed bills, savings goal, deadline in days (if mentioned), and spending weakness."
    )
    prompt = f"Parse this user onboarding message into structured JSON:\n\n{raw_text}"
    return _call_structured_gemini(
        prompt=prompt,
        system_instruction=system_instruction,
        schema_cls=OnboardingPlan,
        client=client,
        model=model,
    )


def disambiguate_transaction(
    txn: Transaction,
    recent_txns: List[Transaction],
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> CategorizationResult:
    """
    Assign a Virtual Envelope (FOOD, COMMUTE, ESSENTIALS, LIFESTYLE, BUFFER, GOAL_POCKET)
    using NPCI MCC, timestamp, amount, narration, and recent transaction context.
    """
    system_instruction = (
        "You are Paytm PocketPilot's transaction categorizer for Indian UPI & Wallet spends. "
        "Disambiguate contextual spends—for example, a late-night (10 PM–2 AM) small kirana or "
        "Swiggy/Zomato order is FOOD or LIFESTYLE (impulse snacks), whereas morning kirana milk/groceries "
        "or pharmacy/wifi is ESSENTIALS. P2P canteen/dinner splits are FOOD or LIFESTYLE. "
        "Return the best EnvelopeName, confidence (0.0-1.0), and a concise reason."
    )

    recent_summary = "\n".join(
        f"- {t.timestamp.isoformat()} | {t.merchant_name} | MCC {t.mcc} | "
        f"₹{t.amount_paisa / 100:.2f} | {t.narration}"
        for t in recent_txns[-5:]
    )
    prompt = (
        f"Target Transaction:\n"
        f"- Timestamp: {txn.timestamp.isoformat()} (local hour: {txn.timestamp.hour:02d})\n"
        f"- Type/Rail: {txn.type.value}/{txn.rail.value}\n"
        f"- Merchant: {txn.merchant_name}\n"
        f"- MCC: {txn.mcc}\n"
        f"- Amount: ₹{txn.amount_paisa / 100:.2f} ({txn.amount_paisa} paisa)\n"
        f"- Narration: {txn.narration}\n\n"
        f"Recent Context:\n{recent_summary or 'None'}"
    )
    return _call_structured_gemini(
        prompt=prompt,
        system_instruction=system_instruction,
        schema_cls=CategorizationResult,
        client=client,
        model=model,
    )


def generate_reality_check(
    purchase_desc: str,
    spend_result: SpendResult,
    safe_summary: SafeToSpendSummary,
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> RealityCheckResponse:
    """
    Generate a sharp, non-preachy 2-sentence Reality Check + 2 concrete options
    using ONLY the deterministic numbers already computed by wallet_engine.py.
    """
    system_instruction = (
        "You are Paytm PocketPilot's Reality Check coach. Be sharp, friendly, and non-preachy. "
        "Write exactly 2 crisp sentences explaining the trade-off using ONLY the deterministic "
        "numbers provided (never invent or recalculate numbers). Then give exactly 2 concrete "
        "actionable options (e.g., delay 48h, split/downgrade, or shift from another envelope)."
    )

    per_env_str = ", ".join(
        f"{env.value}: ₹{amt / 100:.2f}/day"
        for env, amt in safe_summary.per_envelope_daily_paisa.items()
    )
    prompt = (
        f"Purchase attempt: {purchase_desc}\n"
        f"Target envelope: {spend_result.target_envelope.value}\n"
        f"Spend amount: ₹{spend_result.amount_paisa / 100:.2f} ({spend_result.amount_paisa} paisa)\n"
        f"Shortfall beyond envelope + Buffer/Lifestyle: ₹{spend_result.shortfall_paisa / 100:.2f} "
        f"({spend_result.shortfall_paisa} paisa)\n"
        f"Days remaining in month: {safe_summary.days_remaining}\n"
        f"Total spendable remaining (excl. Goal Pocket): ₹{safe_summary.total_spendable_paisa / 100:.2f}\n"
        f"Daily safe-to-spend: ₹{safe_summary.daily_safe_to_spend_paisa / 100:.2f}/day\n"
        f"Per-envelope daily pace: {per_env_str}\n"
        f"Engine status: {spend_result.status.value} ({spend_result.reason})"
    )
    return _call_structured_gemini(
        prompt=prompt,
        system_instruction=system_instruction,
        schema_cls=RealityCheckResponse,
        client=client,
        model=model,
    )

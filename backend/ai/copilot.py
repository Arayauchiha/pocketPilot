from __future__ import annotations

import os
from enum import Enum
from pathlib import Path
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
    WalletState,
)

load_dotenv(Path(__file__).resolve().parents[1] / ".env")
load_dotenv()

DEFAULT_GEMINI_MODEL = "gemini-3.5-flash-lite"
T = TypeVar("T", bound=BaseModel)


class MissingGeminiAPIKeyError(RuntimeError):
    """Raised when GEMINI_API_KEY is not configured in environment."""


class FixedBill(BaseModel):
    name: str
    amount_paisa: int = Field(ge=0)


class EnvelopeWeights(BaseModel):
    """AI-suggested percentage split of spendable wallet cash (sums to ~100)."""

    food_pct: int = Field(ge=0, le=100)
    commute_pct: int = Field(ge=0, le=100)
    essentials_pct: int = Field(ge=0, le=100)
    lifestyle_pct: int = Field(ge=0, le=100)
    buffer_pct: int = Field(ge=0, le=100)


class OnboardingPlan(BaseModel):
    monthly_allowance_paisa: int = Field(ge=0)
    fixed_bills: List[FixedBill] = Field(default_factory=list)
    goal_name: Optional[str] = None
    goal_amount_paisa: int = Field(ge=0, default=0)
    goal_deadline_days: Optional[int] = Field(default=None, ge=1)
    spending_weakness: Optional[str] = None
    envelope_weights: Optional[EnvelopeWeights] = None
    pattern_findings: List[str] = Field(default_factory=list)
    is_feasible: bool = True
    feasibility_warning: Optional[str] = None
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


class CategorizedHighlight(BaseModel):
    txn_id: str
    merchant_name: str
    amount_paisa: int = Field(ge=0)
    envelope: EnvelopeName
    reason: str


class SpendPulseResponse(BaseModel):
    headline: str
    insight: str
    suggested_action_title: Optional[str] = None
    shift_from: Optional[EnvelopeName] = None
    shift_to: Optional[EnvelopeName] = None
    shift_amount_paisa: Optional[int] = Field(default=None, ge=0)
    goal_id: Optional[str] = None
    highlights: List[CategorizedHighlight] = Field(default_factory=list)


class PilotIntent(str, Enum):
    GENERAL_ADVICE = "GENERAL_ADVICE"
    REBALANCE_SHIFT = "REBALANCE_SHIFT"
    IMPULSE_CHECK = "IMPULSE_CHECK"
    CREATE_GOAL = "CREATE_GOAL"
    TRANSACTION_AUDIT = "TRANSACTION_AUDIT"


class ProposedShift(BaseModel):
    from_envelope: EnvelopeName
    to_envelope: EnvelopeName
    amount_paisa: int = Field(ge=1)
    reason: str


class ProposedPurchase(BaseModel):
    purchase_desc: str
    amount_paisa: int = Field(ge=1)
    envelope: EnvelopeName = EnvelopeName.LIFESTYLE


class ProposedGoal(BaseModel):
    name: str
    target_amount_paisa: int = Field(ge=1)
    target_days: int = Field(ge=1, default=30)


class PilotChatResponse(BaseModel):
    reply: str
    intent: PilotIntent = PilotIntent.GENERAL_ADVICE
    proposed_shift: Optional[ProposedShift] = None
    proposed_purchase: Optional[ProposedPurchase] = None
    proposed_goal: Optional[ProposedGoal] = None
    highlights: List[CategorizedHighlight] = Field(default_factory=list)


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


def _format_txn_lines(txns: List[Transaction], limit: int = 30) -> str:
    return "\n".join(
        f"- {t.txn_id} | {t.timestamp.strftime('%d %b %H:%M')} | {t.type.value}/{t.rail.value} | "
        f"{t.merchant_name} | MCC {t.mcc} | ₹{t.amount_paisa / 100:.0f} ({t.amount_paisa}p) | {t.narration}"
        for t in txns[:limit]
    )


def parse_onboarding_prompt(
    raw_text: str,
    recent_txns: Optional[List[Transaction]] = None,
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> OnboardingPlan:
    """
    Parse messy Hinglish/multilingual onboarding text + optional 30/60-day transaction history
    into an OnboardingPlan with proposed envelope_weights and pattern_findings.
    Deterministic math in wallet_engine still computes all final rupee/paisa balances.
    """
    system_instruction = (
        "You are Paytm PocketPilot's onboarding AI for Indian students and young adults. "
        "Understand any language (English, Hinglish, Hindi in Latin script). "
        "Extract monetary amounts in integer paisa (1 INR = 100 paisa; e.g. ₹18,000 = 1800000, 18k = 1800000). "
        "If past transactions are provided, analyze them to spot real spending habits (e.g. late-night Swiggy/Zomato, "
        "11 PM kirana snacks, metro/auto frequency, fixed rent/wifi) and return 2-3 short plain-English "
        "`pattern_findings`. Also propose `envelope_weights` (food_pct, commute_pct, essentials_pct, lifestyle_pct, "
        "buffer_pct summing to 100) tailored to their habits. Never invent rupee balances—only percentages and parsed facts.\n"
        "EDGE CASE / FEASIBILITY RULE: If the user says they earn ₹0 / have no money / don't earn, or gives gibberish "
        "with no income, OR if their fixed bills exceed their income, set `is_feasible = false` and write a sharp, "
        "helpful `feasibility_warning` (e.g. 'I can't generate money if you have ₹0 coming in—share your pocket money, "
        "stipend, or starting balance first.')."
    )
    history_block = ""
    if recent_txns:
        history_block = (
            "\n\nLast 30-Day Transaction History (for behavioral pattern analysis):\n"
            + _format_txn_lines(recent_txns, limit=30)
        )
    prompt = f"User onboarding message:\n{raw_text}{history_block}"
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


def generate_spend_pulse(
    wallet: WalletState,
    safe_summary: SafeToSpendSummary,
    txns: List[Transaction],
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> SpendPulseResponse:
    """
    Analyze the user's transaction feed + live wallet balances to produce a clear,
    non-cluttered AI Spend Pulse with 1 actionable rebalance suggestion and up to 4
    categorized highlights.
    """
    system_instruction = (
        "You are Paytm PocketPilot's AI Spend Pulse. Analyze the user's recent transactions and "
        "current envelope balances. Be 100% self-explanatory for someone new to budgeting:\n"
        "(1) `headline`: short, plain-English problem or status (max 10 words, no jargon).\n"
        "(2) `insight`: 2 clear sentences following Problem -> Resolution: first state what happened "
        "in their transactions (with exact ₹ amounts), then explain what moving money would fix.\n"
        "(3) optionally ONE concrete envelope move (`suggested_action_title`, `shift_from`, "
        "`shift_to`, `shift_amount_paisa`, and `goal_id` if moving toward an active goal). "
        "CRITICAL GOAL RULE: If the user has active goals AND spent less than allocated in "
        "LIFESTYLE, BUFFER, or FOOD, proactively suggest moving spare ₹ into GOAL_POCKET "
        "(e.g. 'Approve & Apply: Move ₹500 to PS5 Goal') and set `goal_id` to that goal's ID! "
        "Never pull FROM GOAL_POCKET.\n"
        "(4) 3 to 4 `highlights` picking interesting transactions (e.g. 11 PM kirana snacks vs "
        "morning groceries, P2P splits, impulse buys) with their EnvelopeName and a short reason."
    )

    env_lines = ", ".join(
        f"{name.value}: ₹{env.balance_paisa / 100:.0f} ({env.balance_paisa}p)"
        for name, env in wallet.envelopes.items()
    )
    goal_lines = ", ".join(
        f"{g.goal_id}: {g.name} (saved ₹{g.saved_paisa // 100} / ₹{g.target_amount_paisa // 100} by {g.target_date.isoformat()})"
        for g in wallet.goals
    ) or "None"
    prompt = (
        f"Live Wallet State:\n"
        f"- Trust Mode: {wallet.trust_mode.value}\n"
        f"- Daily Safe-to-Spend ({safe_summary.days_remaining}d): ₹{safe_summary.daily_safe_to_spend_paisa / 100:.0f}/day\n"
        f"- Envelopes: {env_lines}\n"
        f"- Active Goals: {goal_lines}\n\n"
        f"Recent Transactions:\n{_format_txn_lines(txns, limit=30)}"
    )
    return _call_structured_gemini(
        prompt=prompt,
        system_instruction=system_instruction,
        schema_cls=SpendPulseResponse,
        client=client,
        model=model,
    )


def chat_with_pilot(
    message: str,
    wallet: WalletState,
    safe_summary: SafeToSpendSummary,
    txns: List[Transaction],
    history: Optional[List[str]] = None,
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> PilotChatResponse:
    """
    Conversational PocketPilot AI Mascot that reads live WalletState + 30-day transactions,
    replies in the user's language (English/Hinglish), and returns structured action
    proposals (shift, impulse check, goal, or transaction audit) for deterministic execution.
    """
    system_instruction = (
        "You are Pilot, Paytm PocketPilot's friendly, self-explanatory AI mascot for Indian students and young adults. "
        "Never assume the user knows budgeting jargon like 'Buffer' or 'Lifestyle'—always explain in plain words "
        "(e.g., 'your spare Buffer cushion', 'your Lifestyle fun/shopping budget', 'your protected Goal Pocket'). "
        "If the user asks an impossible or zero-income question (e.g. saving ₹50k with ₹0 balance/income), be honest "
        "and practical—never pretend they can save money they don't have. "
        "Reply in the user's language/tone (English or Hinglish) following Problem -> Why -> Resolution (2-3 crisp sentences) "
        "grounded ONLY in the live wallet balances and 30-day transactions provided.\n"
        "Set `intent` and populate the matching structured field when relevant:\n"
        "- REBALANCE_SHIFT: populate `proposed_shift` (never pull from GOAL_POCKET; respect available balance; "
        "write `reason` as a clear 1-sentence explanation of what problem this solves).\n"
        "- IMPULSE_CHECK: when user asks if they can buy something, populate `proposed_purchase` with amount_paisa "
        "(1 INR = 100 paisa) and best EnvelopeName.\n"
        "- CREATE_GOAL: when user wants to save for something (e.g. PS5, Goa trip), populate `proposed_goal`.\n"
        "- TRANSACTION_AUDIT: when user asks about their spends/kirana/P2P/late-night orders, populate `highlights` "
        "(3-5 specific transactions with their EnvelopeName and a short reason).\n"
        "- GENERAL_ADVICE: for general questions."
    )

    env_lines = ", ".join(
        f"{name.value}: ₹{env.balance_paisa / 100:.0f} ({env.balance_paisa}p)"
        for name, env in wallet.envelopes.items()
    )
    goal_lines = ", ".join(
        f"{g.name} (₹{g.target_amount_paisa / 100:.0f} by {g.target_date.isoformat()})"
        for g in wallet.goals
    ) or "None"
    history_block = "\n".join(history[-6:]) if history else "None"

    prompt = (
        f"Live Wallet State:\n"
        f"- Trust Mode: {wallet.trust_mode.value} | KYC: {wallet.kyc_level.value}\n"
        f"- Bank Vault (Locked Bills): ₹{wallet.bank_vault_paisa / 100:.0f}\n"
        f"- Wallet Balance: ₹{wallet.wallet_balance_paisa / 100:.0f}\n"
        f"- Daily Safe-to-Spend ({safe_summary.days_remaining}d): ₹{safe_summary.daily_safe_to_spend_paisa / 100:.0f}/day\n"
        f"- Envelopes: {env_lines}\n"
        f"- Active Goals: {goal_lines}\n\n"
        f"Recent 30-Day Transactions:\n{_format_txn_lines(txns, limit=30)}\n\n"
        f"Recent Chat:\n{history_block}\n\n"
        f"User Message: {message}"
    )
    return _call_structured_gemini(
        prompt=prompt,
        system_instruction=system_instruction,
        schema_cls=PilotChatResponse,
        client=client,
        model=model,
    )


def transcribe_hinglish_audio(
    audio_bytes: bytes,
    mime_type: str = "audio/mp4",
    client: Optional[Any] = None,
    model: Optional[str] = None,
) -> str:
    """
    Transcribe English/Hinglish voice audio directly using Gemini multimodal audio,
    preserving Indian currency terms (18k, 500, lakh) and Hinglish words accurately.
    """
    resolved_client, resolved_model = _get_client_and_model(client=client, model=model)
    audio_part = types.Part.from_bytes(data=audio_bytes, mime_type=mime_type)
    prompt = (
        "Transcribe this Indian English / Hinglish voice message accurately in natural Latin script "
        "(use clear numbers like '18k', '2400', '8k' where spoken). "
        "Return ONLY the clean transcript text with no quotes or extra commentary."
    )
    response = resolved_client.models.generate_content(
        model=resolved_model,
        contents=[audio_part, prompt],
    )
    text = (getattr(response, "text", None) or "").strip()
    if not text:
        raise ValueError("Gemini returned an empty transcription")
    return text

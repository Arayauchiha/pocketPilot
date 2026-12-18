"""TEMP(no-gemini): stand-in for copilot.parse_onboarding_prompt while we have no GEMINI_API_KEY.

DELETE THIS FILE once a Gemini key is set up, together with every other `TEMP(no-gemini)`
marker (run: grep -rn "TEMP(no-gemini)" backend ios).

It is a rough keyword reader, NOT the product: the real app must use Gemini to parse
free-form Hinglish. It only exists so the onboarding flow can be tested end to end.
It reads amounts only; all envelope maths still happens in the deterministic engine.
"""
from __future__ import annotations

import re
from typing import List, Optional

from backend.ai.copilot import FixedBill, OnboardingPlan

_AMOUNT = re.compile(
    r"(?:₹|rs\.?|inr)?\s*(\d+(?:[.,]\d+)*)\s*(k|lakh|lac|l)?\b(?!\s*(?:din|days?|months?|mahin))",
    re.IGNORECASE,
)
_DAYS = re.compile(r"(\d+)\s*(din|days?|months?|mahine|mahina)", re.IGNORECASE)

_INCOME_WORDS = ("aata", "aate", "milta", "milte", "allowance", "pocket money", "salary",
                 "stipend", "ghar se", "income", "i get", "get ", "receive")
_BILL_WORDS = {"rent": "Rent", "pg": "PG rent", "hostel": "Hostel", "wifi": "Wi-Fi",
               "wi-fi": "Wi-Fi", "mess": "Mess", "emi": "EMI", "recharge": "Phone recharge",
               "electricity": "Electricity", "fees": "Fees", "bill": "Bill"}
_GOAL_WORDS = ("bachana", "bachaana", "save", "saving", "goal", "kharidna", "lena hai", "buy")
_WEAK_WORDS = ("swiggy", "zomato", "raat", "night", "impulse", "shopping", "blinkit",
               "zyada kharch", "overspend")


def _to_paisa(number: str, unit: Optional[str]) -> int:
    value = float(number.replace(",", ""))
    unit = (unit or "").lower()
    if unit == "k":
        value *= 1_000
    elif unit in ("lakh", "lac", "l"):
        value *= 100_000
    return int(round(value * 100))


def _amounts(clause: str) -> List[int]:
    without_days = _DAYS.sub(" ", clause)
    return [_to_paisa(n, u) for n, u in _AMOUNT.findall(without_days)]


def _goal_name(text: str) -> str:
    m = re.search(r"((?:\w+\s+){0,2}\w+)\s+(?:ke\s+liye|ka\s+liye|ki\s+liye)", text, re.IGNORECASE)
    if m:
        return m.group(1).strip().title()
    m = re.search(r"\bfor\s+(?:a\s+|an\s+|the\s+|my\s+)?((?:\w+\s+)?\w+)", text, re.IGNORECASE)
    if m:
        return m.group(1).strip().title()
    return "Savings goal"


def parse_onboarding_offline(raw_text: str) -> OnboardingPlan:
    clauses = [c.strip() for c in re.split(r"[.\n;]|\baur\b|\band\b|,(?!\d)", raw_text, flags=re.IGNORECASE)]
    clauses = [c for c in clauses if c]

    income = 0
    bills: List[FixedBill] = []
    goal_amount = 0
    goal_name: Optional[str] = None
    goal_days: Optional[int] = None
    weakness: Optional[str] = None

    for clause in clauses:
        low = clause.lower()
        amounts = _amounts(clause)

        if any(w in low for w in _GOAL_WORDS):
            if amounts:
                goal_amount = max(amounts)
            goal_name = _goal_name(clause)
            d = _DAYS.search(clause)
            if d:
                n = int(d.group(1))
                goal_days = n * 30 if d.group(2).lower().startswith(("month", "mahin")) else n
            continue

        bill_key = next((k for k in _BILL_WORDS if re.search(rf"\b{re.escape(k)}\b", low)), None)
        if bill_key and amounts:
            bills.append(FixedBill(name=_BILL_WORDS[bill_key], amount_paisa=amounts[0]))
            continue

        if any(w in low for w in _INCOME_WORDS) and amounts and income == 0:
            income = max(amounts)
            continue

        if weakness is None and any(w in low for w in _WEAK_WORDS):
            weakness = clause

    # Goal days may sit in a neighbouring clause ("30 din mein 3k bachana hai" splits cleanly, but be safe)
    if goal_amount and goal_days is None:
        d = _DAYS.search(raw_text)
        if d:
            n = int(d.group(1))
            goal_days = n * 30 if d.group(2).lower().startswith(("month", "mahin")) else n

    if income == 0:
        raise ValueError(
            "Couldn't find how much money you get each month. "
            "Add something like \"I get ₹15,000 a month from home\"."
        )

    return OnboardingPlan(
        monthly_allowance_paisa=income,
        fixed_bills=bills,
        goal_name=goal_name if goal_amount else None,
        goal_amount_paisa=goal_amount,
        goal_deadline_days=goal_days if goal_amount else None,
        spending_weakness=weakness,
        reasoning_summary="Test mode (no Gemini key): read with simple keyword rules, not AI.",
    )

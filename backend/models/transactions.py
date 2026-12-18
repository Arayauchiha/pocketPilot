from __future__ import annotations

from datetime import datetime
from typing import Optional

from pydantic import BaseModel, Field

from backend.models.enums import EnvelopeName, RailType, TxnType


class Transaction(BaseModel):
    """Transaction modeled after ReBIT Account Aggregator (deposit_v2.0.0) + NPCI MCC."""

    txn_id: str
    timestamp: datetime
    type: TxnType
    mode: str = Field(description="Payment mode, e.g., UPI, IMPS, NEFT, WALLET, NACH")
    rail: RailType
    amount_paisa: int = Field(gt=0)
    mcc: str = Field(min_length=4, max_length=4, description="4-digit NPCI MCC code")
    merchant_name: str
    vpa: Optional[str] = None
    narration: str
    current_balance_paisa: Optional[int] = Field(default=None, ge=0)
    envelope_hint: Optional[EnvelopeName] = None

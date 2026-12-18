from __future__ import annotations

from datetime import date, datetime
from typing import Any, Dict, List, Optional

from pydantic import BaseModel, Field, model_validator

from backend.models.enums import (
    ActionType,
    EMandateStatus,
    EnvelopeName,
    KYCLevel,
    SpendStatus,
    TrustMode,
)

# RBI PPI Wallet Caps (2026) in integer paisa
MIN_KYC_CAP_PAISA = 1_000_000       # ₹10,000
FULL_KYC_CAP_PAISA = 20_000_000   # ₹2,00,000

# RBI Digital Payments – E-mandate Framework (2026)
UPI_AUTOPAY_MAX_TX_PAISA = 1_500_000  # ₹15,000 per transaction
UPI_AUTOPAY_MIN_CAP_PAISA = 50_000    # ₹500: lowest per-reload limit a user can set
PRE_DEBIT_NOTICE_HOURS = 24


def kyc_cap_for_level(level: KYCLevel) -> int:
    return MIN_KYC_CAP_PAISA if level == KYCLevel.MIN_KYC else FULL_KYC_CAP_PAISA


class Envelope(BaseModel):
    name: EnvelopeName
    balance_paisa: int = Field(ge=0, default=0)
    allocated_paisa: int = Field(ge=0, default=0)


class EMandateTopUp(BaseModel):
    mandate_id: str
    amount_paisa: int = Field(gt=0, le=UPI_AUTOPAY_MAX_TX_PAISA)
    target_envelope: EnvelopeName
    status: EMandateStatus = EMandateStatus.PENDING_NOTICE
    notice_sent_at: datetime
    scheduled_debit_at: datetime
    one_time_pin_verified: bool = True
    executed_at: Optional[datetime] = None


class ActionLogEntry(BaseModel):
    action_id: str
    timestamp: datetime
    action_type: ActionType
    trust_mode: TrustMode
    description: str
    deltas_paisa: Dict[str, int] = Field(default_factory=dict)
    reversible: bool = True
    reverted: bool = False
    reverted_at: Optional[datetime] = None
    metadata: Dict[str, Any] = Field(default_factory=dict)


class GoalItem(BaseModel):
    goal_id: str
    name: str
    target_amount_paisa: int = Field(gt=0)
    saved_paisa: int = Field(ge=0, default=0)
    target_date: date
    daily_saving_needed_paisa: int = Field(ge=0)
    created_at: datetime


class WalletState(BaseModel):
    """Single real PPI wallet ledger with software Virtual Envelopes and Bank Vault."""

    user_id: str
    kyc_level: KYCLevel = KYCLevel.FULL_KYC
    trust_mode: TrustMode = TrustMode.COPILOT
    bank_vault_paisa: int = Field(ge=0, default=0)
    bank_vault_overflow_paisa: int = Field(ge=0, default=0)
    wallet_balance_paisa: int = Field(ge=0, default=0)
    envelopes: Dict[EnvelopeName, Envelope] = Field(default_factory=dict)
    pending_topups: List[EMandateTopUp] = Field(default_factory=list)
    action_log: List[ActionLogEntry] = Field(default_factory=list)
    goals: List[GoalItem] = Field(default_factory=list)
    month_end_date: Optional[date] = None
    # User-controlled UPI AutoPay settings (RBI e-mandate: user can cap, pause or revoke anytime)
    autopay_cap_paisa: int = Field(
        default=UPI_AUTOPAY_MAX_TX_PAISA,
        ge=UPI_AUTOPAY_MIN_CAP_PAISA,
        le=UPI_AUTOPAY_MAX_TX_PAISA,
    )
    mandate_paused: bool = False
    aa_consent_granted: bool = True

    @property
    def kyc_cap_paisa(self) -> int:
        return kyc_cap_for_level(self.kyc_level)

    @property
    def remaining_kyc_headroom_paisa(self) -> int:
        return max(0, self.kyc_cap_paisa - self.wallet_balance_paisa)

    @model_validator(mode="after")
    def _validate_ledger_invariants(self) -> "WalletState":
        # Ensure all standard envelopes exist if initialized empty
        if not self.envelopes:
            self.envelopes = {
                name: Envelope(name=name, balance_paisa=0, allocated_paisa=0)
                for name in EnvelopeName
            }
        else:
            for name in EnvelopeName:
                if name not in self.envelopes:
                    self.envelopes[name] = Envelope(name=name, balance_paisa=0, allocated_paisa=0)

        envelope_sum = sum(env.balance_paisa for env in self.envelopes.values())
        if envelope_sum != self.wallet_balance_paisa:
            raise ValueError(
                f"Ledger invariant violated: sum(envelopes)={envelope_sum} != "
                f"wallet_balance_paisa={self.wallet_balance_paisa}"
            )

        if self.wallet_balance_paisa > self.kyc_cap_paisa:
            raise ValueError(
                f"RBI PPI cap exceeded: wallet_balance_paisa={self.wallet_balance_paisa} > "
                f"kyc_cap_paisa={self.kyc_cap_paisa} ({self.kyc_level.value})"
            )
        return self


class SpendResult(BaseModel):
    status: SpendStatus
    amount_paisa: int
    target_envelope: EnvelopeName
    debited_breakdown_paisa: Dict[EnvelopeName, int] = Field(default_factory=dict)
    requires_reality_check: bool = False
    shortfall_paisa: int = 0
    reason: str
    action_ids: List[str] = Field(default_factory=list)


class SafeToSpendSummary(BaseModel):
    days_remaining: int = Field(ge=1)
    total_spendable_paisa: int = Field(ge=0)
    daily_safe_to_spend_paisa: int = Field(ge=0)
    per_envelope_daily_paisa: Dict[EnvelopeName, int] = Field(default_factory=dict)

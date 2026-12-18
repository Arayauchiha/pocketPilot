from __future__ import annotations

import calendar
from datetime import date, datetime, timedelta, timezone
from typing import Dict, List, Optional, Tuple
from uuid import uuid4

from backend.models.enums import (
    ActionType,
    EMandateStatus,
    EnvelopeName,
    KYCLevel,
    SpendStatus,
    TrustMode,
)
from backend.models.wallet import (
    PRE_DEBIT_NOTICE_HOURS,
    UPI_AUTOPAY_MAX_TX_PAISA,
    UPI_AUTOPAY_MIN_CAP_PAISA,
    ActionLogEntry,
    EMandateTopUp,
    Envelope,
    GoalItem,
    SafeToSpendSummary,
    SpendResult,
    WalletState,
)


class WalletEngineError(Exception):
    """Base error for deterministic wallet engine failures."""


class InsufficientBankVaultError(WalletEngineError):
    """Raised when Bank Vault lacks funds for an operation."""


class InsufficientEnvelopeBalanceError(WalletEngineError):
    """Raised when an envelope lacks funds for a shift or direct debit."""


class KYCCapExceededError(WalletEngineError):
    """Raised when an operation would breach the RBI PPI KYC cap."""


class EMandateComplianceError(WalletEngineError):
    """Raised when an e-mandate violates RBI 2026 rules (PIN, ₹15k cap, etc.)."""


class EMandateNoticeWindowError(WalletEngineError):
    """Raised when attempting to execute an e-mandate before the 24h notice window."""


class RevertConflictError(WalletEngineError):
    """Raised when an action cannot be reverted cleanly."""


# Automatic spillover sources in priority order. Never includes GOAL_POCKET.
SPILLOVER_SOURCES: Tuple[EnvelopeName, ...] = (
    EnvelopeName.BUFFER,
    EnvelopeName.LIFESTYLE,
)

BANK_VAULT_KEY = "BANK_VAULT"
BANK_VAULT_OVERFLOW_KEY = "BANK_VAULT_OVERFLOW"


def _utcnow(now: Optional[datetime] = None) -> datetime:
    if now is not None:
        return now
    return datetime.now(timezone.utc)


def _new_id(prefix: str) -> str:
    return f"{prefix}_{uuid4().hex[:12]}"


def _clone_state(state: WalletState) -> WalletState:
    return state.model_copy(deep=True)


def _fmt_inr(paisa: int) -> str:
    rupees, rem = divmod(abs(paisa), 100)
    sign = "-" if paisa < 0 else ""
    if rem == 0:
        return f"{sign}₹{rupees:,}"
    return f"{sign}₹{rupees:,}.{rem:02d}"


def create_wallet(
    user_id: str,
    kyc_level: KYCLevel = KYCLevel.FULL_KYC,
    trust_mode: TrustMode = TrustMode.COPILOT,
    bank_vault_paisa: int = 0,
    month_end_date: Optional[date] = None,
) -> WalletState:
    """Initialize a fresh WalletState with zeroed Virtual Envelopes."""
    envelopes = {
        name: Envelope(name=name, balance_paisa=0, allocated_paisa=0)
        for name in EnvelopeName
    }
    return WalletState(
        user_id=user_id,
        kyc_level=kyc_level,
        trust_mode=trust_mode,
        bank_vault_paisa=bank_vault_paisa,
        bank_vault_overflow_paisa=0,
        wallet_balance_paisa=0,
        envelopes=envelopes,
        month_end_date=month_end_date,
    )


def allocate_onboarding_envelopes(
    state: WalletState,
    allocations_paisa: Dict[EnvelopeName, int],
    now: Optional[datetime] = None,
) -> WalletState:
    """
    Fund Virtual Envelopes from Bank Vault during onboarding/monthly setup.

    Enforces:
    - All amounts >= 0 and Bank Vault has sufficient funds.
    - Non-goal envelopes must fit within the PPI wallet KYC cap.
    - Any GOAL_POCKET amount exceeding remaining KYC headroom routes to
      BANK_VAULT_OVERFLOW automatically.
    """
    ts = _utcnow(now)
    next_state = _clone_state(state)

    for env_name, amt in allocations_paisa.items():
        if amt < 0:
            raise WalletEngineError(f"Allocation for {env_name.value} cannot be negative")

    total_requested = sum(allocations_paisa.values())
    if total_requested == 0:
        return next_state

    if next_state.bank_vault_paisa < total_requested:
        raise InsufficientBankVaultError(
            f"Bank Vault has {next_state.bank_vault_paisa} paisa, needs {total_requested} paisa"
        )

    non_goal_total = sum(
        amt for name, amt in allocations_paisa.items() if name != EnvelopeName.GOAL_POCKET
    )
    if non_goal_total > next_state.remaining_kyc_headroom_paisa:
        raise KYCCapExceededError(
            f"Non-goal allocations ({non_goal_total} paisa) exceed remaining KYC headroom "
            f"({next_state.remaining_kyc_headroom_paisa} paisa)"
        )

    deltas: Dict[str, int] = {BANK_VAULT_KEY: -total_requested}
    next_state.bank_vault_paisa -= total_requested
    overflow_paisa = 0

    # First fund non-goal spending envelopes inside the wallet
    for name, amt in allocations_paisa.items():
        if name == EnvelopeName.GOAL_POCKET or amt == 0:
            continue
        next_state.envelopes[name].balance_paisa += amt
        next_state.envelopes[name].allocated_paisa += amt
        next_state.wallet_balance_paisa += amt
        deltas[name.value] = deltas.get(name.value, 0) + amt

    # Then fund GOAL_POCKET up to remaining KYC headroom; overflow goes to BANK_VAULT_OVERFLOW
    goal_amt = allocations_paisa.get(EnvelopeName.GOAL_POCKET, 0)
    if goal_amt > 0:
        headroom = next_state.remaining_kyc_headroom_paisa
        wallet_goal_part = min(goal_amt, headroom)
        overflow_paisa = goal_amt - wallet_goal_part

        if wallet_goal_part > 0:
            next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa += wallet_goal_part
            next_state.envelopes[EnvelopeName.GOAL_POCKET].allocated_paisa += wallet_goal_part
            next_state.wallet_balance_paisa += wallet_goal_part
            deltas[EnvelopeName.GOAL_POCKET.value] = wallet_goal_part

        if overflow_paisa > 0:
            next_state.bank_vault_overflow_paisa += overflow_paisa
            deltas[BANK_VAULT_OVERFLOW_KEY] = overflow_paisa

    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=ActionType.ONBOARDING_ALLOCATION,
            trust_mode=next_state.trust_mode,
            description=(
                f"Allocated {_fmt_inr(total_requested)} from Bank Vault to envelopes"
                + (f" ({_fmt_inr(overflow_paisa)} routed to Bank Vault Overflow)" if overflow_paisa else "")
            ),
            deltas_paisa=deltas,
            reversible=False,
        )
    )
    return WalletState.model_validate(next_state.model_dump())


def spend_from_envelope(
    state: WalletState,
    amount_paisa: int,
    target_envelope: EnvelopeName,
    description: str = "",
    allow_reality_check_override: bool = False,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, SpendResult]:
    """
    Execute a deterministic spend against a target Virtual Envelope.

    Spillover policy:
    - If target_envelope covers the spend, debit directly.
    - If target_envelope is insufficient (and is not GOAL_POCKET), automatically
      spillover only from BUFFER and/or LIFESTYLE, logging a reversible
      SPILLOVER_TRANSFER ActionLogEntry.
    - Never silently pull from GOAL_POCKET: if target + spillover pool is
      insufficient, flag REQUIRES_REALITY_CHECK unless allow_reality_check_override=True.
    """
    ts = _utcnow(now)
    if amount_paisa <= 0:
        return state, SpendResult(
            status=SpendStatus.REJECTED,
            amount_paisa=amount_paisa,
            target_envelope=target_envelope,
            reason="Spend amount must be positive",
        )

    next_state = _clone_state(state)
    target_bal = next_state.envelopes[target_envelope].balance_paisa

    # Case 1: Target envelope covers the full spend
    if target_bal >= amount_paisa:
        next_state.envelopes[target_envelope].balance_paisa -= amount_paisa
        next_state.wallet_balance_paisa -= amount_paisa
        spend_action_id = _new_id("act")
        next_state.action_log.append(
            ActionLogEntry(
                action_id=spend_action_id,
                timestamp=ts,
                action_type=ActionType.SPEND,
                trust_mode=next_state.trust_mode,
                description=description or f"Spend {_fmt_inr(amount_paisa)} from {target_envelope.value}",
                deltas_paisa={target_envelope.value: -amount_paisa},
                reversible=False,
            )
        )
        validated = WalletState.model_validate(next_state.model_dump())
        return validated, SpendResult(
            status=SpendStatus.COMPLETED,
            amount_paisa=amount_paisa,
            target_envelope=target_envelope,
            debited_breakdown_paisa={target_envelope: amount_paisa},
            reason="Debited directly from target envelope",
            action_ids=[spend_action_id],
        )

    shortfall = amount_paisa - target_bal

    # Case 2: GOAL_POCKET spends never auto-spillover; require explicit Reality Check
    if target_envelope == EnvelopeName.GOAL_POCKET:
        return state, SpendResult(
            status=SpendStatus.REQUIRES_REALITY_CHECK,
            amount_paisa=amount_paisa,
            target_envelope=target_envelope,
            requires_reality_check=True,
            shortfall_paisa=shortfall,
            reason="Goal Pocket cannot auto-spillover; requires Reality Check override",
        )

    # Case 3: Check automatic spillover pool (BUFFER, then LIFESTYLE)
    spillover_sources = [src for src in SPILLOVER_SOURCES if src != target_envelope]
    spillover_plan: Dict[EnvelopeName, int] = {}
    remaining_shortfall = shortfall

    for src in spillover_sources:
        avail = next_state.envelopes[src].balance_paisa
        if avail <= 0 or remaining_shortfall <= 0:
            continue
        take = min(avail, remaining_shortfall)
        spillover_plan[src] = take
        remaining_shortfall -= take

    # Case 3a: Spillover pool covers the shortfall
    if remaining_shortfall == 0:
        action_ids: List[str] = []
        spillover_deltas: Dict[str, int] = {target_envelope.value: shortfall}
        for src, take in spillover_plan.items():
            next_state.envelopes[src].balance_paisa -= take
            spillover_deltas[src.value] = -take
        next_state.envelopes[target_envelope].balance_paisa += shortfall

        spillover_action_id = _new_id("act")
        action_ids.append(spillover_action_id)
        next_state.action_log.append(
            ActionLogEntry(
                action_id=spillover_action_id,
                timestamp=ts,
                action_type=ActionType.SPILLOVER_TRANSFER,
                trust_mode=next_state.trust_mode,
                description=(
                    f"Auto-spillover {_fmt_inr(shortfall)} to {target_envelope.value} from "
                    + ", ".join(f"{k.value} ({_fmt_inr(v)})" for k, v in spillover_plan.items())
                ),
                deltas_paisa=spillover_deltas,
                reversible=True,
            )
        )

        # Now debit the full amount from target_envelope
        next_state.envelopes[target_envelope].balance_paisa -= amount_paisa
        next_state.wallet_balance_paisa -= amount_paisa
        spend_action_id = _new_id("act")
        action_ids.append(spend_action_id)
        next_state.action_log.append(
            ActionLogEntry(
                action_id=spend_action_id,
                timestamp=ts,
                action_type=ActionType.SPEND,
                trust_mode=next_state.trust_mode,
                description=description or f"Spend {_fmt_inr(amount_paisa)} from {target_envelope.value}",
                deltas_paisa={target_envelope.value: -amount_paisa},
                reversible=False,
            )
        )

        breakdown: Dict[EnvelopeName, int] = {}
        if target_bal > 0:
            breakdown[target_envelope] = target_bal
        breakdown.update(spillover_plan)

        validated = WalletState.model_validate(next_state.model_dump())
        return validated, SpendResult(
            status=SpendStatus.COMPLETED_WITH_SPILLOVER,
            amount_paisa=amount_paisa,
            target_envelope=target_envelope,
            debited_breakdown_paisa=breakdown,
            reason="Completed with automatic spillover from Buffer/Lifestyle",
            action_ids=action_ids,
        )

    # Case 4: Target + Buffer + Lifestyle insufficient -> Reality Check required
    if not allow_reality_check_override:
        return state, SpendResult(
            status=SpendStatus.REQUIRES_REALITY_CHECK,
            amount_paisa=amount_paisa,
            target_envelope=target_envelope,
            requires_reality_check=True,
            shortfall_paisa=remaining_shortfall,
            reason=(
                f"Insufficient funds in {target_envelope.value} + Buffer/Lifestyle "
                f"(shortfall {remaining_shortfall} paisa). Goal Pocket untouched; "
                "requires user Reality Check override."
            ),
        )

    # Case 4b: Explicit user Reality Check override -> pull remaining shortfall from GOAL_POCKET
    goal_avail = next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa
    if goal_avail < remaining_shortfall:
        return state, SpendResult(
            status=SpendStatus.REJECTED,
            amount_paisa=amount_paisa,
            target_envelope=target_envelope,
            requires_reality_check=True,
            shortfall_paisa=remaining_shortfall - goal_avail,
            reason="Total wallet balance (including Goal Pocket) is insufficient",
        )

    override_deltas: Dict[str, int] = {}
    breakdown = {}
    if target_bal > 0:
        next_state.envelopes[target_envelope].balance_paisa -= target_bal
        override_deltas[target_envelope.value] = -target_bal
        breakdown[target_envelope] = target_bal

    for src, take in spillover_plan.items():
        next_state.envelopes[src].balance_paisa -= take
        override_deltas[src.value] = -take
        breakdown[src] = take

    next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa -= remaining_shortfall
    override_deltas[EnvelopeName.GOAL_POCKET.value] = -remaining_shortfall
    breakdown[EnvelopeName.GOAL_POCKET] = remaining_shortfall

    next_state.wallet_balance_paisa -= amount_paisa
    override_action_id = _new_id("act")
    next_state.action_log.append(
        ActionLogEntry(
            action_id=override_action_id,
            timestamp=ts,
            action_type=ActionType.REALITY_CHECK_OVERRIDE,
            trust_mode=next_state.trust_mode,
            description=(
                description
                or f"Reality Check override spend {_fmt_inr(amount_paisa)} (pulled {_fmt_inr(remaining_shortfall)} from GOAL_POCKET)"
            ),
            deltas_paisa=override_deltas,
            reversible=False,
        )
    )
    validated = WalletState.model_validate(next_state.model_dump())
    return validated, SpendResult(
        status=SpendStatus.COMPLETED_WITH_SPILLOVER,
        amount_paisa=amount_paisa,
        target_envelope=target_envelope,
        debited_breakdown_paisa=breakdown,
        requires_reality_check=False,
        reason="Completed via explicit Reality Check override using Goal Pocket",
        action_ids=[override_action_id],
    )


def shift_between_envelopes(
    state: WalletState,
    from_envelope: EnvelopeName,
    to_envelope: EnvelopeName,
    amount_paisa: int,
    reason: str = "",
    now: Optional[datetime] = None,
) -> Tuple[WalletState, ActionLogEntry]:
    """Instant internal shift between two Virtual Envelopes (no RBI e-mandate needed)."""
    ts = _utcnow(now)
    if from_envelope == to_envelope:
        raise WalletEngineError("Source and destination envelopes must differ")
    if amount_paisa <= 0:
        raise WalletEngineError("Shift amount must be positive")

    next_state = _clone_state(state)
    avail = next_state.envelopes[from_envelope].balance_paisa
    if avail < amount_paisa:
        raise InsufficientEnvelopeBalanceError(
            f"{from_envelope.value} has {avail} paisa, cannot shift {amount_paisa} paisa"
        )

    next_state.envelopes[from_envelope].balance_paisa -= amount_paisa
    next_state.envelopes[to_envelope].balance_paisa += amount_paisa

    entry = ActionLogEntry(
        action_id=_new_id("act"),
        timestamp=ts,
        action_type=ActionType.INTERNAL_SHIFT,
        trust_mode=next_state.trust_mode,
        description=reason or f"Shifted {_fmt_inr(amount_paisa)} from {from_envelope.value} to {to_envelope.value}",
        deltas_paisa={from_envelope.value: -amount_paisa, to_envelope.value: amount_paisa},
        reversible=True,
    )
    next_state.action_log.append(entry)
    return WalletState.model_validate(next_state.model_dump()), entry


def route_to_goal_overflow(
    state: WalletState,
    amount_paisa: int,
    from_bank_vault: bool = True,
    reason: str = "",
    now: Optional[datetime] = None,
) -> Tuple[WalletState, ActionLogEntry]:
    """Route goal savings exceeding KYC cap or long-term savings to BANK_VAULT_OVERFLOW."""
    ts = _utcnow(now)
    if amount_paisa <= 0:
        raise WalletEngineError("Overflow amount must be positive")

    next_state = _clone_state(state)
    deltas: Dict[str, int] = {BANK_VAULT_OVERFLOW_KEY: amount_paisa}

    if from_bank_vault:
        if next_state.bank_vault_paisa < amount_paisa:
            raise InsufficientBankVaultError(
                f"Bank Vault has {next_state.bank_vault_paisa} paisa, cannot route {amount_paisa} paisa"
            )
        next_state.bank_vault_paisa -= amount_paisa
        deltas[BANK_VAULT_KEY] = -amount_paisa
    else:
        goal_bal = next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa
        if goal_bal < amount_paisa:
            raise InsufficientEnvelopeBalanceError(
                f"GOAL_POCKET has {goal_bal} paisa, cannot route {amount_paisa} paisa"
            )
        next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa -= amount_paisa
        next_state.wallet_balance_paisa -= amount_paisa
        deltas[EnvelopeName.GOAL_POCKET.value] = -amount_paisa

    next_state.bank_vault_overflow_paisa += amount_paisa
    entry = ActionLogEntry(
        action_id=_new_id("act"),
        timestamp=ts,
        action_type=ActionType.GOAL_OVERFLOW_ROUTED,
        trust_mode=next_state.trust_mode,
        description=reason or f"Routed {_fmt_inr(amount_paisa)} to Bank Vault Overflow",
        deltas_paisa=deltas,
        reversible=True,
    )
    next_state.action_log.append(entry)
    return WalletState.model_validate(next_state.model_dump()), entry


def schedule_emandate_topup(
    state: WalletState,
    amount_paisa: int,
    target_envelope: EnvelopeName,
    one_time_pin_verified: bool = True,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, EMandateTopUp]:
    """
    Schedule a Bank-to-Wallet reload under the RBI E-mandate Framework (2026):
    - Variable UPI Autopay max ₹15,000/tx (1,500,000 paisa)
    - One-time PIN verified
    - Mandatory 24-hour pre-debit notice window before execution
    - Respects PPI KYC cap including already-pending topups
    """
    ts = _utcnow(now)
    if state.mandate_paused:
        raise EMandateComplianceError("UPI AutoPay is paused. Resume it to schedule wallet reloads.")
    if not one_time_pin_verified:
        raise EMandateComplianceError("One-time PIN verification is required for UPI Autopay e-mandate")
    if amount_paisa <= 0 or amount_paisa > UPI_AUTOPAY_MAX_TX_PAISA:
        raise EMandateComplianceError(
            f"UPI Autopay amount must be between 1 and {UPI_AUTOPAY_MAX_TX_PAISA} paisa (₹15,000/tx)"
        )
    if amount_paisa > state.autopay_cap_paisa:
        raise EMandateComplianceError(
            f"Reload of ₹{amount_paisa // 100:,} is above your per-reload limit of "
            f"₹{state.autopay_cap_paisa // 100:,}"
        )

    pending_sum = sum(
        t.amount_paisa
        for t in state.pending_topups
        if t.status in (EMandateStatus.PENDING_NOTICE, EMandateStatus.EXECUTABLE)
    )
    if state.wallet_balance_paisa + pending_sum + amount_paisa > state.kyc_cap_paisa:
        raise KYCCapExceededError(
            f"Scheduled top-up would exceed {state.kyc_level.value} cap ({state.kyc_cap_paisa} paisa)"
        )

    next_state = _clone_state(state)
    mandate = EMandateTopUp(
        mandate_id=_new_id("em"),
        amount_paisa=amount_paisa,
        target_envelope=target_envelope,
        status=EMandateStatus.PENDING_NOTICE,
        notice_sent_at=ts,
        scheduled_debit_at=ts + timedelta(hours=PRE_DEBIT_NOTICE_HOURS),
        one_time_pin_verified=True,
    )
    next_state.pending_topups.append(mandate)
    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=ActionType.TOPUP_SCHEDULED,
            trust_mode=next_state.trust_mode,
            description=(
                f"Scheduled ₹{amount_paisa / 100:.2f} UPI Autopay top-up to {target_envelope.value}; "
                f"24h pre-debit notice sent"
            ),
            deltas_paisa={},
            reversible=False,
            metadata={"mandate_id": mandate.mandate_id},
        )
    )
    return WalletState.model_validate(next_state.model_dump()), mandate


def execute_emandate_topup(
    state: WalletState,
    mandate_id: str,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, EMandateTopUp]:
    """Execute a scheduled e-mandate top-up once the 24-hour pre-debit notice has elapsed."""
    ts = _utcnow(now)
    next_state = _clone_state(state)

    mandate = next((m for m in next_state.pending_topups if m.mandate_id == mandate_id), None)
    if mandate is None:
        raise WalletEngineError(f"E-mandate {mandate_id} not found")
    if mandate.status not in (EMandateStatus.PENDING_NOTICE, EMandateStatus.EXECUTABLE):
        raise EMandateComplianceError(f"E-mandate {mandate_id} is {mandate.status.value}, cannot execute")
    if next_state.mandate_paused:
        raise EMandateComplianceError("UPI AutoPay is paused; scheduled reloads will not be debited")
    if ts < mandate.scheduled_debit_at:
        raise EMandateNoticeWindowError(
            f"24h pre-debit notice window not elapsed until {mandate.scheduled_debit_at.isoformat()}"
        )
    if next_state.bank_vault_paisa < mandate.amount_paisa:
        raise InsufficientBankVaultError(
            f"Bank Vault has {next_state.bank_vault_paisa} paisa, needs {mandate.amount_paisa} paisa"
        )
    if next_state.wallet_balance_paisa + mandate.amount_paisa > next_state.kyc_cap_paisa:
        raise KYCCapExceededError("Executing top-up would exceed PPI KYC cap")

    next_state.bank_vault_paisa -= mandate.amount_paisa
    next_state.wallet_balance_paisa += mandate.amount_paisa
    next_state.envelopes[mandate.target_envelope].balance_paisa += mandate.amount_paisa
    mandate.status = EMandateStatus.COMPLETED
    mandate.executed_at = ts

    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=ActionType.TOPUP_EXECUTED,
            trust_mode=next_state.trust_mode,
            description=f"Executed e-mandate {mandate_id}: +{_fmt_inr(mandate.amount_paisa)} to {mandate.target_envelope.value}",
            deltas_paisa={
                BANK_VAULT_KEY: -mandate.amount_paisa,
                mandate.target_envelope.value: mandate.amount_paisa,
            },
            reversible=True,
            metadata={"mandate_id": mandate_id},
        )
    )
    return WalletState.model_validate(next_state.model_dump()), mandate


def skip_emandate_topup(
    state: WalletState,
    mandate_id: str,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, EMandateTopUp]:
    """User opts out of one scheduled reload (the Skip action on the 24h pre-debit notice)."""
    ts = _utcnow(now)
    next_state = _clone_state(state)

    mandate = next((m for m in next_state.pending_topups if m.mandate_id == mandate_id), None)
    if mandate is None:
        raise WalletEngineError(f"E-mandate {mandate_id} not found")
    if mandate.status not in (EMandateStatus.PENDING_NOTICE, EMandateStatus.EXECUTABLE):
        raise EMandateComplianceError(f"E-mandate {mandate_id} is {mandate.status.value}, cannot skip")

    mandate.status = EMandateStatus.CANCELLED
    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=ActionType.TOPUP_SKIPPED,
            trust_mode=next_state.trust_mode,
            description=(
                f"Skipped ₹{mandate.amount_paisa / 100:.2f} reload to {mandate.target_envelope.value}; "
                "no bank debit"
            ),
            deltas_paisa={},
            reversible=False,
            metadata={"mandate_id": mandate_id},
        )
    )
    return WalletState.model_validate(next_state.model_dump()), mandate


def update_mandate_settings(
    state: WalletState,
    autopay_cap_paisa: Optional[int] = None,
    paused: Optional[bool] = None,
    now: Optional[datetime] = None,
) -> WalletState:
    """Change the per-reload AutoPay limit and/or pause state. Logged, not reversible (user setting)."""
    ts = _utcnow(now)
    next_state = _clone_state(state)
    changes: List[str] = []

    if autopay_cap_paisa is not None and not (
        UPI_AUTOPAY_MIN_CAP_PAISA <= autopay_cap_paisa <= UPI_AUTOPAY_MAX_TX_PAISA
    ):
        raise EMandateComplianceError("Per-reload limit must be between ₹500 and ₹15,000")
    if autopay_cap_paisa is not None and autopay_cap_paisa != next_state.autopay_cap_paisa:
        next_state.autopay_cap_paisa = autopay_cap_paisa
        changes.append(f"per-reload limit set to ₹{autopay_cap_paisa // 100:,}")
    if paused is not None and paused != next_state.mandate_paused:
        next_state.mandate_paused = paused
        changes.append("AutoPay paused" if paused else "AutoPay resumed")

    if changes:
        next_state.action_log.append(
            ActionLogEntry(
                action_id=_new_id("act"),
                timestamp=ts,
                action_type=ActionType.MANDATE_SETTINGS_CHANGED,
                trust_mode=next_state.trust_mode,
                description=(lambda t: t[:1].upper() + t[1:])("; ".join(changes)),
                deltas_paisa={},
                reversible=False,
            )
        )
    return WalletState.model_validate(next_state.model_dump())


def revert_action(
    state: WalletState,
    action_id: str,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, ActionLogEntry]:
    """1-tap revert of a logged reversible action by applying inverse deltas."""
    ts = _utcnow(now)
    next_state = _clone_state(state)

    target = next((a for a in next_state.action_log if a.action_id == action_id), None)
    if target is None:
        raise WalletEngineError(f"Action {action_id} not found")
    if not target.reversible:
        raise RevertConflictError(f"Action {action_id} is not reversible")
    if target.reverted:
        raise RevertConflictError(f"Action {action_id} was already reverted")

    inverse_deltas: Dict[str, int] = {}
    wallet_delta = 0

    for key, delta in target.deltas_paisa.items():
        inv = -delta
        inverse_deltas[key] = inv
        if key == BANK_VAULT_KEY:
            if next_state.bank_vault_paisa + inv < 0:
                raise RevertConflictError("Insufficient Bank Vault balance to revert")
            next_state.bank_vault_paisa += inv
        elif key == BANK_VAULT_OVERFLOW_KEY:
            if next_state.bank_vault_overflow_paisa + inv < 0:
                raise RevertConflictError("Insufficient BANK_VAULT_OVERFLOW balance to revert")
            next_state.bank_vault_overflow_paisa += inv
        else:
            env_name = EnvelopeName(key)
            if next_state.envelopes[env_name].balance_paisa + inv < 0:
                raise RevertConflictError(
                    f"Cannot revert: {env_name.value} funds have already been spent or shifted"
                )
            next_state.envelopes[env_name].balance_paisa += inv
            wallet_delta += inv

    if next_state.wallet_balance_paisa + wallet_delta < 0:
        raise RevertConflictError("Wallet balance cannot go negative during revert")
    if next_state.wallet_balance_paisa + wallet_delta > next_state.kyc_cap_paisa:
        raise KYCCapExceededError("Reverting action would exceed PPI KYC cap")

    next_state.wallet_balance_paisa += wallet_delta

    # If this action funded a specific GoalItem, roll back its saved_paisa too
    goal_id = target.metadata.get("goal_id")
    if goal_id:
        goal_obj = next((g for g in next_state.goals if g.goal_id == goal_id), None)
        if goal_obj is not None:
            funded_delta = target.deltas_paisa.get(EnvelopeName.GOAL_POCKET.value, 0) + target.deltas_paisa.get(
                BANK_VAULT_OVERFLOW_KEY, 0
            )
            if funded_delta > 0:
                goal_obj.saved_paisa = max(0, goal_obj.saved_paisa - funded_delta)
                days_until = max(1, (goal_obj.target_date - ts.date()).days)
                remaining = max(0, goal_obj.target_amount_paisa - goal_obj.saved_paisa)
                goal_obj.daily_saving_needed_paisa = remaining // days_until

    target.reverted = True
    target.reverted_at = ts

    revert_entry = ActionLogEntry(
        action_id=_new_id("act"),
        timestamp=ts,
        action_type=ActionType.REVERT,
        trust_mode=next_state.trust_mode,
        description=f"Reverted action {action_id}: {target.description}",
        deltas_paisa=inverse_deltas,
        reversible=False,
        metadata={"reverted_action_id": action_id},
    )
    next_state.action_log.append(revert_entry)
    return WalletState.model_validate(next_state.model_dump()), revert_entry


def calculate_safe_to_spend(
    state: WalletState,
    as_of_date: Optional[date] = None,
) -> SafeToSpendSummary:
    """
    Calculate deterministic daily safe-to-spend in integer paisa.
    Excludes GOAL_POCKET from spendable daily budget and guards days_remaining >= 1.
    """
    today = as_of_date or date.today()
    if state.month_end_date is not None:
        month_end = state.month_end_date
    else:
        last_day = calendar.monthrange(today.year, today.month)[1]
        month_end = date(today.year, today.month, last_day)

    days_remaining = max(1, (month_end - today).days + 1)

    spendable_envelopes = [
        name for name in EnvelopeName if name != EnvelopeName.GOAL_POCKET
    ]
    total_spendable = sum(state.envelopes[name].balance_paisa for name in spendable_envelopes)
    per_envelope_daily = {
        name: state.envelopes[name].balance_paisa // days_remaining
        for name in EnvelopeName
    }

    return SafeToSpendSummary(
        days_remaining=days_remaining,
        total_spendable_paisa=total_spendable,
        daily_safe_to_spend_paisa=total_spendable // days_remaining,
        per_envelope_daily_paisa=per_envelope_daily,
    )


def add_goal(
    state: WalletState,
    name: str,
    target_amount_paisa: int,
    target_date: date,
    initial_deposit_paisa: int = 0,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, GoalItem]:
    """
    Create a savings goal with a calendar target date and deterministic daily saving target.
    Optional initial_deposit_paisa moves from Bank Vault into GOAL_POCKET (or BANK_VAULT_OVERFLOW
    if exceeding the PPI KYC cap).
    """
    ts = _utcnow(now)
    if target_amount_paisa <= 0:
        raise WalletEngineError("Goal target amount must be positive")
    if initial_deposit_paisa < 0:
        raise WalletEngineError("Initial deposit cannot be negative")

    next_state = _clone_state(state)
    deltas: Dict[str, int] = {}

    if initial_deposit_paisa > 0:
        if next_state.bank_vault_paisa < initial_deposit_paisa:
            raise InsufficientBankVaultError(
                f"Bank Vault has {next_state.bank_vault_paisa} paisa, needs {initial_deposit_paisa} paisa"
            )
        next_state.bank_vault_paisa -= initial_deposit_paisa
        deltas[BANK_VAULT_KEY] = -initial_deposit_paisa

        headroom = next_state.remaining_kyc_headroom_paisa
        wallet_part = min(initial_deposit_paisa, headroom)
        overflow_part = initial_deposit_paisa - wallet_part

        if wallet_part > 0:
            next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa += wallet_part
            next_state.envelopes[EnvelopeName.GOAL_POCKET].allocated_paisa += wallet_part
            next_state.wallet_balance_paisa += wallet_part
            deltas[EnvelopeName.GOAL_POCKET.value] = wallet_part
        if overflow_part > 0:
            next_state.bank_vault_overflow_paisa += overflow_part
            deltas[BANK_VAULT_OVERFLOW_KEY] = overflow_part

    days_until = max(1, (target_date - ts.date()).days)
    remaining = max(0, target_amount_paisa - initial_deposit_paisa)
    daily_needed = remaining // days_until

    goal = GoalItem(
        goal_id=_new_id("goal"),
        name=name.strip(),
        target_amount_paisa=target_amount_paisa,
        saved_paisa=initial_deposit_paisa,
        target_date=target_date,
        daily_saving_needed_paisa=daily_needed,
        created_at=ts,
    )
    next_state.goals.append(goal)
    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=ActionType.GOAL_CREATED,
            trust_mode=next_state.trust_mode,
            description=(
                f"Created goal '{goal.name}' (target {_fmt_inr(target_amount_paisa)} by "
                f"{target_date.isoformat()}, {_fmt_inr(daily_needed)}/day)"
            ),
            deltas_paisa=deltas,
            reversible=bool(deltas),
            metadata={"goal_id": goal.goal_id},
        )
    )
    return WalletState.model_validate(next_state.model_dump()), goal


def set_aa_consent(
    state: WalletState,
    granted: bool,
    now: Optional[datetime] = None,
) -> WalletState:
    """Update DPDP Act ReBIT Account Aggregator data access consent."""
    ts = _utcnow(now)
    next_state = _clone_state(state)
    next_state.aa_consent_granted = granted
    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=ActionType.DPDP_CONSENT_UPDATED,
            trust_mode=next_state.trust_mode,
            description=(
                "Granted DPDP read-only AA transaction consent"
                if granted
                else "Revoked DPDP AA transaction consent (AI feed access paused)"
            ),
            deltas_paisa={},
            reversible=False,
        )
    )
    return WalletState.model_validate(next_state.model_dump())


def park_cool_off(
    state: WalletState,
    purchase_desc: str,
    amount_paisa: int,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, ActionLogEntry]:
    """Log a 48-hour impulse cool-off decision without touching any balances."""
    ts = _utcnow(now)
    if amount_paisa <= 0:
        raise WalletEngineError("Cool-off amount must be positive")
    next_state = _clone_state(state)
    entry = ActionLogEntry(
        action_id=_new_id("act"),
        timestamp=ts,
        action_type=ActionType.COOL_OFF_PARKED,
        trust_mode=next_state.trust_mode,
        description=f"Skipped '{purchase_desc}' · kept ₹{amount_paisa // 100:,} in wallet",
        deltas_paisa={},
        reversible=False,
    )
    next_state.action_log.append(entry)
    return WalletState.model_validate(next_state.model_dump()), entry


def fund_goal(
    state: WalletState,
    goal_id: str,
    amount_paisa: int,
    source_envelope: Optional[EnvelopeName] = None,
    now: Optional[datetime] = None,
) -> Tuple[WalletState, GoalItem]:
    """
    Fund a specific GoalItem from a spending envelope (instant internal shift to GOAL_POCKET)
    or from Bank Vault (routing overflow above KYC cap to BANK_VAULT_OVERFLOW).
    """
    ts = _utcnow(now)
    if amount_paisa <= 0:
        raise WalletEngineError("Contribution amount must be positive")
    if source_envelope == EnvelopeName.GOAL_POCKET:
        raise WalletEngineError("Source cannot be GOAL_POCKET")

    next_state = _clone_state(state)
    goal = next((g for g in next_state.goals if g.goal_id == goal_id), None)
    if goal is None:
        raise WalletEngineError(f"Goal '{goal_id}' not found")

    remaining_needed = goal.target_amount_paisa - goal.saved_paisa
    if remaining_needed <= 0:
        raise WalletEngineError(f"Goal '{goal.name}' is already 100% funded")
    if amount_paisa > remaining_needed:
        raise WalletEngineError(
            f"Amount exceeds remaining goal target (only ₹{remaining_needed // 100:,} left to reach '{goal.name}')"
        )

    deltas: Dict[str, int] = {}
    if source_envelope is not None:
        avail = next_state.envelopes[source_envelope].balance_paisa
        if avail < amount_paisa:
            raise InsufficientEnvelopeBalanceError(
                f"{source_envelope.value} has {avail} paisa, cannot contribute {amount_paisa} paisa"
            )
        next_state.envelopes[source_envelope].balance_paisa -= amount_paisa
        next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa += amount_paisa
        deltas = {source_envelope.value: -amount_paisa, EnvelopeName.GOAL_POCKET.value: amount_paisa}
        action_type = ActionType.INTERNAL_SHIFT
        desc = f"Funded '{goal.name}' with ₹{amount_paisa // 100:,} from {source_envelope.value}"
    else:
        if next_state.bank_vault_paisa < amount_paisa:
            raise InsufficientBankVaultError(
                f"Bank Vault has {next_state.bank_vault_paisa} paisa, needs {amount_paisa} paisa"
            )
        next_state.bank_vault_paisa -= amount_paisa
        deltas[BANK_VAULT_KEY] = -amount_paisa
        headroom = next_state.remaining_kyc_headroom_paisa
        wallet_part = min(amount_paisa, headroom)
        overflow_part = amount_paisa - wallet_part
        if wallet_part > 0:
            next_state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa += wallet_part
            next_state.wallet_balance_paisa += wallet_part
            deltas[EnvelopeName.GOAL_POCKET.value] = wallet_part
        if overflow_part > 0:
            next_state.bank_vault_overflow_paisa += overflow_part
            deltas[BANK_VAULT_OVERFLOW_KEY] = overflow_part
        action_type = ActionType.GOAL_OVERFLOW_ROUTED if overflow_part > 0 else ActionType.TOPUP_EXECUTED
        desc = f"Funded '{goal.name}' with ₹{amount_paisa // 100:,} from Bank Vault"

    goal.saved_paisa += amount_paisa
    days_until = max(1, (goal.target_date - ts.date()).days)
    remaining = max(0, goal.target_amount_paisa - goal.saved_paisa)
    goal.daily_saving_needed_paisa = remaining // days_until

    next_state.action_log.append(
        ActionLogEntry(
            action_id=_new_id("act"),
            timestamp=ts,
            action_type=action_type,
            trust_mode=next_state.trust_mode,
            description=desc,
            deltas_paisa=deltas,
            reversible=(source_envelope is not None),
            metadata={"goal_id": goal_id},
        )
    )
    return WalletState.model_validate(next_state.model_dump()), goal

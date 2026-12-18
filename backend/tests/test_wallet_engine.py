from __future__ import annotations

from datetime import date, datetime, timedelta, timezone

import pytest

from backend.engine.wallet_engine import (
    EMandateComplianceError,
    EMandateNoticeWindowError,
    InsufficientBankVaultError,
    KYCCapExceededError,
    RevertConflictError,
    allocate_onboarding_envelopes,
    calculate_safe_to_spend,
    create_wallet,
    execute_emandate_topup,
    revert_action,
    route_to_goal_overflow,
    schedule_emandate_topup,
    shift_between_envelopes,
    spend_from_envelope,
)
from backend.models import (
    ActionType,
    EMandateStatus,
    EnvelopeName,
    KYCLevel,
    SpendStatus,
    TrustMode,
)


def _now() -> datetime:
    return datetime(2026, 12, 18, 12, 0, tzinfo=timezone.utc)


def test_onboarding_allocation_and_goal_overflow_min_kyc() -> None:
    state = create_wallet(
        user_id="u_01",
        kyc_level=KYCLevel.MIN_KYC,
        trust_mode=TrustMode.COPILOT,
        bank_vault_paisa=2_500_000,  # ₹25,000
    )
    # Allocate ₹7,000 to spending envelopes + ₹5,000 to GOAL_POCKET (exceeds ₹10,000 Min-KYC cap by ₹2,000)
    updated = allocate_onboarding_envelopes(
        state,
        {
            EnvelopeName.FOOD: 400_000,
            EnvelopeName.COMMUTE: 150_000,
            EnvelopeName.ESSENTIALS: 150_000,
            EnvelopeName.GOAL_POCKET: 500_000,
        },
        now=_now(),
    )
    assert updated.wallet_balance_paisa == 1_000_000  # Capped at ₹10,000
    assert updated.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa == 300_000
    assert updated.bank_vault_overflow_paisa == 200_000  # ₹2,000 overflow routed safely
    assert updated.bank_vault_paisa == 1_300_000


def test_non_goal_allocation_exceeding_kyc_raises() -> None:
    state = create_wallet(user_id="u_02", kyc_level=KYCLevel.MIN_KYC, bank_vault_paisa=2_000_000)
    with pytest.raises(KYCCapExceededError):
        allocate_onboarding_envelopes(state, {EnvelopeName.FOOD: 1_100_000}, now=_now())


def test_insufficient_bank_vault_raises() -> None:
    state = create_wallet(user_id="u_03", bank_vault_paisa=100_000)
    with pytest.raises(InsufficientBankVaultError):
        allocate_onboarding_envelopes(state, {EnvelopeName.FOOD: 200_000}, now=_now())


def test_spend_direct_and_spillover_never_touches_goal_pocket() -> None:
    state = create_wallet(user_id="u_04", bank_vault_paisa=2_000_000)
    state = allocate_onboarding_envelopes(
        state,
        {
            EnvelopeName.FOOD: 50_000,       # ₹500
            EnvelopeName.BUFFER: 30_000,     # ₹300
            EnvelopeName.LIFESTYLE: 40_000,  # ₹400
            EnvelopeName.GOAL_POCKET: 500_000,  # ₹5,000
        },
        now=_now(),
    )

    # Spend ₹1,000 from FOOD -> ₹500 FOOD + ₹300 BUFFER + ₹200 LIFESTYLE
    state, res = spend_from_envelope(
        state, amount_paisa=100_000, target_envelope=EnvelopeName.FOOD, description="Dinner", now=_now()
    )
    assert res.status == SpendStatus.COMPLETED_WITH_SPILLOVER
    assert res.debited_breakdown_paisa == {
        EnvelopeName.FOOD: 50_000,
        EnvelopeName.BUFFER: 30_000,
        EnvelopeName.LIFESTYLE: 20_000,
    }
    assert state.envelopes[EnvelopeName.FOOD].balance_paisa == 0
    assert state.envelopes[EnvelopeName.BUFFER].balance_paisa == 0
    assert state.envelopes[EnvelopeName.LIFESTYLE].balance_paisa == 20_000
    assert state.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa == 500_000
    assert any(a.action_type == ActionType.SPILLOVER_TRANSFER and a.reversible for a in state.action_log)

    # Now try ₹2,899 impulse purchase from LIFESTYLE (only ₹200 left; ₹5,000 in GOAL_POCKET)
    unchanged, res2 = spend_from_envelope(
        state, amount_paisa=289_900, target_envelope=EnvelopeName.LIFESTYLE, description="Snitch Jacket", now=_now()
    )
    assert res2.status == SpendStatus.REQUIRES_REALITY_CHECK
    assert res2.requires_reality_check is True
    assert res2.shortfall_paisa == 269_900
    assert unchanged.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa == 500_000

    # Explicit Reality Check override allows pulling from GOAL_POCKET
    overridden, res3 = spend_from_envelope(
        state,
        amount_paisa=289_900,
        target_envelope=EnvelopeName.LIFESTYLE,
        description="Snitch Jacket Override",
        allow_reality_check_override=True,
        now=_now(),
    )
    assert res3.status == SpendStatus.COMPLETED_WITH_SPILLOVER
    assert overridden.envelopes[EnvelopeName.GOAL_POCKET].balance_paisa == 230_100


def test_internal_shift_and_1tap_revert() -> None:
    state = create_wallet(user_id="u_05", bank_vault_paisa=1_000_000)
    state = allocate_onboarding_envelopes(
        state, {EnvelopeName.LIFESTYLE: 200_000, EnvelopeName.FOOD: 100_000}, now=_now()
    )

    state, shift_entry = shift_between_envelopes(
        state, EnvelopeName.LIFESTYLE, EnvelopeName.FOOD, 50_000, now=_now()
    )
    assert state.envelopes[EnvelopeName.FOOD].balance_paisa == 150_000
    assert state.envelopes[EnvelopeName.LIFESTYLE].balance_paisa == 150_000

    state, _ = revert_action(state, shift_entry.action_id, now=_now())
    assert state.envelopes[EnvelopeName.FOOD].balance_paisa == 100_000
    assert state.envelopes[EnvelopeName.LIFESTYLE].balance_paisa == 200_000

    # Reverting again fails
    with pytest.raises(RevertConflictError):
        revert_action(state, shift_entry.action_id, now=_now())


def test_revert_fails_if_funds_already_spent() -> None:
    state = create_wallet(user_id="u_06", bank_vault_paisa=1_000_000)
    state = allocate_onboarding_envelopes(
        state, {EnvelopeName.LIFESTYLE: 100_000, EnvelopeName.FOOD: 0}, now=_now()
    )
    state, shift_entry = shift_between_envelopes(
        state, EnvelopeName.LIFESTYLE, EnvelopeName.FOOD, 50_000, now=_now()
    )
    state, _ = spend_from_envelope(state, 50_000, EnvelopeName.FOOD, now=_now())
    with pytest.raises(RevertConflictError):
        revert_action(state, shift_entry.action_id, now=_now())


def test_emandate_2026_rules_pin_cap_and_24h_notice() -> None:
    t0 = _now()
    state = create_wallet(user_id="u_07", bank_vault_paisa=3_000_000)

    # Missing one-time PIN fails
    with pytest.raises(EMandateComplianceError):
        schedule_emandate_topup(
            state, 100_000, EnvelopeName.FOOD, one_time_pin_verified=False, now=t0
        )

    # Exceeding ₹15,000/tx cap fails
    with pytest.raises(EMandateComplianceError):
        schedule_emandate_topup(state, 1_500_001, EnvelopeName.FOOD, now=t0)

    # Valid schedule
    state, mandate = schedule_emandate_topup(state, 500_000, EnvelopeName.FOOD, now=t0)
    assert mandate.status == EMandateStatus.PENDING_NOTICE

    # Executing before 24 hours raises EMandateNoticeWindowError
    with pytest.raises(EMandateNoticeWindowError):
        execute_emandate_topup(state, mandate.mandate_id, now=t0 + timedelta(hours=23, minutes=59))

    # Executing at 24 hours succeeds
    state, done_mandate = execute_emandate_topup(
        state, mandate.mandate_id, now=t0 + timedelta(hours=24)
    )
    assert done_mandate.status == EMandateStatus.COMPLETED
    assert state.envelopes[EnvelopeName.FOOD].balance_paisa == 500_000
    assert state.bank_vault_paisa == 2_500_000


def test_route_to_goal_overflow() -> None:
    state = create_wallet(user_id="u_08", bank_vault_paisa=1_000_000)
    state, _ = route_to_goal_overflow(state, 300_000, from_bank_vault=True, now=_now())
    assert state.bank_vault_paisa == 700_000
    assert state.bank_vault_overflow_paisa == 300_000


def test_safe_to_spend_excludes_goal_and_guards_zero_days() -> None:
    state = create_wallet(
        user_id="u_09",
        bank_vault_paisa=2_000_000,
        month_end_date=date(2026, 12, 31),
    )
    state = allocate_onboarding_envelopes(
        state,
        {
            EnvelopeName.FOOD: 300_000,
            EnvelopeName.COMMUTE: 100_000,
            EnvelopeName.GOAL_POCKET: 500_000,
        },
        now=_now(),
    )
    summary = calculate_safe_to_spend(state, as_of_date=date(2026, 12, 31))
    assert summary.days_remaining == 1
    assert summary.total_spendable_paisa == 400_000
    assert summary.daily_safe_to_spend_paisa == 400_000

    # Past month_end_date still guards days_remaining >= 1
    past_summary = calculate_safe_to_spend(state, as_of_date=date(2027, 1, 2))
    assert past_summary.days_remaining == 1

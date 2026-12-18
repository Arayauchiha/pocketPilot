from __future__ import annotations

import json
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Dict, List

# Allow running `python cli.py` directly from backend/ as well as `python -m backend.cli`
_REPO_ROOT = Path(__file__).resolve().parents[1]
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from rich.console import Console
from rich.panel import Panel
from rich.prompt import Confirm, IntPrompt, Prompt
from rich.table import Table

from backend.ai.copilot import (
    MissingGeminiAPIKeyError,
    OnboardingPlan,
    disambiguate_transaction,
    generate_reality_check,
    parse_onboarding_prompt,
)
from backend.engine.wallet_engine import (
    WalletEngineError,
    allocate_onboarding_envelopes,
    calculate_safe_to_spend,
    create_wallet,
    execute_emandate_topup,
    revert_action,
    schedule_emandate_topup,
    spend_from_envelope,
)
from backend.models import (
    EMandateStatus,
    EnvelopeName,
    KYCLevel,
    SpendStatus,
    Transaction,
    TrustMode,
    WalletState,
)

console = Console()
SAMPLE_DATA_PATH = Path(__file__).resolve().parent / "data" / "sample_transactions.json"

ENVELOPE_COLORS: Dict[EnvelopeName, str] = {
    EnvelopeName.FOOD: "green",
    EnvelopeName.COMMUTE: "cyan",
    EnvelopeName.ESSENTIALS: "blue",
    EnvelopeName.LIFESTYLE: "magenta",
    EnvelopeName.BUFFER: "yellow",
    EnvelopeName.GOAL_POCKET: "bright_green",
}


def format_inr(paisa: int) -> str:
    sign = "-" if paisa < 0 else ""
    abs_p = abs(paisa)
    rupees = abs_p // 100
    rem = abs_p % 100
    if rem == 0:
        return f"{sign}₹{rupees:,}"
    return f"{sign}₹{rupees:,}.{rem:02d}"


def build_default_student_wallet() -> WalletState:
    """Create a sensible default student wallet (₹18k allowance, ₹8.7k in Bank Vault)."""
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
            EnvelopeName.FOOD: 300_000,
            EnvelopeName.COMMUTE: 100_000,
            EnvelopeName.ESSENTIALS: 150_000,
            EnvelopeName.LIFESTYLE: 100_000,
            EnvelopeName.BUFFER: 50_000,
            EnvelopeName.GOAL_POCKET: 230_000,
        },
    )


def compute_deterministic_allocations(plan: OnboardingPlan) -> Dict[EnvelopeName, int]:
    """Deterministically split spendable allowance into Virtual Envelopes."""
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


def render_wallet_summary(state: WalletState) -> None:
    safe = calculate_safe_to_spend(state)
    header = (
        f"[bold]User:[/bold] {state.user_id}  |  "
        f"[bold]KYC:[/bold] {state.kyc_level.value} (Cap {format_inr(state.kyc_cap_paisa)})  |  "
        f"[bold]Trust Dial:[/bold] [cyan]{state.trust_mode.value}[/cyan]\n"
        f"[bold]Bank Vault (Locked Bills):[/bold] {format_inr(state.bank_vault_paisa)}  |  "
        f"[bold]BANK_VAULT_OVERFLOW:[/bold] {format_inr(state.bank_vault_overflow_paisa)}\n"
        f"[bold]Paytm Wallet Balance:[/bold] [green]{format_inr(state.wallet_balance_paisa)}[/green]  |  "
        f"[bold]Daily Safe-to-Spend ({safe.days_remaining}d):[/bold] [yellow]{format_inr(safe.daily_safe_to_spend_paisa)}/day[/yellow]"
    )
    console.print(Panel(header, title="Paytm PocketPilot — Live Ledger", border_style="bright_blue"))

    table = Table(show_header=True, header_style="bold magenta")
    table.add_column("Virtual Envelope")
    table.add_column("Balance", justify="right")
    table.add_column("Allocated", justify="right")
    table.add_column("Daily Pace", justify="right")

    for name in EnvelopeName:
        env = state.envelopes[name]
        color = ENVELOPE_COLORS[name]
        pace = safe.per_envelope_daily_paisa.get(name, 0)
        table.add_row(
            f"[{color}]{name.value}[/{color}]",
            format_inr(env.balance_paisa),
            format_inr(env.allocated_paisa),
            "—" if name == EnvelopeName.GOAL_POCKET else f"{format_inr(pace)}/day",
        )
    console.print(table)


def _handle_missing_key(err: MissingGeminiAPIKeyError) -> None:
    console.print(
        Panel(
            f"[red]{err}[/red]\n\n"
            "Copy [bold]backend/.env.example[/bold] to [bold]backend/.env[/bold] and add your "
            "Gemini API key, then restart the CLI.",
            title="Gemini API Key Not Configured",
            border_style="red",
        )
    )


def flow_onboarding(state: WalletState) -> WalletState:
    console.rule("[bold cyan]1. Onboarding Test (Hinglish -> Split Plan)")
    kyc_choice = Prompt.ask("Select KYC level", choices=["FULL_KYC", "MIN_KYC"], default="FULL_KYC")
    default_msg = (
        "Bhai mahine ka 18k aata hai ghar se, 8k PG rent aur 700 wifi. "
        "Goa trip ke liye 3k bachana hai 30 din mein. Raat ko Swiggy pe zyada kharch ho jata hai."
    )
    raw_text = Prompt.ask("Paste Hinglish onboarding message", default=default_msg)

    try:
        with console.status("Parsing Hinglish prompt with Gemini..."):
            plan = parse_onboarding_prompt(raw_text)
    except MissingGeminiAPIKeyError as err:
        _handle_missing_key(err)
        return state
    except Exception as exc:
        console.print(f"[red]Gemini error:[/red] {exc}")
        return state

    console.print(
        Panel(
            f"[bold]Monthly Allowance:[/bold] {format_inr(plan.monthly_allowance_paisa)}\n"
            f"[bold]Fixed Bills:[/bold] "
            + (", ".join(f"{b.name} ({format_inr(b.amount_paisa)})" for b in plan.fixed_bills) or "None")
            + f"\n[bold]Goal:[/bold] {plan.goal_name or 'None'} ({format_inr(plan.goal_amount_paisa)})\n"
            f"[bold]Weakness:[/bold] {plan.spending_weakness or 'N/A'}\n"
            f"[bold]AI Summary:[/bold] {plan.reasoning_summary}",
            title="Parsed OnboardingPlan (LLM)",
            border_style="green",
        )
    )

    allocations = compute_deterministic_allocations(plan)
    fresh = create_wallet(
        user_id=state.user_id,
        kyc_level=KYCLevel(kyc_choice),
        trust_mode=state.trust_mode,
        bank_vault_paisa=plan.monthly_allowance_paisa,
        month_end_date=state.month_end_date,
    )
    try:
        updated = allocate_onboarding_envelopes(fresh, allocations)
    except WalletEngineError as exc:
        console.print(f"[red]Engine allocation error:[/red] {exc}")
        return state

    render_wallet_summary(updated)
    return updated


def flow_categorize_sample_feed() -> None:
    console.rule("[bold cyan]2. Auto-Categorize Sample Feed")
    raw = json.loads(SAMPLE_DATA_PATH.read_text(encoding="utf-8"))
    all_txns = [Transaction.model_validate(item) for item in raw["transactions"]]

    mode = Prompt.ask(
        "Choose subset: [1] Ambiguous Kirana (5411) & P2P (0000)  [2] Late-night spends  [3] All 30",
        choices=["1", "2", "3"],
        default="1",
    )
    if mode == "1":
        subset = [t for t in all_txns if t.mcc in ("5411", "0000") and t.type.value == "DEBIT"]
    elif mode == "2":
        subset = [t for t in all_txns if t.timestamp.hour >= 22 or t.timestamp.hour <= 2]
    else:
        subset = all_txns

    table = Table(show_header=True, header_style="bold cyan")
    table.add_column("ID")
    table.add_column("Time")
    table.add_column("Merchant")
    table.add_column("MCC")
    table.add_column("Amount", justify="right")
    table.add_column("Envelope")
    table.add_column("Conf", justify="right")
    table.add_column("AI Reason")

    try:
        with console.status(f"Disambiguating {len(subset)} transactions with Gemini..."):
            for idx, txn in enumerate(subset):
                res = disambiguate_transaction(txn, all_txns[: max(0, idx)])
                color = ENVELOPE_COLORS[res.envelope]
                table.add_row(
                    txn.txn_id,
                    txn.timestamp.strftime("%d %b %H:%M"),
                    txn.merchant_name,
                    txn.mcc,
                    format_inr(txn.amount_paisa),
                    f"[{color}]{res.envelope.value}[/{color}]",
                    f"{res.confidence:.2f}",
                    res.reason,
                )
    except MissingGeminiAPIKeyError as err:
        _handle_missing_key(err)
        return
    except Exception as exc:
        console.print(f"[red]Gemini error:[/red] {exc}")
        return

    console.print(table)


def flow_impulse_reality_check(state: WalletState) -> WalletState:
    console.rule("[bold cyan]3. Live Impulse Reality Check")
    desc = Prompt.ask("Purchase description", default="Snitch sneakers")
    rupees = IntPrompt.ask("Amount in ₹", default=2400)
    env_str = Prompt.ask(
        "Target envelope",
        choices=[e.value for e in EnvelopeName],
        default=EnvelopeName.LIFESTYLE.value,
    )
    days_left = IntPrompt.ask("Days remaining in month", default=13)
    target_env = EnvelopeName(env_str)

    as_of = date.today()
    temp_state = state.model_copy(
        update={"month_end_date": as_of + timedelta(days=max(0, days_left - 1))}
    )
    safe_summary = calculate_safe_to_spend(temp_state, as_of_date=as_of)

    next_state, spend_res = spend_from_envelope(
        temp_state,
        amount_paisa=rupees * 100,
        target_envelope=target_env,
        description=desc,
    )

    math_table = Table(title="Deterministic Engine Check", show_header=True, header_style="bold yellow")
    math_table.add_column("Metric")
    math_table.add_column("Value", justify="right")
    math_table.add_row("Status", spend_res.status.value)
    math_table.add_row("Attempted Spend", format_inr(spend_res.amount_paisa))
    math_table.add_row("Shortfall (Beyond Envelope + Buffer/Lifestyle)", format_inr(spend_res.shortfall_paisa))
    math_table.add_row("Daily Safe-to-Spend", f"{format_inr(safe_summary.daily_safe_to_spend_paisa)}/day")
    math_table.add_row("Days Remaining", str(safe_summary.days_remaining))
    console.print(math_table)

    try:
        with console.status("Generating Reality Check with Gemini..."):
            rc = generate_reality_check(desc, spend_res, safe_summary)
        options_text = "\n".join(
            f"  {i + 1}. [bold]{opt.title}[/bold]: {opt.action_hint}"
            for i, opt in enumerate(rc.options)
        )
        console.print(
            Panel(
                f"{rc.message}\n\n[bold]Options:[/bold]\n{options_text}",
                title="PocketPilot Reality Check",
                border_style="yellow",
            )
        )
    except MissingGeminiAPIKeyError as err:
        _handle_missing_key(err)
    except Exception as exc:
        console.print(f"[red]Gemini error:[/red] {exc}")

    if spend_res.status == SpendStatus.REQUIRES_REALITY_CHECK:
        if Confirm.ask("Override Reality Check and pull shortfall from GOAL_POCKET?", default=False):
            next_state, override_res = spend_from_envelope(
                temp_state,
                amount_paisa=rupees * 100,
                target_envelope=target_env,
                description=f"{desc} (Reality Check Override)",
                allow_reality_check_override=True,
            )
            console.print(f"[yellow]{override_res.reason}[/yellow]")
            return next_state
        return state

    return next_state


def flow_action_log_and_revert(state: WalletState) -> WalletState:
    console.rule("[bold cyan]4. AI Action Log & 1-Tap Revert")
    if not state.action_log:
        console.print("[dim]No actions logged yet.[/dim]")
        return state

    table = Table(show_header=True, header_style="bold green")
    table.add_column("Action ID")
    table.add_column("Type")
    table.add_column("Trust")
    table.add_column("Rev?")
    table.add_column("Reverted?")
    table.add_column("Description")

    for entry in state.action_log:
        table.add_row(
            entry.action_id,
            entry.action_type.value,
            entry.trust_mode.value,
            "Yes" if entry.reversible else "No",
            "[red]Yes[/red]" if entry.reverted else "No",
            entry.description,
        )
    console.print(table)

    action_id = Prompt.ask("Enter action_id to 1-tap revert (or press Enter to skip)", default="")
    if not action_id.strip():
        return state

    try:
        updated, revert_entry = revert_action(state, action_id.strip())
        console.print(f"[green]Reverted:[/green] {revert_entry.description}")
        return updated
    except WalletEngineError as exc:
        console.print(f"[red]Cannot revert:[/red] {exc}")
        return state


def flow_trust_and_emandate(state: WalletState) -> WalletState:
    console.rule("[bold cyan]5. Trust Dial & RBI E-Mandate Simulator")
    new_trust = Prompt.ask(
        "Set Trust Dial",
        choices=[t.value for t in TrustMode],
        default=state.trust_mode.value,
    )
    updated = state.model_copy(update={"trust_mode": TrustMode(new_trust)})
    console.print(f"Trust Dial set to [cyan]{updated.trust_mode.value}[/cyan].")

    if not Confirm.ask("Simulate a Bank-to-Wallet UPI Autopay e-mandate top-up?", default=True):
        return updated

    rupees = IntPrompt.ask("Top-up amount in ₹ (max ₹15,000/tx)", default=2000)
    target_str = Prompt.ask(
        "Target envelope",
        choices=[e.value for e in EnvelopeName],
        default=EnvelopeName.FOOD.value,
    )
    pin_ok = Confirm.ask("One-time PIN verified?", default=True)
    now = datetime.now(timezone.utc)

    try:
        updated, mandate = schedule_emandate_topup(
            updated,
            amount_paisa=rupees * 100,
            target_envelope=EnvelopeName(target_str),
            one_time_pin_verified=pin_ok,
            now=now,
        )
        console.print(
            f"[green]Scheduled {mandate.mandate_id}[/green] | Status: {mandate.status.value} | "
            f"24h pre-debit notice sent; executable at {mandate.scheduled_debit_at.isoformat()}"
        )
    except WalletEngineError as exc:
        console.print(f"[red]RBI E-mandate blocked:[/red] {exc}")
        return updated

    # Show 24h pre-debit notice enforcement
    try:
        execute_emandate_topup(updated, mandate.mandate_id, now=now + timedelta(hours=1))
    except WalletEngineError as exc:
        console.print(f"[yellow]Early execution (+1h) blocked as required by RBI 2026:[/yellow] {exc}")

    if Confirm.ask("Fast-forward +24 hours and execute e-mandate now?", default=True):
        try:
            updated, done = execute_emandate_topup(
                updated, mandate.mandate_id, now=now + timedelta(hours=24)
            )
            console.print(
                f"[green]Executed {done.mandate_id} ({done.status.value})![/green] "
                f"Wallet balance is now {format_inr(updated.wallet_balance_paisa)}."
            )
        except WalletEngineError as exc:
            console.print(f"[red]Execution failed:[/red] {exc}")

    return updated


def main() -> None:
    state = build_default_student_wallet()
    console.print("[bold bright_blue]Welcome to Paytm PocketPilot CLI[/bold bright_blue]")
    render_wallet_summary(state)

    while True:
        console.print(
            "\n[bold]Menu:[/bold] "
            "[1] Onboarding (Hinglish)  "
            "[2] Categorize Sample Feed  "
            "[3] Impulse Reality Check  "
            "[4] Action Log & Revert  "
            "[5] Trust Dial & E-Mandate  "
            "[6] Show Wallet  "
            "[0] Exit"
        )
        choice = Prompt.ask("Choose an option", choices=["0", "1", "2", "3", "4", "5", "6"], default="0")

        if choice == "0":
            console.print("Goodbye!")
            break
        elif choice == "1":
            state = flow_onboarding(state)
        elif choice == "2":
            flow_categorize_sample_feed()
        elif choice == "3":
            state = flow_impulse_reality_check(state)
        elif choice == "4":
            state = flow_action_log_and_revert(state)
        elif choice == "5":
            state = flow_trust_and_emandate(state)
        elif choice == "6":
            render_wallet_summary(state)


if __name__ == "__main__":
    main()

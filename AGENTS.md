# Paytm PocketPilot — Project Context & Rules

## What This Project Is
An AI-managed smart wallet companion built for the Paytm Build for India AI Hackathon (Gurugram, Dec 2026).
- **Target user:** Indian college students and early-career young adults living on fixed monthly allowances (₹10k–₹30k/month).
- **Core idea:** Keep rent and fixed bills locked in the primary bank account ("Bank Vault"), while the Paytm Wallet acts as an isolated, AI-managed spending firewall split into software **Virtual Envelopes** (Food, Commute, Essentials, Lifestyle, Goal Pocket).
- **Core AI test:** Without AI, free-form Hinglish onboarding parsing, contextual merchant disambiguation (e.g., 11 PM kirana snacks vs. groceries), and live impulse trade-off explanations stop working.

## Architecture: "Brain + Calculator" Pattern
- **LLM (Gemini via `google-genai` SDK):** Handles ONLY messy natural-language parsing, contextual categorization, and empathetic trade-off explanations using strict Pydantic JSON schemas.
- **Deterministic Python (`backend/engine/wallet_engine.py`):** Handles ALL arithmetic, RBI caps, daily safe-to-spend math, and overflow routing. Never let the LLM invent or calculate numbers.

## Regulatory Constraints (India, 2026)
- **Single real wallet balance:** Virtual Envelopes are a software ledger layer over ONE Full-KYC PPI wallet (max ₹2,00,000; Min-KYC max ₹10,000).
- **Goal Overflow:** Goals exceeding the wallet KYC cap or longer-term savings route to `BANK_VAULT_OVERFLOW`.
- **Auto-top-ups:** Bank-to-wallet reloads follow the RBI Digital Payments – E-mandate Framework, 2026 (variable UPI Autopay up to ₹15,000/tx, one-time PIN, 24-hour pre-debit notice). Internal envelope shifts are instant.
- **Trust Dial:** `ADVISE` → `COPILOT` → `AUTOPILOT`, with every AI action logged and reversible via 1-tap revert.

## Repo Layout & Coding Rules
- `backend/` — Python 3.11+, Pydantic v2, `google-genai`, `rich` (CLI tester first), then FastAPI for the iOS client.
- `ios/` — SwiftUI app (built later, calling the FastAPI backend via `URLSession`).
- Never hardcode or commit API keys (use `.env` and `python-dotenv`).
- Work incrementally: one small, verified step at a time.

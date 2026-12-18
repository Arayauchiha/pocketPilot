# Paytm PocketPilot — Backend

Deterministic Python wallet ledger + Gemini structured AI copilot (`google-genai`) + interactive `rich` CLI + FastAPI server for the SwiftUI iOS client.

## Setup

1. Create and activate a virtual environment, then install dependencies:
   ```bash
   cd backend
   python3 -m venv .venv
   source .venv/bin/activate
   pip install -r requirements.txt
   ```

2. Configure your Gemini API key:
   ```bash
   cp .env.example .env
   # Edit .env and set GEMINI_API_KEY=<your_actual_key>
   ```

## Run the FastAPI Server (for SwiftUI iOS)

From the repository root:
```bash
backend/.venv/bin/uvicorn backend.api.main:app --reload --host 0.0.0.0 --port 8000
```

Interactive Swagger docs will be available at `http://localhost:8000/docs`.

## Run the Interactive CLI

From inside `backend/` (with `.venv` activated):
```bash
python cli.py
```

Or from the repository root:
```bash
backend/.venv/bin/python -m backend.cli
```

## Run Unit Tests (Offline)

From the repository root:
```bash
backend/.venv/bin/python -m pytest backend/tests -v
```

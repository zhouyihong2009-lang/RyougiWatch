$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
if (-not (Test-Path ".env")) {
    throw "Missing Server/.env; copy config.example.env and configure it first."
}
python server.py

$ErrorActionPreference = 'Stop'
Push-Location -LiteralPath $PSScriptRoot
try {
    python -B server.py @args
    exit $LASTEXITCODE
} finally {
    Pop-Location
}

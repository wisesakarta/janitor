[CmdletBinding()]
param(
    [string]$TestPath = (Join-Path $PSScriptRoot "..\tests")
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Get-Module -ListAvailable -Name Pester)) {
    throw "[JNR407] Pester module is required but not installed."
}

Import-Module Pester -ErrorAction Stop

if (-not (Test-Path -LiteralPath $TestPath -PathType Container)) {
    throw "[JNR404] Test directory not found: $TestPath"
}

$result = Invoke-Pester -Script $TestPath -PassThru

if ($result.FailedCount -gt 0) {
    throw ("[JNR408] Test failures detected: {0}" -f $result.FailedCount)
}

$result

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$workspaceRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$modulePath = Join-Path $workspaceRoot "scripts\janitor-common.psm1"
$configPath = Join-Path $workspaceRoot "configs\janitor-targets.json"

Import-Module $modulePath -Force -DisableNameChecking

Describe "janitor-common module" {
    It "resolves valid drive ids" {
        Resolve-JanitorDriveId -Drive "c:" | Should Be "C:"
        Resolve-JanitorDriveId -Drive "D:" | Should Be "D:"
    }

    It "throws coded error for invalid drive ids" {
        try {
            Resolve-JanitorDriveId -Drive "invalid"
            throw "expected exception was not raised"
        }
        catch {
            $_.Exception.Message | Should Match "JNR101"
        }
    }

    It "resolves allowed cleanup roots for cleanup drive" {
        $config = Get-JanitorConfig -ConfigPath $configPath
        $roots = Resolve-JanitorAllowedCleanupRoots -Config $config -CleanupDrive "C:"
        @($roots).Count | Should BeGreaterThan 0
        ($roots -contains 'C:\$Recycle.Bin') | Should Be $true
    }

    It "blocks delete attempts under blocked roots" {
        try {
            Assert-JanitorDeleteSafety -TargetPath "C:\Windows\Temp" -BlockedRoots @("C:\Windows") -AllowedRoots @("C:\Users\farha\AppData\Local")
            throw "expected exception was not raised"
        }
        catch {
            $_.Exception.Message | Should Match "JNR201"
        }
    }

    It "blocks delete attempts outside allowlist" {
        try {
            Assert-JanitorDeleteSafety -TargetPath "C:\temp" -BlockedRoots @("C:\Windows") -AllowedRoots @("C:\Users\farha\AppData\Local")
            throw "expected exception was not raised"
        }
        catch {
            $_.Exception.Message | Should Match "JNR203"
        }
    }
}

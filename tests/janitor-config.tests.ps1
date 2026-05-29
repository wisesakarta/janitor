Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$workspaceRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$modulePath = Join-Path $workspaceRoot "scripts\janitor-common.psm1"
$configPath = Join-Path $workspaceRoot "configs\janitor-targets.json"

Import-Module $modulePath -Force -DisableNameChecking

Describe "janitor config profile" {
    It "contains required cleanup safety policy" {
        $config = Get-JanitorConfig -ConfigPath $configPath
        @($config.blocked_roots).Count | Should BeGreaterThan 0
        @($config.allowed_cleanup_roots).Count | Should BeGreaterThan 0
    }

    It "resolves adaptive settings with defaults" {
        $config = Get-JanitorConfig -ConfigPath $configPath
        $profile = Resolve-JanitorAuditProfile -Config $config

        $profile.adaptive_sample_files | Should BeGreaterThan 0
        $profile.adaptive_target_seconds_per_drive | Should BeGreaterThan 0
        $profile.adaptive_min_files_per_drive | Should BeGreaterThan 0
        $profile.adaptive_sample_max_seconds | Should BeGreaterThan 0
        $profile.adaptive_fallback_files_per_drive | Should BeGreaterThan 0
        $profile.adaptive_min_files_per_second | Should BeGreaterThan 0
    }
}

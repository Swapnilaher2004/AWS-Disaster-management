
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$TerraformRoot = Join-Path $ProjectRoot "terraform"

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host " SHOP EASE - FINAL TERRAFORM VALIDATION"
Write-Host "========================================`n" -ForegroundColor Cyan

function Invoke-Check {
    param (
        [string]$Name,
        [scriptblock]$Command
    )

    Write-Host "`n--- $Name ---" -ForegroundColor Yellow

    & $Command

    if ($LASTEXITCODE -ne 0) {
        throw "$Name failed. Fix the errors before continuing."
    }

    Write-Host "PASSED: $Name" -ForegroundColor Green
}

# 1. Verify AWS identity
Invoke-Check "AWS account identity" {
    aws sts get-caller-identity --output table
}

# 2. Check Hyderabad region availability
Invoke-Check "Hyderabad region opt-in status" {
    $status = aws ec2 describe-regions `
        --all-regions `
        --region ap-south-1 `
        --query "Regions[?RegionName=='ap-south-2'].OptInStatus | [0]" `
        --output text

    Write-Host "ap-south-2 status: $status"

    if ($status -ne "opted-in" -and $status -ne "opt-in-not-required") {
        throw "Hyderabad region is not ready. Current status: $status"
    }
}

# 3. Terraform formatting
Push-Location $TerraformRoot

try {
    Invoke-Check "Terraform formatting" {
        terraform fmt -check -recursive
    }
}
finally {
    Pop-Location
}

# 4. Validate each Terraform configuration
$Environments = @(
    "bootstrap",
    "environments/primary",
    "environments/dr"
)

foreach ($Environment in $Environments) {

    $EnvironmentPath = Join-Path $TerraformRoot $Environment

    if (!(Test-Path $EnvironmentPath)) {
        throw "Terraform directory not found: $EnvironmentPath"
    }

    Push-Location $EnvironmentPath

    try {
        Invoke-Check "Terraform initialization: $Environment" {
            terraform init -backend=false -input=false
        }

        Invoke-Check "Terraform validation: $Environment" {
            terraform validate
        }
    }
    finally {
        Pop-Location
    }
}

Write-Host "`n========================================" -ForegroundColor Green
Write-Host " ALL TERRAFORM VALIDATION CHECKS PASSED"
Write-Host "========================================`n" -ForegroundColor Green

Write-Host "No AWS infrastructure was created by this script."

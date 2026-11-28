param(
    [string]$BaseUrl = "http://localhost:8000",
    [string]$Endpoint = "/work",
    [string]$Method = "POST",
    [string]$Payload = '{"delay_ms":20}',
    [string]$ServiceName = "mock",
    [int]$NormalRate = 5,
    [int]$SpikeRate = 15,
    [int]$RecoveryRate = 5,
    [int]$NormalSeconds = 15,
    [int]$SpikeSeconds = 15,
    [int]$RecoverySeconds = 20,
    [int]$P95LimitMs = 1000,
    [int]$PreAllocatedVUs = 20,
    [int]$MaxVUs = 100
)

$ErrorActionPreference = "Stop"
$loadTestDir = $PSScriptRoot
$resultDir = Join-Path $loadTestDir "results"
New-Item -ItemType Directory -Path $resultDir -Force | Out-Null

# 실행 조건과 시각을 파일명에 포함해 이전 실험 결과가 덮어써지지 않게 한다.
$safeServiceName = $ServiceName -replace '[^a-zA-Z0-9._-]', '-'
$runTimestamp = Get-Date -Format "yyyyMMdd-HHmmssfff"
$resultFileName = "$safeServiceName-n$NormalRate-s$SpikeRate-r$RecoveryRate-$runTimestamp.json"
$resultFile = "results/$resultFileName"
$payloadBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Payload))

if ($PreAllocatedVUs -lt 1) {
    throw "PreAllocatedVUs는 1 이상이어야 합니다."
}

if ($MaxVUs -lt $PreAllocatedVUs) {
    throw "MaxVUs는 PreAllocatedVUs 이상이어야 합니다."
}

Write-Host "k6 결과 저장 파일: monitoring/k6/$resultFile"

$environment = @(
    "BASE_URL=$BaseUrl",
    "ENDPOINT=$Endpoint",
    "METHOD=$Method",
    "PAYLOAD_BASE64=$payloadBase64",
    "SERVICE_NAME=$ServiceName",
    "NORMAL_RATE=$NormalRate",
    "SPIKE_RATE=$SpikeRate",
    "RECOVERY_RATE=$RecoveryRate",
    "NORMAL_SECONDS=$NormalSeconds",
    "SPIKE_SECONDS=$SpikeSeconds",
    "RECOVERY_SECONDS=$RecoverySeconds",
    "P95_LIMIT_MS=$P95LimitMs",
    "PRE_ALLOCATED_VUS=$PreAllocatedVUs",
    "MAX_VUS=$MaxVUs",
    "RESULT_FILE=$resultFile"
)

if (Get-Command k6 -ErrorAction SilentlyContinue) {
    Push-Location $loadTestDir
    try {
        $arguments = @("run")
        foreach ($item in $environment) {
            $arguments += @("-e", $item)
        }
        $arguments += "scenario.js"
        & k6 @arguments
    }
    finally {
        Pop-Location
    }
    exit $LASTEXITCODE
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "k6와 Docker를 찾지 못했습니다. 둘 중 하나를 설치해 주세요."
}

docker info *> $null
if ($LASTEXITCODE -ne 0) {
    throw "Docker Desktop이 실행 중이 아닙니다. Docker Desktop을 시작한 뒤 다시 실행해 주세요."
}

$dockerEnvironment = @()
foreach ($item in $environment) {
    if ($item.StartsWith("BASE_URL=")) {
        $value = $item.Substring("BASE_URL=".Length)
        $value = $value.Replace("localhost", "host.docker.internal").Replace("127.0.0.1", "host.docker.internal")
        $dockerEnvironment += "BASE_URL=$value"
    }
    else {
        $dockerEnvironment += $item
    }
}

$dockerArguments = @("run", "--rm", "-v", "${loadTestDir}:/scripts", "-w", "/scripts", "grafana/k6:2.4.0", "run")
foreach ($item in $dockerEnvironment) {
    $dockerArguments += @("-e", $item)
}
$dockerArguments += "scenario.js"

docker @dockerArguments
exit $LASTEXITCODE


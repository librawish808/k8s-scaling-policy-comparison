param(
    [string]$BaseUrl = "http://localhost:8000",
    [string]$Endpoint = "/work",
    [string]$Method = "POST",
    [string]$Payload = '{"delay_ms":20}',
    [string]$ServiceName = "mock",
    [int]$P95LimitMs = 1000
)

$ErrorActionPreference = "Stop"
$loadTestDir = $PSScriptRoot
$payloadBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Payload))

if (Get-Command k6 -ErrorAction SilentlyContinue) {
    Push-Location $loadTestDir
    try {
        & k6 run `
            -e "BASE_URL=$BaseUrl" `
            -e "ENDPOINT=$Endpoint" `
            -e "METHOD=$Method" `
            -e "PAYLOAD_BASE64=$payloadBase64" `
            -e "SERVICE_NAME=$ServiceName" `
            -e "P95_LIMIT_MS=$P95LimitMs" `
            smoke.js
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

$dockerBaseUrl = $BaseUrl.Replace("localhost", "host.docker.internal").Replace("127.0.0.1", "host.docker.internal")
docker run --rm `
    -v "${loadTestDir}:/scripts" `
    -w /scripts `
    grafana/k6:2.4.0 run `
    -e "BASE_URL=$dockerBaseUrl" `
    -e "ENDPOINT=$Endpoint" `
    -e "METHOD=$Method" `
    -e "PAYLOAD_BASE64=$payloadBase64" `
    -e "SERVICE_NAME=$ServiceName" `
    -e "P95_LIMIT_MS=$P95LimitMs" `
    smoke.js

exit $LASTEXITCODE


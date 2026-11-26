param(
    [Parameter(Mandatory = $true)]
    [string]$GrafanaUrl,

    [string]$UserName = "admin"
)

$ErrorActionPreference = "Stop"
$baseUrl = $GrafanaUrl.TrimEnd("/")
$securePassword = Read-Host "Grafana 사용자 '$UserName'의 비밀번호" -AsSecureString
$plainPassword = [Net.NetworkCredential]::new("", $securePassword).Password
$basicToken = [Convert]::ToBase64String(
    [Text.Encoding]::UTF8.GetBytes("${UserName}:$plainPassword")
)
$headers = @{ Authorization = "Basic $basicToken" }

try {
    $health = Invoke-RestMethod -Uri "$baseUrl/api/health" -Headers $headers -TimeoutSec 15
    Write-Host "Grafana 연결 확인: $($health.database)"

    # Windows PowerShell 5.1 keeps a JSON array returned by
    # Invoke-RestMethod as one pipeline object. A foreach statement reliably
    # enumerates each datasource before filtering it by type.
    $datasourceResponse = Invoke-RestMethod `
        -Uri "$baseUrl/api/datasources" `
        -Headers $headers `
        -TimeoutSec 15
    $prometheusSources = @(
        foreach ($source in $datasourceResponse) {
            if ($source.type -eq "prometheus") {
                $source
            }
        }
    )

    if ($prometheusSources.Count -eq 0) {
        throw "Prometheus 데이터 소스를 찾지 못했습니다. Grafana에서 데이터 소스를 먼저 구성해 주세요."
    }

    if ($prometheusSources.Count -gt 1) {
        $sourceList = ($prometheusSources | ForEach-Object { "$($_.name) (uid=$($_.uid))" }) -join ", "
        throw "Prometheus 데이터 소스가 여러 개입니다: $sourceList"
    }

    $prometheusUid = $prometheusSources[0].uid
    Write-Host "Prometheus 데이터 소스: $($prometheusSources[0].name) (uid=$prometheusUid)"

    $dashboardFiles = @(
        Join-Path $PSScriptRoot "dashboards/load-test-dashboard.json"
        Join-Path $PSScriptRoot "dashboards/service-c-db-dashboard.json"
        Join-Path $PSScriptRoot "dashboards/node-resource-dashboard.json"
    )

    foreach ($dashboardFile in $dashboardFiles) {
        if (-not (Test-Path -LiteralPath $dashboardFile)) {
            throw "대시보드 파일을 찾지 못했습니다: $dashboardFile"
        }

        # Windows PowerShell 5.1 defaults to the system code page, so an
        # explicit UTF-8 read is required to preserve Korean panel titles.
        $dashboardJson = Get-Content -Raw -Encoding UTF8 -LiteralPath $dashboardFile
        $escapedUid = $prometheusUid.Replace("\", "\\").Replace('"', '\"')
        $dashboardJson = $dashboardJson -replace '"uid"\s*:\s*"prometheus"', "`"uid`": `"$escapedUid`""
        $dashboard = $dashboardJson | ConvertFrom-Json
        $dashboard.id = $null

        $requestBody = @{
            dashboard = $dashboard
            overwrite = $true
            message = "Import monitoring dashboard"
        } | ConvertTo-Json -Depth 100
        $requestBodyBytes = [Text.Encoding]::UTF8.GetBytes($requestBody)

        $response = Invoke-RestMethod `
            -Uri "$baseUrl/api/dashboards/db" `
            -Method Post `
            -Headers $headers `
            -ContentType "application/json; charset=utf-8" `
            -Body $requestBodyBytes `
            -TimeoutSec 30

        Write-Host "가져오기 완료: $($dashboard.title) -> $baseUrl$($response.url)"
    }

    $prometheusQuery = [Uri]::EscapeDataString("up")
    $encodedPrometheusUid = [Uri]::EscapeDataString([string]$prometheusUid)
    $queryResult = Invoke-RestMethod `
        -Uri "$baseUrl/api/datasources/proxy/uid/$encodedPrometheusUid/api/v1/query?query=$prometheusQuery" `
        -Headers $headers `
        -TimeoutSec 15

    if ($queryResult.status -eq "success") {
        $seriesCount = @($queryResult.data.result).Count
        Write-Host "Prometheus 조회 확인: up 시계열 $seriesCount개"
    }
}
finally {
    $securePassword = $null
    $plainPassword = $null
    $basicToken = $null
    $headers = $null
    $requestBodyBytes = $null
}

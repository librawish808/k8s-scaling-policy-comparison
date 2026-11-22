param(
    [Parameter(Mandatory = $true)]
    [string]$GrafanaUrl,

    [string]$UserName = "admin",

    [string]$OutputDirectory
)

$ErrorActionPreference = "Stop"
$baseUrl = $GrafanaUrl.TrimEnd("/")

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $OutputDirectory = Join-Path $PSScriptRoot "backups/$timestamp"
}

$backupDirectory = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null

$securePassword = Read-Host "Grafana 사용자 '$UserName'의 비밀번호" -AsSecureString
$plainPassword = [Net.NetworkCredential]::new("", $securePassword).Password
$basicToken = [Convert]::ToBase64String(
    [Text.Encoding]::UTF8.GetBytes("${UserName}:$plainPassword")
)
$headers = @{ Authorization = "Basic $basicToken" }

function Invoke-GrafanaJson {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri,

        [Parameter(Mandatory = $true)]
        [hashtable]$RequestHeaders,

        [int]$TimeoutSec = 30
    )

    $requestParameters = @{
        Uri = $Uri
        Headers = $RequestHeaders
        TimeoutSec = $TimeoutSec
    }

    if ($PSVersionTable.PSVersion.Major -lt 6) {
        $requestParameters.UseBasicParsing = $true
    }

    $webResponse = Invoke-WebRequest @requestParameters

    # Grafana 응답에 charset이 생략되면 Windows PowerShell 5.1이 UTF-8
    # 한글을 ANSI로 해석할 수 있다. 원본 바이트를 UTF-8로 직접 읽는다.
    if ($null -ne $webResponse.RawContentStream) {
        $stream = $webResponse.RawContentStream
        $stream.Position = 0
        $reader = [IO.StreamReader]::new(
            $stream,
            [Text.Encoding]::UTF8,
            $true,
            1024,
            $true
        )
        try {
            $jsonText = $reader.ReadToEnd()
        }
        finally {
            $reader.Dispose()
        }
    }
    else {
        $jsonText = [string]$webResponse.Content
    }

    return $jsonText | ConvertFrom-Json
}

try {
    $health = Invoke-GrafanaJson `
        -Uri "$baseUrl/api/health" `
        -RequestHeaders $headers `
        -TimeoutSec 15
    Write-Host "Grafana 연결 확인: $($health.database)"

    $searchResponse = Invoke-GrafanaJson `
        -Uri "$baseUrl/api/search?type=dash-db&limit=5000" `
        -RequestHeaders $headers `
        -TimeoutSec 30
    $dashboards = @($searchResponse)

    if ($dashboards.Count -eq 0) {
        throw "백업할 Grafana 대시보드를 찾지 못했습니다."
    }

    $manifest = @()

    foreach ($item in $dashboards) {
        $uid = [string]$item.uid
        if ([string]::IsNullOrWhiteSpace($uid)) {
            Write-Warning "UID가 없는 대시보드를 건너뜁니다: $($item.title)"
            continue
        }

        $encodedUid = [Uri]::EscapeDataString($uid)
        $response = Invoke-GrafanaJson `
            -Uri "$baseUrl/api/dashboards/uid/$encodedUid" `
            -RequestHeaders $headers `
            -TimeoutSec 30

        # API 응답의 meta는 서버 내부 ID와 URL을 포함하므로, 다시 Import할
        # 수 있는 dashboard 객체만 저장한다.
        $dashboard = $response.dashboard
        $safeUid = $uid -replace '[^a-zA-Z0-9._-]', '-'
        $fileName = "$safeUid.json"
        $filePath = Join-Path $backupDirectory $fileName
        $dashboardJson = $dashboard | ConvertTo-Json -Depth 100
        [IO.File]::WriteAllText($filePath, $dashboardJson, [Text.UTF8Encoding]::new($false))

        $manifest += [pscustomobject]@{
            uid = $uid
            title = [string]$dashboard.title
            folder = [string]$item.folderTitle
            file = $fileName
            version = $dashboard.version
        }

        Write-Host "백업 완료: $($dashboard.title) (uid=$uid) -> $filePath"
    }

    $manifestPath = Join-Path $backupDirectory "manifest.json"
    $manifestJson = $manifest | ConvertTo-Json -Depth 10
    [IO.File]::WriteAllText($manifestPath, $manifestJson, [Text.UTF8Encoding]::new($false))

    Write-Host "대시보드 $($manifest.Count)개 백업 완료"
    Write-Host "백업 위치: $backupDirectory"
}
finally {
    $securePassword = $null
    $plainPassword = $null
    $basicToken = $null
    $headers = $null
}

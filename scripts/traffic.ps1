# scripts/traffic.ps1
param(
    [int]$Count = 0,
    [double]$Interval = 0.2,
    [int]$Port = 8888,
    [hashtable]$Headers = @{},
    [string]$LogFile = ""
)

$egNs = "envoy-gateway-system"
$svc = (kubectl get svc -n $egNs -l gateway.envoyproxy.io/owning-gateway-name=eg -o jsonpath='{.items[0].metadata.name}' 2>$null)
if (-not $svc) {
    Write-Error "Не найден сервис Envoy-прокси для Gateway 'eg' в namespace $egNs."
    exit 1
}

# Проверяем, запущен ли уже port-forward на порт $Port
$testConn = Test-NetConnection -ComputerName 127.0.0.1 -Port $Port -WarningAction SilentlyContinue
$pfProcess = $null
if (-not $testConn.TcpTestSucceeded) {
    Write-Host "Запускаю port-forward: 127.0.0.1:$Port -> $egNs/svc/$svc`:80" -ForegroundColor Cyan
    $pfProcess = Start-Process -FilePath "kubectl" -ArgumentList "port-forward -n $egNs svc/$svc $Port`:80" -PassThru -NoNewWindow
    Start-Sleep -Seconds 2
}

$url = "http://127.0.0.1:$Port/"
Write-Host "Генерация трафика на $url (интервал ${Interval}s)..." -ForegroundColor Green
Write-Host "-------------------------------------------------------------------"
if ($LogFile) {
    $logDir = Split-Path -Parent $LogFile
    if ($logDir -and -not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
    "=== TRAFFIC TEST ($url, Count=$Count) ===" | Out-File $LogFile -Encoding utf8
    (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") | Out-File $LogFile -Append -Encoding utf8
}

$i = 0
$stats = @{
    v1 = 0
    v2 = 0
    other = 0
    errors = 0
}
$podCounts = @{}

try {
    while ($true) {
        $timestamp = (Get-Date).ToString("HH:mm:ss")
        try {
            $resp = Invoke-WebRequest -Uri $url -Headers $Headers -UseBasicParsing -TimeoutSec 2
            $body = $resp.Content.Trim()
            if ($body -match "Version:\s*v1\.0\.0") {
                $stats.v1++
            } elseif ($body -match "Version:\s*v2\.0\.0") {
                $stats.v2++
            } else {
                $stats.other++
            }
            if ($body -match "Host:\s*([^,]+)") {
                $podName = $Matches[1].Trim()
                if (-not $podCounts.ContainsKey($podName)) { $podCounts[$podName] = 0 }
                $podCounts[$podName]++
            }
        } catch {
            $body = "<нет ответа: $($_.Exception.Message)>"
            $stats.errors++
        }

        $logLine = "$timestamp | $body"
        Write-Host $logLine
        if ($LogFile) { $logLine | Out-File $LogFile -Append -Encoding utf8 }
        $i++
        if ($Count -gt 0 -and $i -ge $Count) { break }
        Start-Sleep -Seconds $Interval
    }

    if ($Count -gt 0) {
        $total = $i
        $v1Pct = [math]::Round(($stats.v1 * 100.0) / $total, 2)
        $v2Pct = [math]::Round(($stats.v2 * 100.0) / $total, 2)
        $summaryLines = @(
            "-------------------------------------------------------------------",
            "ИТОГОВАЯ СТАТИСТИКА ($total запросов):",
            ("  v1.0.0: {0} ({1}%)" -f $stats.v1, $v1Pct),
            ("  v2.0.0: {0} ({1}%)" -f $stats.v2, $v2Pct)
        )
        if ($stats.other -gt 0 -or $stats.errors -gt 0) {
            $summaryLines += ("  Прочее: {0}, Ошибки: {1}" -f $stats.other, $stats.errors)
        }
        $summaryLines += "Распределение по подам:"
        foreach ($pod in ($podCounts.Keys | Sort-Object)) {
            $podPct = [math]::Round(($podCounts[$pod] * 100.0) / $total, 2)
            $summaryLines += ("  {0}: {1} ({2}%)" -f $pod, $podCounts[$pod], $podPct)
        }
        $summaryLines += "-------------------------------------------------------------------"

        foreach ($line in $summaryLines) {
            Write-Host $line
            if ($LogFile) { $line | Out-File $LogFile -Append -Encoding utf8 }
        }
    }
} finally {
    if ($pfProcess) {
        Write-Host "Останавливаю port-forward..." -ForegroundColor Yellow
        Stop-Process -Id $pfProcess.Id -Force -ErrorAction SilentlyContinue
    }
}

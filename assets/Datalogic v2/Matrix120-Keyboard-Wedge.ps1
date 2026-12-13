param(
    [string]$PortName = "COM3",
    [int]$BaudRate = 460800,
    [int]$RearmMilliseconds = 750,
    [switch]$NoEnter
)

$ErrorActionPreference = "Stop"
$logPath = Join-Path $PSScriptRoot "Matrix120-Keyboard-Wedge.log"

function Write-BridgeLog([string]$Message) {
    $line = "{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $Message
    Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
}

function Convert-ToSendKeysText([string]$Text) {
    $escaped = $Text
    foreach ($char in @('+', '^', '%', '~', '(', ')', '[', ']', '{', '}')) {
        $escaped = $escaped.Replace($char, "{$char}")
    }
    return $escaped
}

$serial = [System.IO.Ports.SerialPort]::new(
    $PortName, $BaudRate, [System.IO.Ports.Parity]::None, 8,
    [System.IO.Ports.StopBits]::One
)
$serial.Handshake = [System.IO.Ports.Handshake]::None
$serial.NewLine = "`r`n"
$serial.ReadTimeout = 500
$keyboard = New-Object -ComObject WScript.Shell
$latin1 = [System.Text.Encoding]::GetEncoding(28591)
$armed = $true
$lastValue = ""
$lastValidAt = [DateTime]::MinValue
$bridgeInstanceId = [guid]::NewGuid().ToString()

try {
    $waiting = $false
    while (-not $serial.IsOpen) {
        try { $serial.Open() }
        catch {
            if (-not $waiting) {
                Write-BridgeLog "WAITING: $PortName unavailable: $($_.Exception.Message)"
                $waiting = $true
            }
            Start-Sleep -Seconds 3
        }
    }
    Write-BridgeLog "STARTED: $PortName at $BaudRate baud; duplicate lock enabled. PID=$PID Instance=$bridgeInstanceId"

    while ($true) {
        try {
            $raw = $serial.ReadLine()
            $bytes = $latin1.GetBytes($raw)
            $now = [DateTime]::UtcNow

            if ($bytes -contains 0x18) {
                if (-not $armed -and ($now - $lastValidAt).TotalMilliseconds -ge $RearmMilliseconds) {
                    $armed = $true
                    Write-BridgeLog "READY: card removed; waiting for next card."
                }
                continue
            }

            $payloadBytes = @($bytes | Where-Object { $_ -ge 0x20 -and $_ -ne 0x7F })
            if ($payloadBytes.Count -eq 0) { continue }

            $value = $latin1.GetString([byte[]]$payloadBytes).Trim()
            if ([string]::IsNullOrWhiteSpace($value)) { continue }

            $gapMilliseconds = ($now - $lastValidAt).TotalMilliseconds
            if (-not $armed -and $gapMilliseconds -ge $RearmMilliseconds) {
                $armed = $true
                Write-BridgeLog "READY: silent gap detected; accepting next card."
            }
            $lastValidAt = $now
            if (-not $armed -and $value -eq $lastValue) {
                Write-BridgeLog "IGNORED DUPLICATE: $value"
                continue
            }

            $keys = Convert-ToSendKeysText $value
            if (-not $NoEnter) { $keys += "{ENTER}" }
            $keyboard.SendKeys($keys)
            Write-BridgeLog "READ: $value"
            $lastValue = $value
            $armed = $false
        }
        catch [System.TimeoutException] { continue }
    }
}
catch {
    $message = $_.Exception.Message
    Write-BridgeLog "ERROR: $message"
    Write-BridgeLog "Check that DL.CODE, browser windows, and the Matrix120 HTML are closed and that $PortName is correct."
    exit 1
}
finally {
    if ($serial.IsOpen) { $serial.Close() }
    $serial.Dispose()
}

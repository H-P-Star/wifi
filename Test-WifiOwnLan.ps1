#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param([string]$Gateway = '192.168.137.1', [string]$Phone = '192.168.137.38')

$ErrorActionPreference = 'Stop'
$nic = Get-NetIPAddress -AddressFamily IPv4 -IPAddress $Gateway -ErrorAction Stop
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Parse($Gateway), 0)
$rule = $null
try {
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $rule = New-NetFirewallRule -Name ('WifiOwn-Test-' + [guid]::NewGuid()) -DisplayName 'WifiOwn temporary LAN test' -Direction Inbound -Action Allow -Protocol TCP -LocalAddress $Gateway -LocalPort $port -InterfaceAlias $nic.InterfaceAlias -RemoteAddress $Phone -Profile Any
    Write-Host "On the phone open http://${Gateway}:$port/ within 60 seconds."
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt 60) {
        if (-not $listener.Pending()) {
            Start-Sleep -Milliseconds 100
            continue
        }
        $client = $listener.AcceptTcpClient()
        try {
            if ($client.Client.RemoteEndPoint.Address.ToString() -ne $Phone) { continue }
            Write-Host "TCP OK from $Phone"
            $stream = $client.GetStream()
            $stream.ReadTimeout = 3000
            $request = New-Object byte[] 4096
            if ($stream.Read($request, 0, $request.Length) -eq 0) { continue }
            $response = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`nContent-Length: 10`r`nConnection: close`r`n`r`nWifiOwn OK")
            $stream.Write($response, 0, $response.Length)
            return
        } catch [System.IO.IOException] {
            Write-Warning $_.Exception.Message
        } finally {
            $client.Dispose()
        }
    }
    Write-Host 'TIMEOUT'
} finally {
    $listener.Stop()
    if ($rule) { Remove-NetFirewallRule -Name $rule.Name }
}

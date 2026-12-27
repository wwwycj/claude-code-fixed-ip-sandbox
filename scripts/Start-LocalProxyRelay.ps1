# Loopback HTTP proxy relay that injects Proxy-Authorization from secrets/nm_auth.txt.
# Why: some HTTP upstreams abort unauthenticated CONNECT instead of returning a standard 407,
# so Chrome shows "Network error" and never prompts for credentials. This relay lets Chrome use
# http://127.0.0.1:<port> with ZERO proxy extensions and NO password in Chrome command-line args.
# Pure ASCII; compatible with Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Root,
    [int]$Port = 18081,
    [string]$BindIp = '127.0.0.1'
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }

$envPath = Join-Path $Root '.env'
$authPath = Join-Path $Root 'secrets\nm_auth.txt'
if (-not (Test-Path -LiteralPath $envPath)) { throw ".env not found at $envPath" }
if (-not (Test-Path -LiteralPath $authPath)) { throw "Auth file not found at $authPath" }

$upIp = ''
$upPort = 0
foreach ($line in [System.IO.File]::ReadAllLines($envPath, [System.Text.Encoding]::UTF8)) {
    if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
    $idx = $line.IndexOf('=')
    if ($idx -lt 1) { continue }
    $k = $line.Substring(0, $idx).Trim()
    $v = $line.Substring($idx + 1).Trim()
    if ($k -eq 'UPSTREAM_PROXY_IP') { $upIp = $v }
    if ($k -eq 'UPSTREAM_PROXY_PORT' -and $v) { $upPort = [int]$v }
}
if (-not $upIp) { throw 'UPSTREAM_PROXY_IP missing in .env' }
if ($upPort -le 0) { throw 'UPSTREAM_PROXY_PORT missing in .env' }

$authText = ([System.IO.File]::ReadAllText($authPath, [System.Text.Encoding]::UTF8)).Trim()
if ($authText -notmatch '^[^:]+:.+$') { throw 'secrets/nm_auth.txt must be a single line of username:password' }
$basicB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($authText))

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class LoopbackAuthRelay {
    public static void Run(string bindIp, int port, string upstreamIp, int upstreamPort, string basicB64) {
        TcpListener listener = new TcpListener(IPAddress.Parse(bindIp), port);
        listener.Start(100);
        string authHeader = "Proxy-Authorization: Basic " + basicB64 + "\r\n";
        while (true) {
            TcpClient client = listener.AcceptTcpClient();
            Thread t = new Thread(delegate() { Handle(client, upstreamIp, upstreamPort, authHeader); });
            t.IsBackground = true;
            t.Start();
        }
    }

    private static void Handle(TcpClient client, string upstreamIp, int upstreamPort, string authHeader) {
        TcpClient upstream = null;
        try {
            client.NoDelay = true;
            client.ReceiveTimeout = 30000;
            NetworkStream cs = client.GetStream();
            List<byte> hdr = new List<byte>();
            int state = 0;
            while (hdr.Count < 65536) {
                int b = cs.ReadByte();
                if (b < 0) return;
                hdr.Add((byte)b);
                if (b == '\r' && state == 0) state = 1;
                else if (b == '\n' && state == 1) state = 2;
                else if (b == '\r' && state == 2) state = 3;
                else if (b == '\n' && state == 3) { state = 4; break; }
                else state = 0;
            }
            string raw = Encoding.ASCII.GetString(hdr.ToArray());
            string[] lines = raw.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            StringBuilder sb = new StringBuilder();
            if (lines.Length > 0) sb.Append(lines[0]).Append("\r\n");
            for (int i = 1; i < lines.Length; i++) {
                string l = lines[i];
                if (l.Length == 0) continue;
                if (l.StartsWith("Proxy-Authorization:", StringComparison.OrdinalIgnoreCase)) continue;
                sb.Append(l).Append("\r\n");
            }
            sb.Append(authHeader);
            sb.Append("\r\n");
            byte[] outHdr = Encoding.ASCII.GetBytes(sb.ToString());

            upstream = new TcpClient();
            upstream.NoDelay = true;
            IAsyncResult ar = upstream.BeginConnect(upstreamIp, upstreamPort, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(20000)) { try { upstream.Close(); } catch {} return; }
            upstream.EndConnect(ar);
            NetworkStream us = upstream.GetStream();
            us.Write(outHdr, 0, outHdr.Length);

            NetworkStream cStream = cs, uStream = us;
            TcpClient uRef = upstream, cRef = client;
            Thread pumpUp = new Thread(delegate() { Pump(cStream, uStream, uRef, cRef); });
            pumpUp.IsBackground = true;
            pumpUp.Start();
            Pump(uStream, cStream, cRef, uRef);
        } catch {
            try { client.Close(); } catch {}
            try { if (upstream != null) upstream.Close(); } catch {}
        }
    }

    private static void Pump(NetworkStream from, NetworkStream to, TcpClient closeA, TcpClient closeB) {
        byte[] buf = new byte[32768];
        try {
            int n;
            while ((n = from.Read(buf, 0, buf.Length)) > 0) {
                to.Write(buf, 0, n);
            }
        } catch {} finally {
            try { closeB.Client.Shutdown(SocketShutdown.Send); } catch {}
        }
    }
}
"@

Write-Host "============================================================"
Write-Host " Local Auth Relay (loopback only, zero browser extensions)"
Write-Host "============================================================"
Write-Host "Listen   : http://${BindIp}:${Port} (NO password needed in Chrome)"
Write-Host "Upstream : http://${upIp}:${upPort} (auth injected from secrets\nm_auth.txt)"
Write-Host "Keep this window open while using the clean login browser."
[void][System.Net.IPAddress]::Parse($BindIp)
[LoopbackAuthRelay]::Run($BindIp, $Port, $upIp, $upPort, $basicB64)

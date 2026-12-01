#Requires -RunAsAdministrator
<#
  Points a hostname (default: mern.local) at the current WSL2 IP in the Windows hosts file,
  so the browser can reach the k3s Traefik ingress. The WSL IP can change after a reboot or
  `wsl --shutdown`; just run this again.

  Usage (elevated PowerShell):  .\infra\setup\update-hosts.ps1 [-HostName mern.local] [-Distro Ubuntu-24.04]
#>
param(
  [string]$HostName = "mern.local",
  [string]$Distro = "Ubuntu-24.04"
)
$ErrorActionPreference = "Stop"

# First address of `hostname -I` is eth0 (docker/cni bridges come after it).
$ip = ((wsl -d $Distro -- hostname -I) -split '\s+' | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' })[0]
if (-not $ip) { throw "could not read the WSL IP of $Distro (is it running?)" }

$hostsFile = Join-Path $env:SystemRoot "System32\drivers\etc\hosts"
$marker = "# managed by update-hosts.ps1"
$escaped = [regex]::Escape($HostName)
$kept = Get-Content $hostsFile | Where-Object { $_ -notmatch "\s$escaped(\s|$)" }
$kept + "$ip`t$HostName`t$marker" | Set-Content -Path $hostsFile -Encoding ascii
Write-Host "$HostName -> $ip   (open http://$HostName/)"

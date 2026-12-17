# Creates a self-signed certificate for the CPU and imports it for TLS and OPC UA.
# Run once per clone, after 'apax hwc setup-secure-communication'.
# You are asked for a passphrase; nothing secret is written to the repo.
# Needs the openssl that ships with Git for Windows.
param(
    [string]$Ip = "10.168.152.138",
    [string]$PlcName = "PLC_1",
    [int]$Days = 1825,
    [string]$Out = "certificate\plc.p12",
    [switch]$CertificateOnly     # create the .p12 but do not import it
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)

$openssl = @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\ucrt64\bin\openssl.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $openssl) { throw "openssl.exe not found. Install Git for Windows." }
if (Test-Path $Out) { throw "$Out already exists. Delete it first if you want a new certificate." }

$tmp = Join-Path $env:TEMP ("plc-cert-" + [guid]::NewGuid())
New-Item -ItemType Directory $tmp | Out-Null
try {
    # Key usages as in Siemens' example (simatic-ax/ae-opcuaconnection), plus the CPU address
    @"
[req]
prompt = no
distinguished_name = dn
x509_extensions = ext
[dn]
O = MCP rig
CN = $PlcName
[ext]
basicConstraints = CA:FALSE
keyUsage = critical, digitalSignature, nonRepudiation, keyCertSign, keyEncipherment, dataEncipherment
extendedKeyUsage = serverAuth, clientAuth
subjectAltName = IP:$Ip
"@ | Out-File -Encoding ascii "$tmp\cert.cnf"

    & $openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days $Days -config "$tmp\cert.cnf" -keyout "$tmp\key.pem" -out "$tmp\cert.pem"
    if ($LASTEXITCODE -ne 0) { throw "Creating the certificate failed." }

    New-Item -ItemType Directory -Force (Split-Path $Out -Parent) | Out-Null
    Write-Host "`nChoose a passphrase for the certificate (nothing is shown while you type):"
    & $openssl pkcs12 -export -in "$tmp\cert.pem" -inkey "$tmp\key.pem" -name $PlcName -out $Out
    if ($LASTEXITCODE -ne 0) { Remove-Item $Out -ErrorAction SilentlyContinue; throw "Creating $Out failed." }
}
finally {
    Remove-Item -Recurse -Force $tmp
}
if ($CertificateOnly) { return }

foreach ($purpose in "TLS", "OpcUaServer") {
    Write-Host "`nImporting for $purpose. Enter the same passphrase when asked."
    # Through cmd, because Windows PowerShell drops the empty argument that makes hwc prompt
    cmd /c "apax hwc import-certificate --input hwc --module-name $PlcName --purpose $purpose --certificate $Out --passphrase `"`""
    if ($LASTEXITCODE -ne 0) { throw "Import for $purpose failed." }
}
Write-Host "`nDone. Next: apax hw_compile"

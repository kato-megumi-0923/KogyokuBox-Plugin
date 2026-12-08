# -ReleaseURL also writes build/release.json (url + sha256) for the in-app installer.
param(
    [ValidateSet('amd64', 'arm64', '386')][string]$Architecture = 'amd64',
    [string]$ReleaseURL = ''
)

$ErrorActionPreference = 'Stop'
$savedGOOS = $env:GOOS
$savedGOARCH = $env:GOARCH
$savedCGO = $env:CGO_ENABLED
Push-Location -LiteralPath $PSScriptRoot
try {
    $env:GOOS = 'windows'
    $env:GOARCH = $Architecture
    $env:CGO_ENABLED = '0'
    $output = Join-Path $PSScriptRoot 'build'
    New-Item -ItemType Directory -Path $output -Force | Out-Null
    $manifest = Get-Content -Raw -LiteralPath 'manifest.json' | ConvertFrom-Json
    $exe = Join-Path $output $manifest.entry
    go build -trimpath -o $exe .
    if ($LASTEXITCODE -ne 0) { throw 'Plugin compilation failed' }
    $zip = Join-Path $output "KogyokuPetPlugin-$($manifest.version)-windows-$Architecture.zip"
    Compress-Archive -LiteralPath @($exe, (Join-Path $PSScriptRoot 'manifest.json')) -DestinationPath $zip -Force
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant()
    Write-Output "ZIP: $zip"
    Write-Output "SHA-256: $hash"
    if ($ReleaseURL) {
        $release = [ordered]@{ url = $ReleaseURL; sha256 = $hash } | ConvertTo-Json
        $releasePath = Join-Path $output 'release.json'
        [System.IO.File]::WriteAllText($releasePath, $release, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output "release.json: $releasePath"
    }
} finally {
    $env:GOOS = $savedGOOS
    $env:GOARCH = $savedGOARCH
    $env:CGO_ENABLED = $savedCGO
    Pop-Location
}

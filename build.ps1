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

    # Stage: manifest + exe + game-side runtime (host, xinput proxy, bootstrap, collector mod).
    $stage = Join-Path $output '.stage'
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Path $stage | Out-Null
    Copy-Item -LiteralPath $exe, (Join-Path $PSScriptRoot 'manifest.json') -Destination $stage
    $runtimeStage = Join-Path $stage 'runtime'
    New-Item -ItemType Directory -Path (Join-Path $runtimeStage 'runtime') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $runtimeStage 'mods\kogyoku.petbridge') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'runtime\AzurLuaHost.dll') -Destination $runtimeStage
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'runtime\xinput1_4.dll') -Destination $runtimeStage
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'runtime\runtime\bootstrap.lua') -Destination (Join-Path $runtimeStage 'runtime')
    $modStage = Join-Path $runtimeStage 'mods\kogyoku.petbridge'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'collector\mod.ini') -Destination $modStage
    foreach ($name in @('mod.lua', 'dispatch.lua', 'collector.lua', 'stages.lua')) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot "collector\$name") -Destination $modStage
    }
    # The host reads enabled.ini first and falls back to each mod.ini.
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText((Join-Path $runtimeStage 'enabled.ini'), "[mods]`r`nkogyoku.petbridge=1`r`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $runtimeStage 'loader.ini'), "[loader]`r`ngraphics_library=`r`n", $utf8)

    $zip = Join-Path $output "KogyokuPetPlugin-$($manifest.version)-windows-$Architecture.zip"
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -Force
    Remove-Item -LiteralPath $stage -Recurse -Force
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

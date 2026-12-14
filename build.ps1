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
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'runtime\AzurLuaHost.dll') -Destination $runtimeStage
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'runtime\xinput1_4.dll') -Destination $runtimeStage
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'runtime\runtime\bootstrap.lua') -Destination (Join-Path $runtimeStage 'runtime')
    # 源码统一在 mods\<id>\：整个目录拷进去，去掉只用于本地测试的文件。
    # enabled.ini 也由这里的目录列表生成，新增模组不用再改脚本。
    $enabledText = ""
    foreach ($dir in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'mods') -Directory) {
        $target = Join-Path $runtimeStage ('mods\' + $dir.Name)
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Copy-Item -Path (Join-Path $dir.FullName '*') -Destination $target -Force
        foreach ($dev in @('test.lua', 'contract.lua', 'LICENSE')) {
            $devPath = Join-Path $target $dev
            if (Test-Path -LiteralPath $devPath) { Remove-Item -LiteralPath $devPath -Force }
        }
        $defaultEnabled = '1'
        $modIni = Join-Path $target 'mod.ini'
        if ((Test-Path -LiteralPath $modIni) -and ((Get-Content -Raw -LiteralPath $modIni -Encoding UTF8) -match '(?m)^enabled\s*=\s*(false|0)\s*$')) {
            $defaultEnabled = '0'
        }
        $enabledText += $dir.Name + "=" + $defaultEnabled + [Environment]::NewLine
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $enabledText = "[mods]" + [Environment]::NewLine + $enabledText
    [System.IO.File]::WriteAllText((Join-Path $runtimeStage 'enabled.ini'), $enabledText, $utf8)
    [System.IO.File]::WriteAllText((Join-Path $runtimeStage 'loader.ini'), "[loader]`r`ngraphics_library=`r`n", $utf8)

    $zip = Join-Path $output "KogyokuPetPlugin-$($manifest.version)-windows-$Architecture.zip"
    # Compress-Archive on Windows writes backslash entry names, which the installer
    # rejects; build the archive explicitly with forward slashes and no directory entries.
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipStream = [System.IO.File]::Open($zip, [System.IO.FileMode]::CreateNew)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($zipStream, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            Get-ChildItem -LiteralPath $stage -Recurse -File | ForEach-Object {
                $relative = $_.FullName.Substring($stage.Length + 1).Replace('\', '/')
                [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $_.FullName, $relative, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
            }
        } finally { $archive.Dispose() }
    } finally { $zipStream.Dispose() }
    Remove-Item -LiteralPath $stage -Recurse -Force
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant()
    Write-Output "ZIP: $zip"
    Write-Output "SHA-256: $hash"
    if ($ReleaseURL) {
        $release = [ordered]@{
            version = $manifest.version
            url     = $ReleaseURL
            sha256  = $hash
        } | ConvertTo-Json
        $releasePath = Join-Path $output 'release.json'
        [System.IO.File]::WriteAllText($releasePath, $release, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output "release.json: $releasePath"

        # Release 正文：当前版本展开、历史版本收进折叠块（与小玉工具箱格式一致）。
        # 顶部版本日期跟随本次构建日；CHANGELOG 源文件不变、始终完整。
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $nl = [Environment]::NewLine
        $modList = ($manifest.mods | ForEach-Object { '`' + $_ + '`' }) -join '、'
        $intro = "插件版本 ``$($manifest.version)``（包哈希 ``$($hash.Substring(0,8))``），包含 $modList。$nl$nl"
        $notes = ''
        if (Test-Path -LiteralPath 'CHANGELOG.md') {
            $history = Get-Content -LiteralPath 'CHANGELOG.md' -Raw -Encoding UTF8
            $buildDate = Get-Date -Format 'yyyyMMdd'
            $dateMatch = [regex]::Match($history, '(?m)^(## \d+\.\d+\.\d+(?:\.[1-9]\d*)? · )\d{8}')
            if ($dateMatch.Success) {
                $history = $history.Substring(0, $dateMatch.Index) +
                    $dateMatch.Groups[1].Value + $buildDate +
                    $history.Substring($dateMatch.Index + $dateMatch.Length)
            }
            # 第二个版本标题及之后收进 <details>（兼容历史四段条目如 0.1.1.1），默认只展开当前版本。
            $versionHeads = [regex]::Matches($history, '(?m)^## \d+\.\d+\.\d+(?:\.[1-9]\d*)? · \d{8}')
            if ($versionHeads.Count -gt 1) {
                $foldAt = $versionHeads[1].Index
                $head = $history.Substring(0, $foldAt).TrimEnd()
                $tail = $history.Substring($foldAt).TrimEnd()
                $history = $head + $nl + $nl +
                    '<details>' + $nl +
                    '<summary>展开查看历史版本更新日志</summary>' + $nl + $nl +
                    $tail + $nl + $nl +
                    '</details>'
            }
            $notes = $history.TrimEnd()
        }
        $fixed = "### 说明$nl$nl" +
            "- 小玉通过 ``release.json`` 的 ``version`` 判断是否需要更新，``sha256`` 用于校验下载内容；插件状态行显示 ``$($manifest.version) (<包哈希前 8 位>)``。$nl" +
            "- 模组开关与热加载不变，游戏内改开关约 0.5 秒生效。"
        $notesPath = Join-Path $output 'release-notes.md'
        [System.IO.File]::WriteAllText($notesPath, $intro + $notes + $nl + $nl + $fixed + $nl, $utf8NoBom)
        Write-Output "release-notes.md: $notesPath"
    }
} finally {
    $env:GOOS = $savedGOOS
    $env:GOARCH = $savedGOARCH
    $env:CGO_ENABLED = $savedCGO
    Pop-Location
}

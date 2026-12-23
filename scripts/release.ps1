[CmdletBinding()]
param(
    [switch]$Publish,
    [switch]$Prepared
)

if ($args -contains '--publish') {
    $Publish = $true
}

# Windows-native equivalent of release.sh.  Keep paths as literal .NET strings so
# a checkout such as "Bogdan's Plugins" works unchanged in PowerShell 5.1.
$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$distRoot = Join-Path $projectRoot 'dist'
$temporaryRoot = $null

function Invoke-Checked {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $false)][string[]]$ArgumentList = @()
    )

    & $FilePath @ArgumentList
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath failed with exit code $LASTEXITCODE."
    }
}

function Get-CheckedOutput {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $false)][string[]]$ArgumentList = @()
    )

    $output = & $FilePath @ArgumentList
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath failed with exit code $LASTEXITCODE."
    }
    ($output | Out-String).Trim()
}

try {
    Set-Location -LiteralPath $projectRoot
    $ruby = (Get-Command ruby -ErrorAction Stop).Source
    $node = (Get-Command node -ErrorAction Stop).Source

    if ($Publish -and $Prepared) {
        Invoke-Checked $ruby @('scripts/version.rb', 'gate', 'tile_crafter')
    }

    Write-Host 'Checking Ruby syntax...'
    $rubyFiles = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'tile_crafter') -Filter '*.rb' -File -Recurse)
    $rubyFiles += Get-Item -LiteralPath (Join-Path $projectRoot 'tile_crafter.rb')
    foreach ($file in $rubyFiles) {
        Invoke-Checked $ruby @('-c', $file.FullName)
    }

    Write-Host 'Checking Ruby verification gates...'
    foreach ($verifier in @(
        'scripts/verify_dialog.rb',
        'scripts/verify_legacy.rb',
        'scripts/verify_support.rb',
        'scripts/verify_presets.rb',
        'scripts/verify_generation.rb',
        'scripts/verify_surface_actions.rb',
        'scripts/verify_roof_profiles.rb',
        'scripts/verify_surface_profiles.rb',
        'scripts/verify_custom_tile.rb'
    )) {
        Invoke-Checked $ruby @($verifier)
    }

    $rubocop = Get-Command rubocop -ErrorAction SilentlyContinue
    if ($null -ne $rubocop) {
        Write-Host 'Checking Ruby, SketchUp compatibility, performance, and security cops...'
        $rubocopFiles = @('tile_crafter.rb') + @(
            Get-ChildItem -LiteralPath (Join-Path $projectRoot 'tile_crafter') -Filter '*.rb' -File -Recurse |
                ForEach-Object { $_.FullName }
        )
        Invoke-Checked $rubocop.Source (@('--cache', 'false') + $rubocopFiles)
    }

    Write-Host 'Checking JavaScript behavior and syntax...'
    foreach ($verifier in @(
        'scripts/verify_inspector.js',
        'scripts/verify_surface_defaults.js',
        'scripts/verify_dialog_validation.js',
        'scripts/verify_dialog_navigation.js',
        'scripts/verify_dialog_behavior.js',
        'scripts/verify_compact_adapter.js',
        'scripts/verify_compact_fidelity.js',
        'scripts/verify_custom_tile.js',
        'scripts/verify_custom_tile_ui.js'
    )) {
        Invoke-Checked $node @($verifier)
    }
    foreach ($source in @(
        'tile_crafter/support/bridge.js',
        'tile_crafter/redesign.js',
        'tile_crafter/custom-tile.js',
        'tile_crafter/compact-legacy.js'
    )) {
        Invoke-Checked $node @('--check', $source)
    }

    $htmlPath = Join-Path $projectRoot 'tile_crafter/dialog.html'
    $html = [System.IO.File]::ReadAllText($htmlPath)
    $scriptMatch = [regex]::Match($html, '<script>(.*?)</script>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $scriptMatch.Success) {
        throw 'Embedded dialog script not found.'
    }
    $temporaryRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('tile-crafter-release-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temporaryRoot | Out-Null
    $dialogScript = Join-Path $temporaryRoot 'dialog.js'
    $utf8NoBom = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($dialogScript, $scriptMatch.Groups[1].Value, $utf8NoBom)
    Invoke-Checked $node @('--check', $dialogScript)

    $requiredFiles = @(
        'tile_crafter.rb',
        'tile_crafter/main.rb',
        'tile_crafter/dialog.html',
        'tile_crafter/compact-legacy.js',
        'tile_crafter/custom-tile.js',
        'tile_crafter/redesign.js',
        'tile_crafter/redesign.css',
        'tile_crafter/logo.svg',
        'tile_crafter/logo.pdf',
        'tile_crafter/logo.png',
        'tile_crafter/logo_24.png',
        'tile_crafter/logo_32.png',
        'tile_crafter/settings.svg',
        'tile_crafter/tile_crafter_logo.jpg',
        'tile_crafter/support/bridge.rb',
        'tile_crafter/support/bridge.js',
        'tile_crafter/support/custom_tile.rb',
        'tile_crafter/support/preview.rb',
        'tile_crafter/support/NOTICE.md'
    )
    foreach ($required in $requiredFiles) {
        $sourcePath = Join-Path $projectRoot $required
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            throw "Missing required release file: $required"
        }
    }

    if (-not $Prepared) {
        Invoke-Checked $ruby @('scripts/version.rb', 'stamp', 'tile_crafter')
    }
    Invoke-Checked $ruby @('scripts/version.rb', 'check', 'tile_crafter')
    if ($Publish) { Invoke-Checked $ruby @('scripts/version.rb', 'gate', 'tile_crafter') }
    $version = Get-CheckedOutput $ruby @('scripts/version.rb', 'get', 'tile_crafter', 'version')
    $name = "tile_crafter-$version.rbz"
    $archivePath = Join-Path $distRoot $name

    Write-Host "Tile Crafter $version"
    Write-Host 'Building RBZ...'
    New-Item -ItemType Directory -Path $distRoot -Force | Out-Null
    if (Test-Path -LiteralPath $archivePath) {
        throw "Archive already exists. Generate a fresh version before building: $archivePath"
    }
    $packageRoot = Join-Path $temporaryRoot 'package'
    New-Item -ItemType Directory -Path $packageRoot | Out-Null
    foreach ($required in $requiredFiles) {
        $sourcePath = Join-Path $projectRoot $required
        $destinationPath = Join-Path $packageRoot $required
        $destinationDirectory = Split-Path -Parent $destinationPath
        New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
        Copy-Item -LiteralPath $sourcePath -Destination $destinationPath -Force
    }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    # Emit the two-item layout explicitly. CreateFromDirectory omits the
    # non-empty support-directory entry on Windows, which makes some Warehouse
    # validators treat tile_crafter/main.rb as a root-level extra file.
    $archive = [System.IO.Compression.ZipFile]::Open($archivePath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        [void]$archive.CreateEntry('tile_crafter/')
        foreach ($required in ($requiredFiles | Where-Object { $_ -ne 'tile_crafter.rb' })) {
            $sourcePath = Join-Path $packageRoot $required
            $entry = $archive.CreateEntry($required, [System.IO.Compression.CompressionLevel]::Optimal)
            $input = [System.IO.File]::OpenRead($sourcePath)
            $output = $entry.Open()
            try { $input.CopyTo($output) }
            finally { $output.Dispose(); $input.Dispose() }
        }
        $rootEntry = $archive.CreateEntry('tile_crafter.rb', [System.IO.Compression.CompressionLevel]::Optimal)
        $input = [System.IO.File]::OpenRead((Join-Path $packageRoot 'tile_crafter.rb'))
        $output = $rootEntry.Open()
        try { $input.CopyTo($output) }
        finally { $output.Dispose(); $input.Dispose() }
    }
    finally { $archive.Dispose() }

    Write-Host 'Verifying RBZ...'
    $archive = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        $names = @($archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
        $topLevel = @($names | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)
        if (($topLevel -join '|') -ne 'tile_crafter|tile_crafter.rb') {
            throw "RBZ must contain exactly tile_crafter.rb and tile_crafter/: $($topLevel -join ', ')"
        }
        foreach ($required in $requiredFiles) {
            if ($names -notcontains $required) {
                throw "Missing required RBZ file: $required"
            }
        }
        foreach ($entry in $archive.Entries) {
            if ($entry.FullName.EndsWith('/')) {
                continue
            }
            if ($requiredFiles -notcontains $entry.FullName) { throw "Unexpected RBZ file: $($entry.FullName)" }
            $stream = $entry.Open()
            try {
                $memory = New-Object System.IO.MemoryStream
                $stream.CopyTo($memory)
                $expected = [System.IO.File]::ReadAllBytes((Join-Path $projectRoot $entry.FullName))
                if ([Convert]::ToBase64String($memory.ToArray()) -cne [Convert]::ToBase64String($expected)) { throw "Stale RBZ file: $($entry.FullName)" }
            }
            finally {
                if ($memory) { $memory.Dispose() }
                $stream.Dispose()
            }
        }
    }
    finally {
        $archive.Dispose()
    }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($archivePath)))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
    Write-Host "SHA-256: $hash"

    if ($Publish) {
        Write-Host "Upload $archivePath and type EXACTLY $version into the Warehouse form."
        Write-Host 'After the Warehouse upload succeeds, run: ruby scripts/version.rb publish tile_crafter'
    }
}
finally {
    if ($temporaryRoot -and (Test-Path -LiteralPath $temporaryRoot)) {
        $resolvedTemporaryRoot = [IO.Path]::GetFullPath($temporaryRoot)
        $allowedTemporaryParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
        if (-not $resolvedTemporaryRoot.StartsWith($allowedTemporaryParent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolvedTemporaryRoot) -notlike 'tile-crafter-release-*') { throw 'Refusing cleanup outside the release temporary folder.' }
        Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
    }
}

function Invoke-Native {
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [Parameter(ValueFromRemainingArguments=$true)][string[]]$Arguments
    )
    & $FilePath @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE`: $FilePath $($Arguments -join ' ')"
    }
}

function Get-ApplicationPath {
    param([Parameter(Mandatory=$true)][string]$Name)
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    return $null
}

function Get-WinGetPath {
    $exe = Get-ApplicationPath 'winget.exe'
    if ($exe) { return $exe }

    Write-Host '[toolchain] Registering Microsoft App Installer...'
    try {
        Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop
    } catch {
        Write-Host 'App Installer registration unavailable.'
    }
    $exe = Get-ApplicationPath 'winget.exe'
    if ($exe) { return $exe }

    throw 'Enable Microsoft App Installer and its winget.exe alias, then retry. https://apps.microsoft.com/detail/9nblggh4nns1'
}

function Install-BuildPackage([string]$Id) {
    $winget = Get-WinGetPath
    Write-Host "[toolchain] Installing $Id with WinGet..."
    Invoke-Native $winget 'install' '--id' $Id '--exact' '--source' 'winget' '--accept-package-agreements' '--accept-source-agreements' '--disable-interactivity' '--silent'
}

function Get-CMakePath {
    $candidates = @(
        (Get-ApplicationPath 'cmake.exe'),
        (Join-Path $env:ProgramFiles 'CMake\bin\cmake.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'CMake\bin\cmake.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\CMake\bin\cmake.exe')
    )
    # WinGet ZIP packages change PATH for future processes only. Look up
    # the actual executable so this build can find the adjacent CMake modules.
    foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
        if (-not $base) { continue }
        $packages = Join-Path $base 'Microsoft\WinGet\Packages'
        if ($base -eq $env:ProgramFiles) { $packages = Join-Path $base 'WinGet\Packages' }
        $installs = Get-ChildItem -LiteralPath $packages -Filter 'Kitware.CMake_*' -Directory -ErrorAction SilentlyContinue
        foreach ($install in $installs) {
            $candidates += Get-ChildItem -LiteralPath $install.FullName -Recurse -Filter cmake.exe -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | ForEach-Object FullName
        }
    }
    foreach ($candidate in $candidates) {
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        $version = & $candidate --version | Select-Object -First 1
        if ($version -match '^cmake version (\d+\.\d+)' -and [version]$Matches[1] -ge [version]'3.20') {
            return $candidate
        }
    }
}

function Install-PortableCMake {
    $root = $env:REMOLD_CACHE_ROOT
    if (-not $root) { $root = Join-Path $env:LOCALAPPDATA 'Kinect Remold\Cache' }
    $tools = Join-Path $root 'tools'
    $target = Join-Path $tools 'cmake-4.4.4-x64'
    $exe = Join-Path $target 'cmake\data\bin\cmake.exe'
    if (Test-Path -LiteralPath $exe -PathType Leaf) { return $exe }

    $url = 'https://files.pythonhosted.org/packages/87/9c/a7918eeeed09b34aa5dc1b767367fb1a2dcbb56171be00be0fd1280fe752/cmake-4.4.4-py3-none-win_amd64.whl'
    $sha = 'ad8e0a38b5707e27882701146bdfffecacd80e7703fa0fc36c77528518d545af'
    $temp = Join-Path $tools ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp -Force | Out-Null
    try {
        Write-Host '[toolchain] Preparing CMake 4.4.4 x64 from PyPI...'
        $ProgressPreference = 'SilentlyContinue'
        $archive = Join-Path $temp 'cmake.whl'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $archive -TimeoutSec 600
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha) {
            throw 'SHA-256 mismatch for CMake 4.4.4 x64.'
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $stage = Join-Path $temp 'stage'
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $stage)
        [IO.Directory]::Move($stage, $target)
        return $exe
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}

function Ensure-CMake {
    $cmake = Get-CMakePath
    if (-not $cmake) { $cmake = Install-PortableCMake }
    return $cmake
}

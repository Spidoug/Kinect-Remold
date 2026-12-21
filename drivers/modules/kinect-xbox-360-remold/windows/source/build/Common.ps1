function Write-BuildStage([string]$Message){
    Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'),$Message) -ForegroundColor Cyan
}

function Require-File([string]$Path,[string]$What='File'){
    if(!(Test-Path -LiteralPath $Path -PathType Leaf)){throw "$What was not produced: $Path"}
}

function Write-Utf16Le([string]$Path,[string]$Text){
    [IO.File]::WriteAllText($Path,$Text,[Text.Encoding]::Unicode)
}

function Write-Utf8NoBom([string]$Path,[string]$Text){
    [IO.File]::WriteAllText($Path,$Text,(New-Object Text.UTF8Encoding($false)))
}

function Get-RemoldExternalCacheRoot{
    if(![string]::IsNullOrWhiteSpace($env:REMOLD_CACHE_ROOT)){return [IO.Path]::GetFullPath($env:REMOLD_CACHE_ROOT)}
    $base=$env:LOCALAPPDATA
    if([string]::IsNullOrWhiteSpace($base)){$base=[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)}
    if([string]::IsNullOrWhiteSpace($base)){$base=[IO.Path]::GetTempPath()}
    return [IO.Path]::GetFullPath((Join-Path $base 'Kinect Remold\Cache\windows'))
}

function Get-RemoldExternalWorkRoot{
    if(![string]::IsNullOrWhiteSpace($env:REMOLD_WORK_ROOT)){return [IO.Path]::GetFullPath($env:REMOLD_WORK_ROOT)}
    $base=$env:LOCALAPPDATA
    if([string]::IsNullOrWhiteSpace($base)){$base=[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)}
    if([string]::IsNullOrWhiteSpace($base)){$base=[IO.Path]::GetTempPath()}
    return [IO.Path]::GetFullPath((Join-Path $base 'Kinect Remold\Work\windows'))
}

function Get-PinnedDependency([hashtable]$Product,[string]$Name){
    if($null -eq $Product -or $null -eq $Product.Dependencies){throw 'Product.psd1 must define a Dependencies block.'}
    $dependency=$Product.Dependencies[$Name]
    if($null -eq $dependency){throw "Product.psd1 dependency '$Name' is not defined."}

    $kind=[string]($dependency.Kind)
    if([string]::IsNullOrWhiteSpace($kind)){throw "Product.psd1 dependency '$Name' must define Kind."}
    switch($kind){
        'HttpsArtifact' {
            $url=[string]($dependency.Url)
            $artifactUri=$null
            if([string]::IsNullOrWhiteSpace($url) -or ![Uri]::TryCreate($url,[UriKind]::Absolute,[ref]$artifactUri) -or $artifactUri.Scheme -ne 'https'){
                throw "Product.psd1 HTTPS artifact dependency '$Name' must define an absolute HTTPS Url."
            }
        }
        default { throw "Product.psd1 dependency '$Name' has unsupported Kind '$kind'." }
    }
    return ,$dependency
}

function Stage-Inf([string]$Source,[string]$Destination,[hashtable]$Product){
    Require-File $Source 'Source INF'
    $text=[IO.File]::ReadAllText($Source)
    $line=('DriverVer   = {0},{1}' -f $Product.DriverDate,$Product.VersionQuad)
    $driverVerPattern=[regex]::new('(?im)^\s*DriverVer\s*=.*$')
    $updated=$driverVerPattern.Replace($text,$line,1)
    if($updated -eq $text -and $text -notmatch [regex]::Escape($line)){throw "DriverVer directive was not found in $Source"}
    Write-Utf16Le $Destination $updated
}

function Test-ZipArchive([string]$Path){
    if(!(Test-Path -LiteralPath $Path -PathType Leaf)){return $false}
    try{
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zip=[IO.Compression.ZipFile]::OpenRead($Path)
        try{return $zip.Entries.Count -gt 0}finally{$zip.Dispose()}
    }catch{return $false}
}

function Invoke-ResilientDownload(
    [string[]]$Urls,
    [string]$Destination,
    [switch]$ZipArchive,
    [ValidateRange(1,10)][int]$MaxAttempts=5
){
    if(!$Urls -or $Urls.Count -eq 0){throw 'At least one download URL is required.'}
    if(Test-Path -LiteralPath $Destination -PathType Leaf){
        if(!$ZipArchive -or (Test-ZipArchive $Destination)){
            Write-Host ("Using cached download: {0}" -f (Split-Path -Leaf $Destination)) -ForegroundColor DarkGray
            return
        }
        Write-Host ("Discarding invalid cached download: {0}" -f (Split-Path -Leaf $Destination)) -ForegroundColor Yellow
        Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
    }

    $partial="$Destination.partial"
    $curl=Get-Command curl.exe -ErrorAction SilentlyContinue
    $lastError='no source attempted'
    foreach($url in $Urls){
        for($attempt=1;$attempt -le $MaxAttempts;$attempt++){
            try{
                Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
                Write-Host ("Download attempt {0}/{1}: {2}" -f $attempt,$MaxAttempts,$url) -ForegroundColor DarkGray
                if($curl){
                    & $curl.Source --fail --location --silent --show-error --connect-timeout 30 --retry 3 --retry-delay 2 --output $partial $url
                    if($LASTEXITCODE){throw "curl.exe failed with exit code $LASTEXITCODE"}
                }else{
                    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $partial -TimeoutSec 120
                }
                Require-File $partial 'Downloaded file'
                if((Get-Item -LiteralPath $partial).Length -le 0){throw 'Downloaded file is empty.'}
                if($ZipArchive -and !(Test-ZipArchive $partial)){throw 'Downloaded file is not a valid ZIP archive.'}
                Move-Item -LiteralPath $partial -Destination $Destination -Force
                return
            }catch{
                $lastError=$_.Exception.Message
                Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
                if($attempt -lt $MaxAttempts){Start-Sleep -Seconds ([Math]::Min(2*$attempt,8))}
            }
        }
    }
    throw "Download failed after retries. $lastError"
}

function ConvertTo-WdkDriverTargetPlatform([string]$DriverTargetPlatform){
    if([string]::IsNullOrWhiteSpace($DriverTargetPlatform)){throw 'DriverTargetPlatform must be specified.'}
    $normalized=$DriverTargetPlatform.Trim().Replace(' ','').Replace('-','').ToLowerInvariant()
    switch($normalized){
        'desktop'       { return 'Desktop' }
        'universal'     { return 'Universal' }
        'windowsdriver' { return 'Windows Driver' }
        default { throw "Unsupported DriverTargetPlatform '$DriverTargetPlatform'. Expected Desktop, Universal, or WindowsDriver." }
    }
}


function ConvertTo-MsBuildDirectory([string]$Path){
    if([string]::IsNullOrWhiteSpace($Path)){throw 'MSBuild directory path cannot be empty.'}
    # A trailing '\' immediately before the closing quote is parsed ambiguously by
    # MSBuild/CommandLineToArgvW when the path contains spaces. Normalize only the
    # directory terminator to '/', which MSBuild accepts on Windows.
    return $Path.TrimEnd([char[]]@('\','/')) + '/'
}
function New-MsBuildPropertyArgument([string]$Name,[string]$Value){
    if([string]::IsNullOrWhiteSpace($Name)){throw 'MSBuild property name cannot be empty.'}
    if($null -eq $Value){$Value=''}
    return ('/p:{0}={1}' -f $Name,$Value)
}

function Get-MsBuildConfigurationKey([string]$Condition){
    if([string]::IsNullOrWhiteSpace($Condition)){return ''}
    $match=[regex]::Match($Condition,'(?i)==\s*''([^'']+)''')
    if(!$match.Success){return ''}
    return $match.Groups[1].Value.Trim()
}

function Read-MsBuildProjectXml([string]$Path){
    Require-File $Path 'MSBuild project'
    $xml=New-Object System.Xml.XmlDocument
    $xml.PreserveWhitespace=$false
    # Downloaded dependency projects are input, not trusted XML configuration.
    # Disable external entity resolution before parsing and return the document as
    # one pipeline object even though XmlNode participates in enumeration.
    $xml.XmlResolver=$null
    $xml.Load($Path)
    return ,$xml
}

function Save-MsBuildProjectXml([System.Xml.XmlDocument]$Xml,[string]$Path){
    $settings=New-Object System.Xml.XmlWriterSettings
    $settings.Encoding=New-Object System.Text.UTF8Encoding($false)
    $settings.Indent=$true
    $settings.IndentChars='  '
    $settings.NewLineChars="`r`n"
    $settings.NewLineHandling=[System.Xml.NewLineHandling]::Replace
    $writer=[System.Xml.XmlWriter]::Create($Path,$settings)
    try{$Xml.Save($writer)}finally{$writer.Dispose()}
}

function Get-MsBuildNamespaceManager([System.Xml.XmlDocument]$Xml){
    if($null -eq $Xml -or $null -eq $Xml.DocumentElement -or $Xml.DocumentElement.LocalName -ne 'Project'){
        throw 'MSBuild XML must contain a Project document element.'
    }
    $namespaceUri=[string]$Xml.DocumentElement.NamespaceURI
    if([string]::IsNullOrWhiteSpace($namespaceUri)){throw 'MSBuild Project XML is missing its default namespace.'}
    $ns=New-Object System.Xml.XmlNamespaceManager($Xml.NameTable)
    $ns.AddNamespace('msb',$namespaceUri)
    # XmlNamespaceManager implements IEnumerable. A normal PowerShell return
    # enumerates it and turns the manager into namespace entries, which makes
    # SelectSingleNode(xpath, namespaceManager) fail at runtime. Unary comma is
    # therefore part of this helper's interface and must not be removed.
    return ,$ns
}


function Resolve-MsBuildRuntimeLibraryPolicyValue([hashtable]$Policy,[string]$Configuration){
    if($null -eq $Policy -or $Policy.Count -eq 0){throw 'MSBuild runtime-library policy must define at least one configuration.'}
    if([string]::IsNullOrWhiteSpace($Configuration)){return ''}
    foreach($key in @($Policy.Keys)){
        if(![string]::Equals([string]$key,$Configuration,[StringComparison]::OrdinalIgnoreCase)){continue}
        $value=[string]$Policy[$key]
        if($value -notin @('MultiThreaded','MultiThreadedDebug','MultiThreadedDLL','MultiThreadedDebugDLL')){
            throw "Unsupported MSBuild RuntimeLibrary value '$value' for configuration '$Configuration'."
        }
        return $value
    }
    return ''
}

function Assert-MsBuildRuntimeLibraryPolicy([string]$Path,[hashtable]$Policy){
    if($null -eq $Policy -or $Policy.Count -eq 0){throw 'MSBuild runtime-library policy must define at least one configuration.'}
    $xml=Read-MsBuildProjectXml $Path
    $ns=Get-MsBuildNamespaceManager $xml
    $groups=@($xml.SelectNodes('/msb:Project/msb:ItemDefinitionGroup[msb:ClCompile]',$ns))
    if($groups.Count -eq 0){throw "MSBuild project has no ClCompile item-definition groups: $Path"}

    $seen=@{}
    $validated=0
    foreach($group in $groups){
        $key=Get-MsBuildConfigurationKey ([string]$group.GetAttribute('Condition'))
        if([string]::IsNullOrWhiteSpace($key)){continue}
        $separator=$key.IndexOf('|')
        $configuration=if($separator -ge 0){$key.Substring(0,$separator).Trim()}else{$key.Trim()}
        $expected=Resolve-MsBuildRuntimeLibraryPolicyValue $Policy $configuration
        if([string]::IsNullOrWhiteSpace($expected)){continue}

        $compile=$group.SelectSingleNode('msb:ClCompile',$ns)
        $runtime=$compile.SelectSingleNode('msb:RuntimeLibrary',$ns)
        if(!$runtime){throw "MSBuild RuntimeLibrary is missing for '$key' in $Path"}
        $actual=[string]$runtime.InnerText
        if($actual.Trim() -ne $expected){throw "MSBuild RuntimeLibrary mismatch for '$key': expected '$expected', got '$actual' in $Path"}
        $seen[$configuration]=$true
        $validated++
    }

    foreach($configuration in @($Policy.Keys)){
        if(!$seen.ContainsKey([string]$configuration)){throw "MSBuild runtime-library policy configuration '$configuration' was not found in $Path"}
    }
    Write-Host ("MSBuild runtime policy: PASS ({0}, groups={1})" -f (Split-Path -Leaf $Path),$validated) -ForegroundColor Green
}

function Set-MsBuildRuntimeLibraryPolicy([string]$Path,[hashtable]$Policy){
    if($null -eq $Policy -or $Policy.Count -eq 0){throw 'MSBuild runtime-library policy must define at least one configuration.'}
    $xml=Read-MsBuildProjectXml $Path
    $ns=Get-MsBuildNamespaceManager $xml
    $root=$xml.DocumentElement
    $groups=@($xml.SelectNodes('/msb:Project/msb:ItemDefinitionGroup[msb:ClCompile]',$ns))
    if($groups.Count -eq 0){throw "MSBuild project has no ClCompile item-definition groups to normalize: $Path"}

    $seen=@{}
    $updated=0
    foreach($group in $groups){
        $key=Get-MsBuildConfigurationKey ([string]$group.GetAttribute('Condition'))
        if([string]::IsNullOrWhiteSpace($key)){continue}
        $separator=$key.IndexOf('|')
        $configuration=if($separator -ge 0){$key.Substring(0,$separator).Trim()}else{$key.Trim()}
        $expected=Resolve-MsBuildRuntimeLibraryPolicyValue $Policy $configuration
        if([string]::IsNullOrWhiteSpace($expected)){continue}

        $compile=$group.SelectSingleNode('msb:ClCompile',$ns)
        $runtime=$compile.SelectSingleNode('msb:RuntimeLibrary',$ns)
        if(!$runtime){
            $runtime=$xml.CreateElement('RuntimeLibrary',$root.NamespaceURI)
            $compile.AppendChild($runtime)|Out-Null
        }
        $runtime.InnerText=$expected
        $seen[$configuration]=$true
        $updated++
    }

    foreach($configuration in @($Policy.Keys)){
        if(!$seen.ContainsKey([string]$configuration)){throw "MSBuild runtime-library policy configuration '$configuration' was not found while normalizing $Path"}
    }

    Save-MsBuildProjectXml $xml $Path
    Assert-MsBuildRuntimeLibraryPolicy $Path $Policy
    Write-Host ("MSBuild runtime normalization: PASS ({0}, groups={1})" -f (Split-Path -Leaf $Path),$updated) -ForegroundColor Green
}

function Assert-NoExternalVcRuntime([string]$Binary,[object]$Tools){
    Require-File $Binary 'Native binary'
    $lines=@(& $Tools.DumpBin /nologo /dependents $Binary 2>&1)
    if($LASTEXITCODE){throw "dumpbin failed for $Binary"}
    $text=$lines -join "`n"
    $bad=[regex]::Matches($text,'(?im)^\s*((?:VCRUNTIME|MSVCP|CONCRT)[^\s]*\.DLL)\s*$') |
        ForEach-Object{$_.Groups[1].Value.ToUpperInvariant()} | Select-Object -Unique
    if($bad){throw "External Visual C++ runtime dependency remains in $Binary : $($bad -join ', ')"}
}

function Get-InfCatalogName([string]$InfPath){
    Require-File $InfPath 'INF'
    $text=[IO.File]::ReadAllText($InfPath)
    $match=[regex]::Match($text,'(?im)^\s*CatalogFile(?:\.[^=\s]+)?\s*=\s*([^\s;]+)\s*$')
    if(!$match.Success){throw "CatalogFile directive is missing in $InfPath"}
    return $match.Groups[1].Value.Trim()
}

function Get-InfVerifMode([string]$DriverTargetPlatform){
    switch(ConvertTo-WdkDriverTargetPlatform $DriverTargetPlatform){
        'Desktop'        { return 'h' }
        'Universal'      { return 'u' }
        'Windows Driver' { return 'w' }
        default { throw "Unsupported DriverTargetPlatform '$DriverTargetPlatform'." }
    }
}

function Get-Inf2CatSupportedOsTargets([string]$Inf2Cat,[string[]]$Requested){
    if(!$Requested -or $Requested.Count -eq 0){throw 'At least one Inf2Cat OS target is required.'}
    if([string]::IsNullOrWhiteSpace($script:RemoldInf2CatHelp)){
        $script:RemoldInf2CatHelp=(@(& $Inf2Cat /? 2>&1) -join "`n")
    }
    $supported=@()
    foreach($target in $Requested){
        if([regex]::IsMatch($script:RemoldInf2CatHelp,('(?i)(^|[^A-Z0-9_]){0}([^A-Z0-9_]|$)' -f [regex]::Escape($target)))){
            $supported += $target
        }
    }
    if($supported.Count -eq 0){
        throw "Installed Inf2Cat does not advertise any requested x64 Windows target: $($Requested -join ', '). Install/update the Windows Driver Kit."
    }
    $skipped=@($Requested|Where-Object{$_ -notin $supported})
    if($skipped.Count -gt 0){
        Write-Host ("Inf2Cat: skipping targets not supported by this WDK: {0}" -f ($skipped -join ', ')) -ForegroundColor Yellow
    }
    return @($supported)
}

function Build-PackageCatalog([string]$Package,[string]$Inf,[object]$Tools,[string[]]$OsTargets,[string]$DriverTargetPlatform){
    $path=Join-Path $Package $Inf
    Require-File $path 'Staged INF'
    $text=[IO.File]::ReadAllText($path)
    if($text -notmatch '(?im)^\s*\[Version\]\s*$'){throw "Package INF validation failed for ${Inf}: missing [Version]"}
    if($text -notmatch '(?im)^\s*Signature\s*=\s*"\$Windows NT\$"\s*$'){throw "Package INF validation failed for ${Inf}: invalid Signature directive"}
    foreach($directive in @('Class','ClassGuid','Provider','DriverVer','CatalogFile')){
        if($text -notmatch ('(?im)^\s*{0}\s*=\s*\S.+' -f [regex]::Escape($directive))){throw "Package INF validation failed for ${Inf}: missing $directive directive"}
    }
    if($text -match '(?i)TODO-Set-Provider|REPLACE_ME'){throw "Package INF validation failed for ${Inf}: placeholder text remains"}
    if($path.Length -ge 260){throw "INF path is too long for InfVerif ($($path.Length) characters): $path"}
    $cat=Get-InfCatalogName $path
    $infVerifMode=Get-InfVerifMode $DriverTargetPlatform
    & $Tools.InfVerif ("/{0}" -f $infVerifMode) /v $path
    if($LASTEXITCODE){throw "InfVerif /$infVerifMode failed for $Inf (DriverTargetPlatform=$DriverTargetPlatform)"}
    $effectiveOsTargets=Get-Inf2CatSupportedOsTargets $Tools.Inf2Cat $OsTargets
    $osArgument='/os:' + ($effectiveOsTargets -join ',')
    & $Tools.Inf2Cat "/driver:$Package" $osArgument '/uselocaltime'
    if($LASTEXITCODE){throw "Inf2Cat failed for $Inf"}
    Require-File (Join-Path $Package $cat) $cat
    Write-Host ("Catalog generation: PASS ({0} -> {1}, InfVerif /{2}, OS={3})" -f $Inf,$cat,$infVerifMode,($effectiveOsTargets -join ',')) -ForegroundColor Green
}

function Get-DefaultLogPath([string]$Root,[string]$Prefix='build'){
    $dir=Join-Path (Get-RemoldExternalWorkRoot) 'logs'
    New-Item -ItemType Directory -Force $dir|Out-Null
    return Join-Path $dir (("{0}-{1}.log" -f $Prefix,(Get-Date -Format 'yyyyMMdd-HHmmss')))
}

function Remove-NativeBuildOutputs([string]$Root,[string[]]$GeneratedRoots){
    foreach($path in $GeneratedRoots){Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue}
    $source=Join-Path $Root 'source'
    if(Test-Path -LiteralPath $source -PathType Container){
        Get-ChildItem -LiteralPath $source -Recurse -Directory -ErrorAction SilentlyContinue |
            Where-Object{$_.Name -in @('x64','Debug','Release')} | Sort-Object FullName -Descending |
            ForEach-Object{Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue}
    }
}

function Assert-PackageContents([string]$Path,[string[]]$ExpectedFiles){
    $actual=@(Get-ChildItem -LiteralPath $Path -File|Select-Object -ExpandProperty Name|Sort-Object)
    $want=@($ExpectedFiles|Sort-Object)
    $missing=@($want|Where-Object{$_ -notin $actual})
    $extra=@($actual|Where-Object{$_ -notin $want})
    if($missing){throw "Missing files in ${Path}: $($missing -join ', ')"}
    if($extra){throw "Unexpected files in ${Path}: $($extra -join ', ')"}
}

function Get-OrCreateDevelopmentCertificate([hashtable]$Product,[string]$Thumbprint=''){
    $subject=[string]$Product.DevelopmentCertificateSubject
    $now=Get-Date
    $cert=$null
    if(![string]::IsNullOrWhiteSpace($Thumbprint)){
        $normalized=($Thumbprint -replace '\s','').ToUpperInvariant()
        $cert=Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue |
            Where-Object{$_.Thumbprint.ToUpperInvariant() -eq $normalized} | Select-Object -First 1
        if(!$cert){throw "Development signing certificate $normalized was not found in Cert:\CurrentUser\My."}
        if($cert.Subject -ne $subject){throw "Development signing certificate subject mismatch: $($cert.Subject)"}
    }else{
        $cert=Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue |
            Where-Object{$_.Subject -eq $subject -and $_.HasPrivateKey -and $_.NotAfter -gt $now.AddDays(30)} |
            Sort-Object NotAfter -Descending | Select-Object -First 1
        if(!$cert){
            if(!(Get-Command New-SelfSignedCertificate -ErrorAction SilentlyContinue)){throw 'New-SelfSignedCertificate is required to create the development package certificate.'}
            $cert=New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject -CertStoreLocation 'Cert:\CurrentUser\My' -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter $now.AddYears(3)
        }
    }
    if(!$cert -or !$cert.HasPrivateKey){throw 'Development code-signing certificate is unavailable or has no private key.'}
    if($cert.NotAfter -le $now){throw 'Development code-signing certificate is expired.'}
    return $cert
}

function Sign-CodeArtifact([string]$Path,[object]$Certificate,[object]$Tools,[string]$Label='code artifact'){
    Require-File $Path $Label
    if(!$Tools.SignTool){throw 'SignTool.exe is required for development signing.'}
    & $Tools.SignTool sign /fd SHA256 /sha1 $Certificate.Thumbprint $Path
    if($LASTEXITCODE){throw "SignTool failed for ${Label}: $Path"}
    $sig=Get-AuthenticodeSignature -LiteralPath $Path
    if($null -eq $sig.SignerCertificate -or $sig.SignerCertificate.Thumbprint.ToUpperInvariant() -ne $Certificate.Thumbprint.ToUpperInvariant()){
        throw "Signer mismatch after signing ${Label}: $Path"
    }
    if($sig.Status -eq [System.Management.Automation.SignatureStatus]::HashMismatch){throw "Signature hash mismatch after signing ${Label}: $Path"}
}


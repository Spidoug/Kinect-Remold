[CmdletBinding()]
param([switch]$Uninstall)

$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$root=Split-Path (Split-Path $PSScriptRoot)
$version=(Get-Content -LiteralPath "$root\VERSION" -Raw).Trim()
$parent=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Kinect Remold'
$target=Join-Path $parent 'Desktop'
$log=Join-Path $parent 'Setup.log'
$script:result=0
$script:worker=$null
$script:removing=$false
$ink='#15283D'
$muted='#486078'
$blue='#1159B8'

function New-Label($container,$text,$x,$y,$width,$height,$size,$color,[switch]$Bold){
    $label=New-Object Windows.Forms.Label
    $label.SetBounds($x,$y,$width,$height)
    $label.Text=$text
    $label.UseMnemonic=$false
    $label.ForeColor=[Drawing.ColorTranslator]::FromHtml($color)
    $style=if($Bold){[Drawing.FontStyle]::Bold}else{[Drawing.FontStyle]::Regular}
    $label.Font=[Drawing.Font]::new('Segoe UI',$size,$style)
    $container.Controls.Add($label)
    return $label
}

function New-Button($text,$x,$width,$color,$background){
    $button=New-Object Windows.Forms.Button
    $button.SetBounds($x,464,$width,40)
    $button.Text=$text
    $button.FlatStyle='Flat'
    $button.ForeColor=[Drawing.ColorTranslator]::FromHtml($color)
    $button.BackColor=[Drawing.ColorTranslator]::FromHtml($background)
    $button.FlatAppearance.BorderColor=[Drawing.ColorTranslator]::FromHtml('#CDD8E4')
    $button.Cursor='Hand'
    $form.Controls.Add($button)
    return $button
}

$form=New-Object Windows.Forms.Form
$form.Text='Kinect Remold Setup'
$form.StartPosition='CenterScreen'
$form.FormBorderStyle='FixedDialog'
$form.MaximizeBox=$false
$form.Font=[Drawing.Font]::new('Segoe UI',10)
$form.ClientSize=[Drawing.Size]::new(640,528)
$form.BackColor=[Drawing.ColorTranslator]::FromHtml('#F3F6FA')
$form.AutoScaleDimensions=[Drawing.SizeF]::new(96,96)
$form.AutoScaleMode='Dpi'
$icon="$root\applications\processing\SynKinectStudio\SynKinectStudio.ico"
if(Test-Path -LiteralPath $icon){$form.Icon=[Drawing.Icon]::new($icon)}
$header=New-Object Windows.Forms.Panel
$header.SetBounds(0,0,640,100)
$header.BackColor=[Drawing.ColorTranslator]::FromHtml($ink)
$form.Controls.Add($header)
$brand=New-Label $header "KINECT REMOLD    /    $version" 26 15 580 23 10 '#81DFD3' -Bold
$title=New-Label $header 'Set up SynKinect Studio' 24 39 596 52 21 'White' -Bold
$components=New-Object Windows.Forms.Panel
$components.SetBounds(24,119,592,145)
$components.BackColor=[Drawing.Color]::White
$form.Controls.Add($components)
$heading=New-Label $components 'COMPONENTS' 16 12 350 22 9 $muted -Bold
$rows=@{}
$names=[ordered]@{studio='SynKinect Studio and six built-in modules';x360='Kinect for Xbox 360 driver';one='Kinect for Xbox One driver'}
$y=42
foreach($key in $names.Keys){
    [void](New-Label $components $names[$key] 16 $y 404 30 10 $ink)
    $rows[$key]=New-Label $components '' 420 $y 154 26 10 $blue -Bold
    $rows[$key].TextAlign='TopRight'
    $y+=33
}
$destination=New-Label $form 'INSTALLATION FOLDER' 24 279 580 21 9 $muted -Bold
$location=New-Label $form $target 24 300 592 30 10 $ink
$location.AutoEllipsis=$true
$notice=New-Label $form 'Windows will request administrator access. Driver installation adds local development certificates.' 24 334 592 47 10 $muted
$progress=New-Object Windows.Forms.ProgressBar
$progress.SetBounds(24,390,592,8)
$form.Controls.Add($progress)
$status=New-Label $form '' 24 408 592 48 10 $ink
$remove=New-Button 'Uninstall' 24 112 '#A12C36' 'White'
$openLog=New-Button 'View log' 148 106 $ink 'White'
$install=New-Button 'Install' 334 158 'White' $blue
$install.FlatAppearance.BorderSize=0
$cancel=New-Button 'Cancel' 504 112 $ink 'White'
$form.CancelButton=$cancel
$cancel.Add_Click({$form.Close()})
$openLog.Add_Click({
    if(Test-Path -LiteralPath $log){Start-Process "$env:SystemRoot\System32\notepad.exe" -ArgumentList ('"'+$log+'"')}
})
$form.Add_FormClosing({param($sender,$e) if($script:worker){$e.Cancel=$true}})

function Set-Ready {
    $exists=Test-Path -LiteralPath $target -PathType Container
    $remove.Enabled=$exists
    $install.Visible=!$Uninstall
    $install.Enabled=!$Uninstall
    $install.Text=if($exists){'Update or repair'}else{'Install'}
    $openLog.Visible=Test-Path -LiteralPath $log -PathType Leaf
    $cancel.Enabled=$true
    foreach($row in $rows.Values){$row.Text=if($Uninstall){'Remove'}elseif($exists){'Update'}else{'Install'}}
    if($Uninstall){
        $title.Text='Remove Kinect Remold'
        $notice.Text='Removal includes both drivers and their system settings. Personal profile folders are kept.'
        if(!$exists){foreach($row in $rows.Values){$row.Text='Not installed'}}
    }elseif($exists){$title.Text='Manage SynKinect Studio'}
    $status.Text=if($Uninstall -and !$exists){'No desktop installation was found.'}else{'Close Studio before continuing.'}
}

function Show-Step([string]$key,[string]$state){
    if(!$rows.ContainsKey($key)){return}
    $row=$rows[$key]
    $row.Text=$state
    $color=switch($state){'Failed'{'#A12C36'} 'Done'{'#08715D'} default{$blue}}
    $row.ForeColor=[Drawing.ColorTranslator]::FromHtml($color)
    if($state -eq 'Working'){$status.Text=$names[$key]+'...'}
    $finished=@($rows.Values | Where-Object {$_.Text -in 'Done','Failed'}).Count
    $progress.Value=$finished*30
}

$timer=New-Object Windows.Forms.Timer
$timer.Interval=250
$timer.Add_Tick({
    if(!$script:worker){return}
    try{
        foreach($line in [IO.File]::ReadAllLines($script:steps)){
            $fields=$line.Split(' ')
            if($fields.Length -eq 3 -and $fields[0] -eq $script:id){Show-Step $fields[1] $fields[2]}
        }
    }catch [IO.IOException]{}
    if(!$script:worker.HasExited){return}
    $timer.Stop()
    $script:result=$script:worker.ExitCode
    $script:worker.Dispose()
    $script:worker=$null
    $cancel.Enabled=$true
    $cancel.Text='Close'
    $openLog.Visible=Test-Path -LiteralPath $log
    if($script:result -eq 0){
        foreach($key in $names.Keys){Show-Step $key 'Done'}
        $progress.Value=100
        $title.Text=if($script:removing){'Uninstallation complete'}else{'Installation complete'}
        $status.Text=if($script:removing){'Studio and both drivers were removed. Check the log for saved files.'}else{'Open SynKinect Studio from the Start menu when ready.'}
        $install.Visible=$remove.Visible=$false
    }else{
        $title.Text='Setup incomplete'
        $status.Text=if($script:result -eq 3){'Another setup is running. Wait for it to finish and retry.'}else{'Review the setup log and retry. Restart Windows if files are in use.'}
        $install.Enabled=!$Uninstall
        $remove.Enabled=Test-Path -LiteralPath $target
        foreach($row in $rows.Values){if($row.Text -eq 'Working'){$row.Text='Check log'}}
    }
})

function Start-Setup([bool]$Removing){
    if(Get-Process -Name SynKinectStudio -ErrorAction SilentlyContinue){
        $status.Text='Studio is running. Close it and retry.'
        return
    }
    if($Removing){
        $prompt='Remove Studio, both drivers and their system configuration? Personal profile folders will be kept.'
        if([Windows.Forms.MessageBox]::Show($form,$prompt,$form.Text,'YesNo','Warning','Button2') -ne 'Yes'){return}
    }
    $script:removing=$Removing
    $remove.Enabled=$install.Enabled=$cancel.Enabled=$false
    $progress.Value=0
    foreach($key in $names.Keys){Show-Step $key 'Waiting'}
    $script:id=[guid]::NewGuid().ToString('N')
    $script:steps=Join-Path $parent 'Setup.steps'
    $status.Text='Waiting for Windows authorization...'
    $form.Refresh()
    try{
        $options='-NoProfile -ExecutionPolicy Bypass -File "'+$PSScriptRoot+'\Install-Desktop.ps1" -SessionId '+$script:id
        if($Removing){$options+=' -Uninstall'}
        $script:worker=Start-Process -FilePath "$PSHOME\powershell.exe" -WindowStyle Hidden -Verb RunAs -PassThru -ArgumentList $options
        $title.Text=if($Removing){'Removing Kinect Remold'}else{'Installing Kinect Remold'}
        $status.Text='Preparing setup...'
        $timer.Start()
    }catch{
        $script:result=1
        Set-Ready
        $status.Text='Windows did not start setup. Retry and approve the administrator prompt.'
    }
}
$install.Add_Click({Start-Setup $false})
$remove.Add_Click({Start-Setup $true})
Set-Ready
try{[void]$form.ShowDialog()}finally{$timer.Dispose();$form.Dispose()}
exit $script:result

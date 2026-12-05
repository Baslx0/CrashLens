#requires -Version 5.1
[CmdletBinding()]
param([switch]$NoAutoScan,[switch]$SmokeTest)
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Windows is required.' }
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Data
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Start CrashLens using Start.cmd (STA required).' }
trap {
    $message = '{0} (line {1})' -f $_.Exception.Message,$_.InvocationInfo.ScriptLineNumber
    if ($SmokeTest) { [Console]::Error.WriteLine($message) }
    else { [void][System.Windows.MessageBox]::Show($message,'CrashLens startup error') }
    exit 1
}
$script:root=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CrashLens'
$script:reports=Join-Path $root 'Reports'; $script:monitorDir=Join-Path $root 'Monitor'; $script:repairDir=Join-Path $root 'Repairs'
$session=Join-Path (Join-Path $root 'Sessions') ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $session -Force | Out-Null
$script:psExe=Join-Path $PSHOME 'powershell.exe'
$principal=New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$script:admin=$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
[xml]$xml=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'App.xaml'))
$reader=New-Object System.Xml.XmlNodeReader($xml)
$script:win=[Windows.Markup.XamlReader]::Load($reader); $reader.Close()
$script:ui=@{}
# Use the one-argument XPath overload. XmlNamespaceManager is enumerable and
# returning it through a PowerShell pipeline can unwrap it into namespace strings.
# Template names belong to separate WPF name scopes, not the main window.
$xpath="//*[@*[local-name()='Name' and namespace-uri()='http://schemas.microsoft.com/winfx/2006/xaml'] and not(ancestor::*[local-name()='ControlTemplate'])]"
foreach ($node in $xml.SelectNodes($xpath)) {
    $name=$node.GetAttribute('Name','http://schemas.microsoft.com/winfx/2006/xaml')
    $control=$win.FindName($name)
    if ($null -eq $control) { throw "Missing WPF control: $name" }
    $ui[$name]=$control
}
$script:jobs=@{}; $script:currentReport=$null; $script:preview=$null; $script:tables=@{}; $script:adviceText='Run a scan to populate diagnostics.'; $script:closing=$false
. (Join-Path $PSScriptRoot 'Causes.ps1')
$script:repairActions=@('CheckHealth','ScanHealth','VerifyFiles','DiskScan','RestoreHealth','RepairFiles','SystemRepair')
$script:repairLabels=@{CheckHealth='DISM /Online /Cleanup-Image /CheckHealth'; ScanHealth='DISM /Online /Cleanup-Image /ScanHealth'; VerifyFiles='sfc /verifyonly'; DiskScan='chkdsk system drive /scan'; RestoreHealth='DISM /Online /Cleanup-Image /RestoreHealth'; RepairFiles='sfc /scannow'; SystemRepair='DISM RestoreHealth, then SFC scannow if DISM returns zero'}
function Note([string]$Message) {
    $ui.Activity.AppendText(('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'),$Message)+[Environment]::NewLine)
    if ($ui.Activity.Text.Length -gt 30000) { $ui.Activity.Text=$ui.Activity.Text.Substring($ui.Activity.Text.Length-20000) }
    $ui.Activity.ScrollToEnd(); $ui.Footer.Text=$Message
}
function Alert([string]$Message) { [void][Windows.MessageBox]::Show($win,$Message,'CrashLens',[Windows.MessageBoxButton]::OK,[Windows.MessageBoxImage]::Warning) }
function Confirm([string]$Message) { return ([Windows.MessageBox]::Show($win,$Message,'CrashLens',[Windows.MessageBoxButton]::YesNo,[Windows.MessageBoxImage]::Warning,[Windows.MessageBoxResult]::No) -eq [Windows.MessageBoxResult]::Yes) }
function Read-JsonFile([string]$Path) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
function Tail([string]$Path,[int]$Lines=25) {
    try { if (Test-Path -LiteralPath $Path -PathType Leaf) { return ((Get-Content -LiteralPath $Path -Tail $Lines -ErrorAction Stop) -join [Environment]::NewLine).Replace([string][char]0,'') } } catch {}
    return ''
}
function Format-Value($Value) { if ($null -eq $Value) { return '' }; if ($Value -is [string]) { return $Value }; if ($Value -is [ValueType]) { return [string]$Value }; return ($Value | ConvertTo-Json -Depth 6 -Compress) }
function Set-GridColumns([string]$Grid,[object[]]$Columns) {
    $table=New-Object Data.DataTable
    foreach ($col in $Columns) {
        [void]$table.Columns.Add([string]$col[0],[string]); $c=New-Object Windows.Controls.DataGridTextColumn
        $c.Header=[string]$col[1]; $c.Binding=New-Object Windows.Data.Binding([string]$col[0]); $c.Width=New-Object Windows.Controls.DataGridLength([double]$col[2]); [void]$ui[$Grid].Columns.Add($c)
    }
    [void]$table.Columns.Add('__detail',[string]); [void]$table.Columns.Add('__search',[string]); $tables[$Grid]=$table; $ui[$Grid].ItemsSource=$table.DefaultView
}
function Fill-Grid([string]$Grid,$Rows) {
    $table=$tables[$Grid]; $table.BeginLoadData(); try {
        $table.Rows.Clear()
        foreach ($item in @($Rows)) {
            if ($null -eq $item) { continue }; $row=$table.NewRow(); $search=New-Object 'System.Collections.Generic.List[string]'
            foreach ($col in $table.Columns) {
                if ($col.ColumnName.StartsWith('__')) { continue }
                $v=Format-Value $item.($col.ColumnName); $row[$col.ColumnName]=$v; $search.Add($v)
            }
            $detail=($item | ConvertTo-Json -Depth 7); $row['__detail']=$detail; $search.Add($detail); $row['__search']=$search -join ' '; [void]$table.Rows.Add($row)
        }
    } finally { $table.EndLoadData() }
}
function Filter-Grid([string]$Grid,[string]$Query) {
    # DataView uses SQL-like wildcard syntax. Quote and escape user-supplied literals.
    $safe=$Query.Replace("'","''") -replace '[\[\]\*%]', '[$&]'
    $tables[$Grid].DefaultView.RowFilter=if ($Query) { "[__search] LIKE '%$safe%'" } else { '' }
}
$signalCols=@(@('time','Time (UTC)',180),@('signal','Signal',185),@('provider','Provider',225),@('id','ID',65),@('name','Program / driver',200),@('path','Path / provenance',420))
Set-GridColumns 'FocusGrid' $signalCols; Set-GridColumns 'SignalGrid' $signalCols
Set-GridColumns 'EventGrid' @(@('time','Time (UTC)',180),@('provider','Provider',260),@('id','ID',70),@('level','Level',65),@('log','Channel',240),@('message','Message',550))
Set-GridColumns 'ProcessGrid' @(@('pid','PID',80),@('name','Process',180),@('ramMB','RAM MB',100),@('cpuSeconds','CPU seconds (total)',150),@('path','Executable path',530))
Set-GridColumns 'DriverGrid' @(@('Kind','Type',110),@('Name','Name',175),@('DisplayName','Display name',245),@('State','State',95),@('StartMode','Startup',100),@('PathName','Current path',470))
Set-GridColumns 'CoverageGrid' @(@('log','Channel',350),@('status','Status',120),@('scanned','Events',100),@('records','Total records',120),@('note','Notes',460))
$monitorCols=@(@('pid','PID',80),@('name','Process',180),@('cpuPct','CPU % (sample)',130),@('ramMB','RAM MB',100),@('path','Executable path',530))
Set-GridColumns 'MonitorGrid' $monitorCols; Set-GridColumns 'MemoryGrid' $monitorCols
Set-GridColumns 'RepairGrid' @(@('action','Action',125),@('started','Started (UTC)',180),@('status','Status',100),@('exitCode','Exit code',95),@('command','Command',365),@('stdout','Local output path',420))
Set-GridColumns 'CauseGrid' @(@('cause','Possible cause',200),@('status','Evidence status',250),@('symptom','Matches symptom',120),@('evidence','Related evidence',420),@('next','Next check',480))
Set-GridColumns 'ReliabilityGrid' @(@('time','Time (UTC)',180),@('provider','Source',220),@('id','ID',65),@('product','Product',230),@('message','Message',650))
$ui.Symptom.ItemsSource=@(Get-SymptomOptions); $ui.Symptom.SelectedIndex=0
function Refresh-Causes {
    $selected=$ui.Symptom.SelectedItem; $id=if($selected){$selected.id}else{'none'}
    $rows=@(Get-CauseMatrix $script:preview $id | Sort-Object priority,cause); Fill-Grid 'CauseGrid' $rows
}
function Update-Controls {
    $scan=$jobs.ContainsKey('scan'); $watching=$jobs.ContainsKey('watch'); $repair=$jobs.ContainsKey('repair')
    $ui.Quick.IsEnabled=(-not $scan -and -not $repair); $ui.Deep.IsEnabled=$ui.Quick.IsEnabled; $ui.Days.IsEnabled=$ui.Quick.IsEnabled; $ui.CancelScan.IsEnabled=$scan
    $ui.Watch.Content=if ($watching) {'Stop monitoring'} else {'Start monitoring'}
    $ui.Elevate.IsEnabled=(-not $admin -and -not $scan -and -not $watching -and -not $repair)
    foreach ($action in $repairActions) { $ui[$action].IsEnabled=($admin -and -not $scan -and -not $repair) }
    $ui.ReportFolder.IsEnabled=($null -ne $currentReport); $ui.FullReport.IsEnabled=($null -ne $currentReport -and (Test-Path -LiteralPath (Join-Path $currentReport 'Report.html') -PathType Leaf))
    $ui.Progress.IsIndeterminate=$scan
    if (-not $scan) { $ui.Progress.Value=0 }
}
function New-Worker([string]$Kind,[string]$Script,[string]$Arguments) {
    if ($jobs.ContainsKey($Kind)) { throw "$Kind is already running." }
    $id=[guid]::NewGuid().ToString('N'); $out=Join-Path $session "$Kind-$id.log"; $err=Join-Path $session "$Kind-$id.err.log"
    $scriptPath=Join-Path $PSScriptRoot $Script
    $line='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "'+$scriptPath+'" '+$Arguments
    $proc=Start-Process -FilePath $psExe -ArgumentList $line -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $jobs[$Kind]=@{proc=$proc;out=$out;err=$err;started=[datetime]::UtcNow;dir=$null;lastSample=$null;lastOutput='';cancelled=$false}
    Update-Controls
}
function Start-Scan([bool]$Deep) {
    if ($jobs.ContainsKey('scan') -or $jobs.ContainsKey('repair')) { return }
    $days=0; if (-not [int]::TryParse($ui.Days.Text,[ref]$days) -or $days -lt 1 -or $days -gt 90) { Alert 'Days must be an integer from 1 to 90.'; return }
    $dir=Join-Path $reports ((Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $argsLine='-NoOpen -Days '+$days+' -OutputDirectory "'+$dir+'"'; if ($Deep) { $argsLine+=' -AllLevels -PerLog 1500 -TotalLimit 50000' }
    New-Worker 'scan' 'CrashLens.ps1' $argsLine; $jobs.scan.dir=$dir
    $ui.ScanState.Text='Scanning Windows event channels and current system inventory...'; Note ('Started '+$(if ($Deep) {'deep'} else {'standard'})+' scan. Previous report remains visible until completion.')
}
function Stop-Worker([string]$Kind) {
    if (-not $jobs.ContainsKey($Kind)) { return }; if ($Kind -eq 'repair') { throw 'Repair processes cannot be cancelled by the dashboard.' }
    $j=$jobs[$Kind]; $j.cancelled=$true; if (-not $j.proc.HasExited) { $j.proc.Kill() }; Note "$Kind cancellation requested."
}
function Read-RepairHistory {
    if (-not (Test-Path -LiteralPath $repairDir)) { return }
    $rows=New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in @(Get-ChildItem -LiteralPath $repairDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 100)) {
        try { $rows.Add((Read-JsonFile $file.FullName)) } catch {}
    }
    Fill-Grid 'RepairGrid' $rows.ToArray()
}
function Load-Report([string]$Dir) {
    $html=Join-Path $Dir 'Report.html'; $json=Join-Path $Dir 'Report.json'; $previewFile=Join-Path $Dir 'Preview.json'
    if (-not (Test-Path -LiteralPath $json -PathType Leaf)) { throw 'Raw report file is missing.' }
    $script:currentReport=$Dir; Update-Controls
    if (-not (Test-Path -LiteralPath $previewFile -PathType Leaf)) {
        $script:preview=$null; $script:adviceText='Native preview unavailable. Open the report folder or HTML report.'
        foreach ($grid in @('FocusGrid','SignalGrid','EventGrid','ProcessGrid','CoverageGrid','ReliabilityGrid','DriverGrid')) { Fill-Grid $grid @() }
        $ui.Stats.Text='Raw report saved; preview unavailable.'; $ui.Anchor.Text='No native incident analysis'; $ui.CoverageText.Text='See saved report for coverage.'; $ui.HardwareDetail.Text=''; $ui.Advice.Text=$adviceText; Refresh-Causes
        $ui.ScanState.Text=$adviceText; return
    }
    $script:preview=Read-JsonFile $previewFile
    $ui.Stats.Text="Events: $($preview.eventCount)    Channels: $($preview.channelCount)    Processes: $($preview.processCount)    Device errors: $($preview.deviceCount)    Samples: $($preview.sampleCount)"
    $ui.Anchor.Text=$preview.anchor; $ui.CoverageText.Text="Collected $($preview.generated) | From $($preview.since) | $($preview.issueCount) collection issues. Capped/disabled/error channels are not fully covered."
    $script:adviceText=($preview.steps -join "`r`n`r`n"); $ui.Advice.Text=$adviceText
    Fill-Grid 'FocusGrid' $preview.focus; Fill-Grid 'SignalGrid' $preview.signals; Fill-Grid 'EventGrid' $preview.events; Fill-Grid 'ProcessGrid' @($preview.processes | Sort-Object ramMB -Descending); Fill-Grid 'CoverageGrid' $preview.coverage
    $driverRows=@(foreach ($d in @($preview.drivers)) { [pscustomobject]@{Kind='Kernel driver';Name=$d.Name;DisplayName=$d.DisplayName;State=$d.State;StartMode=$d.StartMode;PathName=$d.PathName} }; foreach ($d in @($preview.services)) { [pscustomobject]@{Kind='Service';Name=$d.Name;DisplayName=$d.DisplayName;State=$d.State;StartMode=$d.StartMode;PathName=$d.PathName} })
    Fill-Grid 'ReliabilityGrid' $preview.reliability; $ui.HardwareDetail.Text=([ordered]@{System=$preview.system;RAM=$preview.ram;USB=$preview.usb;ChipsetAndUSBDrivers=@($preview.pnp | Where-Object {$_.DeviceName -match 'chipset|USB|SMBus|PCI Express|Host Controller'});ThermalZones=$preview.thermal;ProblemDevices=$preview.devices} | ConvertTo-Json -Depth 8); Refresh-Causes; Fill-Grid 'DriverGrid' $driverRows; $ui.ScanState.Text="Report ready | $($preview.generated) | $(if ($preview.admin) {'Administrator scan'} else {'Standard user scan; protected channels may be missing'})"; Note 'Native report updated. Full HTML contains all collected events and detailed incident correlation.'
    try {
        $statusPath=Join-Path $Dir 'ScanStatus.json'
        if (Test-Path -LiteralPath $statusPath -PathType Leaf) {
            $status=Read-JsonFile $statusPath
            if ($status.state -ne 'complete') { $ui.ScanState.Text='Partial scan: raw evidence saved. See Activity for details.'; Note ($ui.ScanState.Text+"`r`n"+$status.detail) }
        }
    } catch { Note ('Could not read scan status: '+$_.Exception.Message) }
}
function Find-LatestReport {
    if (-not (Test-Path -LiteralPath $reports)) { return $null }
    Get-ChildItem -LiteralPath $reports -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName 'Report.json') -PathType Leaf) } | Select-Object -First 1
}
function Start-Repair([string]$Action) {
    if (-not $admin -or $Action -notin $repairActions -or $jobs.ContainsKey('scan') -or $jobs.ContainsKey('repair')) { return }
    $modifies=$Action -in @('DiskScan','RestoreHealth','RepairFiles','SystemRepair')
    $message="Run $($repairLabels[$Action])?`r`n`r`n"; if ($modifies) { $message+='This can modify Windows or filesystem data. Back up important files first. DISM may contact Windows Update. Do not interrupt or reboot during repair.' } else { $message+='This is a diagnostic check; the command may take some time.' }
    if (-not (Confirm $message)) { return }
    New-Worker 'repair' 'Repair.ps1' ('-Action '+$Action+' -Confirmed'); $ui.RepairOutput.Text="Running $($repairLabels[$Action]). Do not interrupt."; Note "Repair action started: $Action"
}
function Tick-Jobs {
    foreach ($kind in @('scan','watch','repair')) {
        if (-not $jobs.ContainsKey($kind)) { continue }; $j=$jobs[$kind]
        if ($kind -eq 'scan') {
            $tail=Tail $j.out 1; if ($tail) { $ui.ScanState.Text=$tail }
        } elseif ($kind -eq 'watch') {
            try {
                $file=Get-ChildItem -LiteralPath $monitorDir -Filter "samples-*-$($j.proc.Id).jsonl" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($file -and $j.lastSample -ne $file.LastWriteTimeUtc) {
                    $line=Tail $file.FullName 1; if ($line) { $sample=$line | ConvertFrom-Json -ErrorAction Stop; $ui.MonitorState.Text="Sample: $($sample.time) | $($sample.processCount) processes | Free RAM: $($sample.freeRamMB) / $($sample.totalRamMB) MB | CPU below is sampled, not cumulative."; Fill-Grid 'MonitorGrid' $sample.topCpu; Fill-Grid 'MemoryGrid' $sample.topRam; $j.lastSample=$file.LastWriteTimeUtc }
                }
            } catch { }
        } elseif ($kind -eq 'repair') {
            $latest=$null
            if (Test-Path -LiteralPath $repairDir) { $latest=Get-ChildItem -LiteralPath $repairDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }
            $native=''; if ($latest) { try { $r=Read-JsonFile $latest.FullName; if ($r.runnerPid -eq $j.proc.Id) { $native=(Tail $r.stdout 35)+"`r`n"+(Tail $r.stderr 10) } } catch {} }
            $output=(Tail $j.out 25)+"`r`n"+$native+"`r`n"+(Tail $j.err 10)
            if ($output.Trim() -and $output -ne $j.lastOutput) { $ui.RepairOutput.Text=$output; $ui.RepairOutput.ScrollToEnd(); $j.lastOutput=$output }
        }
        if (-not $j.proc.HasExited) { continue }
        $j.proc.WaitForExit(); $code=$j.proc.ExitCode; $jobs.Remove($kind); $j.proc.Dispose()
        if ($kind -eq 'scan') {
            $status=$null; $statusPath=Join-Path $j.dir 'ScanStatus.json'
            try { if (Test-Path -LiteralPath $statusPath -PathType Leaf) { $status=Read-JsonFile $statusPath } } catch {}
            $stderr=Tail $j.err 35; $stdout=Tail $j.out 15
            if ($j.cancelled) { $ui.ScanState.Text='Scan cancelled; previous report retained.'; Note $ui.ScanState.Text }
            elseif (Test-Path -LiteralPath (Join-Path $j.dir 'Report.json') -PathType Leaf) {
                try {
                    Load-Report $j.dir
                    if ($code -ne 0 -or $status.state -in @('partial','failed')) {
                        $ui.ScanState.Text='Partial scan: raw data saved. See Activity for details.'
                        Note ($ui.ScanState.Text+"`r`n"+$status.detail+"`r`n"+$stderr+"`r`nLog: "+$j.err)
                    }
                } catch { $ui.ScanState.Text='Report load error: '+$_.Exception.Message; Note ($ui.ScanState.Text+"`r`n"+$_.ScriptStackTrace); $ui.Tabs.SelectedIndex=$ui.Tabs.Items.Count-1 }
            } else {
                $detail=if ($status.detail) {$status.detail} elseif ($stderr) {$stderr} elseif ($stdout) {$stdout} else {'No worker output. Check local logs and permissions.'}
                $ui.ScanState.Text="Scan failed (exit $code; stage: $($status.stage)). See Activity."
                Note ($ui.ScanState.Text+"`r`n"+$detail+"`r`n--- stderr ---`r`n"+$stderr+"`r`n--- stdout ---`r`n"+$stdout+"`r`nLog: "+$j.err)
                $ui.Tabs.SelectedIndex=$ui.Tabs.Items.Count-1
            }
        } elseif ($kind -eq 'watch') { $ui.MonitorState.Text=if ($j.cancelled -or $code -eq 0) {'Monitoring stopped. Saved samples will be included in the next scan.'} else {"Monitor failed (exit $code). See Activity."}; Note ($ui.MonitorState.Text+' '+(Tail $j.err 10)) }
        else { Read-RepairHistory; $ui.RepairOutput.AppendText("`r`nWorker exit: $code. Read native output; completion is not proof that the crash was repaired."); Note "Repair finished (worker exit $code). Rescan to compare system state." }
        Update-Controls
    }
}
function Guard([scriptblock]$Body) { try { & $Body } catch { Note $_.Exception.Message; Alert $_.Exception.Message; Update-Controls } }
$ui.Privilege.Text=if ($admin) {'Administrator'} else {'Standard user'}
$ui.RepairHint.Text=if ($admin) {'Back up important files before repair. Every action requires confirmation. No automatic repair or restart.'} else {'Repairs are disabled in standard-user mode. Restart as administrator when ready.'}
$ui.Quick.Add_Click({ Guard { Start-Scan $false } }); $ui.Deep.Add_Click({ Guard { Start-Scan $true } })
$ui.CancelScan.Add_Click({ Guard { if (Confirm 'Cancel the running scan? The previous report will remain available.') { Stop-Worker 'scan' } } })
$ui.Watch.Add_Click({ Guard { if ($jobs.ContainsKey('watch')) { Stop-Worker 'watch' } else { New-Worker 'watch' 'CrashLens.ps1' '-Watch -Interval 10 -WatchMinutes 480'; $ui.MonitorState.Text='Waiting for the first sample. Monitoring ends after 8 hours or when stopped.'; $ui.Tabs.SelectedIndex=6; Note 'Started local process monitoring (10-second interval, up to 8 hours).' } } })
$ui.FullReport.Add_Click({ Guard { if ($currentReport) { Invoke-Item -LiteralPath (Join-Path $currentReport 'Report.html') } } })
$ui.ReportFolder.Add_Click({ Guard { if ($currentReport) { Invoke-Item -LiteralPath $currentReport } } })
$ui.Elevate.Add_Click({ Guard { if ($admin -or $jobs.Count) { return }; $argsLine='-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "'+(Join-Path $PSScriptRoot 'App.ps1')+'" -NoAutoScan'; Start-Process -FilePath $psExe -ArgumentList $argsLine -Verb RunAs; $win.Close() } })
foreach ($action in $repairActions) { $ui[$action].Tag=$action; $ui[$action].Add_Click({ param($sender,$e) $chosen=[string]$sender.Tag; Guard { Start-Repair $chosen } }) }
foreach ($pair in @(@('SignalFilter','SignalGrid'),@('EventFilter','EventGrid'),@('ProcessFilter','ProcessGrid'),@('DriverFilter','DriverGrid'))) { $ui[$pair[0]].Tag=$pair[1]; $ui[$pair[0]].Add_TextChanged({ param($sender,$e) try { Filter-Grid ([string]$sender.Tag) $sender.Text } catch { Note ('Filter error: '+$_.Exception.Message) } }) }
foreach ($pair in @(@('FocusGrid','Advice'),@('SignalGrid','SignalDetail'),@('EventGrid','EventDetail'),@('CauseGrid','CauseDetail'),@('ReliabilityGrid','ReliabilityDetail'))) { $ui[$pair[0]].Tag=$pair[1]; $ui[$pair[0]].Add_SelectionChanged({ param($sender,$e) $target=$ui[[string]$sender.Tag]; if ($null -ne $sender.SelectedItem) { $target.Text=if ($sender.Tag -eq 'Advice') { $adviceText+"`r`n`r`nSELECTED EVENT`r`n"+[string]$sender.SelectedItem['__detail'] } else { [string]$sender.SelectedItem['__detail'] } } elseif ($sender.Tag -eq 'Advice') { $target.Text=$adviceText } }) }
$ui.RefreshTriage.Add_Click({ Guard { Refresh-Causes } }); $ui.Symptom.Add_SelectionChanged({ Guard { Refresh-Causes } }); Refresh-Causes
$timer=New-Object Windows.Threading.DispatcherTimer; $timer.Interval=[TimeSpan]::FromSeconds(2); $timer.Add_Tick({ try { Tick-Jobs } catch { Note ('Worker update error: '+$_.Exception.Message) } })
$win.Add_Closing({ param($sender,$e)
    if ($jobs.ContainsKey('repair')) { $e.Cancel=$true; Alert 'A repair is running. Wait for it to finish before closing CrashLens.'; return }
    if ($jobs.Count -gt 0) { if (-not (Confirm 'Close CrashLens and stop the scan/monitor? Saved samples remain on disk.')) { $e.Cancel=$true; return }; try { foreach ($kind in @('scan','watch')) { Stop-Worker $kind } } catch { $e.Cancel=$true; Alert $_.Exception.Message; return } }
    $timer.Stop()
})
if ($SmokeTest) { Write-Output 'CrashLens XAML loaded and controls initialized.'; $win.Close(); exit 0 }
$win.Add_ContentRendered({
    if ($script:initialized) { return }; $script:initialized=$true
    Guard { $latest=Find-LatestReport; if ($latest) { Load-Report $latest.FullName }; Read-RepairHistory; if (-not $latest -and -not $NoAutoScan) { Start-Scan $false } }
})
Update-Controls; $timer.Start(); [void]$win.ShowDialog()

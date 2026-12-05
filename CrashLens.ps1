#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateRange(1,90)][int]$Days = 7,
    [ValidateRange(20,5000)][int]$PerLog = 500,
    [ValidateRange(100,100000)][int]$TotalLimit = 25000,
    [switch]$AllLevels,
    [switch]$Watch,
    [ValidateRange(5,120)][int]$Interval = 10,
    [ValidateRange(1,1440)][int]$WatchMinutes = 480,
    [string]$OutputDirectory,
    [switch]$NoOpen
)
$ErrorActionPreference = 'Stop'
if ($NoOpen -or $Watch) { $ProgressPreference='SilentlyContinue' }
if ($env:OS -ne 'Windows_NT') { throw 'CrashLens requires Windows.' }
$root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CrashLens'
$watchDir = Join-Path $root 'Monitor'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$issues = New-Object 'System.Collections.Generic.List[object]'
$script:scanStage='initialization'; $script:scanStatusPath=$null
function Save-TextFile([string]$Path,[string]$Text) {
    [IO.File]::WriteAllText(($Path+'.tmp'),$Text,$utf8)
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace(($Path+'.tmp'),$Path,$null) } else { [IO.File]::Move(($Path+'.tmp'),$Path) }
}
function Set-ScanStatus([string]$Stage,[string]$State='running',[string]$Detail='') {
    $script:scanStage=$Stage
    if ($script:scanStatusPath) {
        try { Save-TextFile $script:scanStatusPath (ConvertTo-Json -InputObject ([ordered]@{stage=$Stage;state=$State;detail=$Detail;time=[datetime]::UtcNow.ToString('o')}) -Compress) } catch { [Console]::Error.WriteLine('Status write failed: '+$_.Exception.Message) }
    }
    [Console]::WriteLine(('{0}: {1}' -f $State,$Stage))
}
trap {
    $failure=$_
    $detail='{0}: {1} (line {2}; {3})' -f $script:scanStage,$failure.Exception.Message,$failure.InvocationInfo.ScriptLineNumber,$failure.FullyQualifiedErrorId
    [Console]::Error.WriteLine($detail)
    Set-ScanStatus $script:scanStage 'failed' $detail
    exit 1
}
function Add-Issue($source,$message) { $issues.Add([pscustomobject]@{source=$source; message=[string]$message}) }
function Iso($value) { if ($null -ne $value) { try { ([datetime]$value).ToUniversalTime().ToString('o') } catch { $null } } }
function Short($value,[int]$limit=8000) { if ($null -eq $value) { return '' }; $s=[string]$value; if ($s.Length -gt $limit) { return ($s.Substring(0,$limit)+' [truncated]') }; $s }
function Get-ProcSnapshot {
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        try {
            $start=$null; $path=$null; $cpu=$null
            try { $start=Iso $p.StartTime } catch {}
            try { $path=$p.Path } catch {}
            try { if ($null -ne $p.CPU) { $cpu=[math]::Round($p.CPU,3) } } catch {}
            [pscustomobject]@{pid=$p.Id; name=$p.ProcessName; start=$start; path=$path; cpuSeconds=$cpu; ramMB=[math]::Round($p.WorkingSet64/1MB,1); privateMB=[math]::Round($p.PrivateMemorySize64/1MB,1)}
        } catch { Add-Issue 'Process snapshot' ('PID '+$p.Id+': '+$_.Exception.Message) }
        finally { try { $p.Dispose() } catch {} }
    }
}
if ($Watch) {
    New-Item -ItemType Directory -Path $watchDir -Force | Out-Null
    $file=Join-Path $watchDir ('samples-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+$PID+'.jsonl')
    $prev=@{}; $previousTime=$null; $clock=[Diagnostics.Stopwatch]::StartNew()
    $cores=[Math]::Max(1,[Environment]::ProcessorCount)
    Write-Host "Recording every $Interval seconds to $file (Ctrl+C stops). No service is installed."
    while ($clock.Elapsed.TotalMinutes -lt $WatchMinutes) {
        $now=[datetime]::UtcNow; $current=@{}; $rows=@(Get-ProcSnapshot); $rank=@()
        $elapsed=if ($null -ne $previousTime) { ($now-$previousTime).TotalSeconds } else { 0 }
        foreach ($p in $rows) {
            $key=[string]$p.pid+'|'+$p.start; $cpu=$null
            if ($p.start -and $elapsed -gt 0 -and $prev.ContainsKey($key) -and $null -ne $p.cpuSeconds -and $null -ne $prev[$key]) {
                $delta=$p.cpuSeconds-$prev[$key]
                if ($delta -ge 0) { $cpu=[math]::Round([math]::Min(100,100*$delta/$elapsed/$cores),2) }
            }
            $current[$key]=$p.cpuSeconds
            $rank += [pscustomobject]@{pid=$p.pid; name=$p.name; path=$p.path; cpuPct=$cpu; ramMB=$p.ramMB}
        }
        $free=$null; $total=$null
        try { $os=Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 5; $free=[math]::Round($os.FreePhysicalMemory/1024,1); $total=[math]::Round($os.TotalVisibleMemorySize/1024,1) } catch {}
        $sample=[ordered]@{time=(Iso $now); processCount=$rows.Count; freeRamMB=$free; totalRamMB=$total; topCpu=@($rank | Where-Object {$null -ne $_.cpuPct} | Sort-Object cpuPct -Descending | Select-Object -First 15); topRam=@($rank | Sort-Object ramMB -Descending | Select-Object -First 15)}
        [IO.File]::AppendAllText($file,($sample | ConvertTo-Json -Depth 5 -Compress)+[Environment]::NewLine,$utf8)
        $prev=$current; $previousTime=$now; $issues.Clear()
        Write-Host ('{0} | {1} processes | free RAM {2} MB' -f (Get-Date -Format HH:mm:ss),$rows.Count,$free)
        Start-Sleep -Seconds $Interval
    }
    return
}
if (-not $OutputDirectory) { $OutputDirectory=Join-Path (Join-Path $root 'Reports') ((Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+$PID) }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$OutputDirectory=(Resolve-Path -LiteralPath $OutputDirectory).Path
$script:scanStatusPath=Join-Path $OutputDirectory 'ScanStatus.json'
Set-ScanStatus 'inventory'
$scanStart=Get-Date; $since=$scanStart.AddDays(-$Days)
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$principal=New-Object Security.Principal.WindowsPrincipal($identity)
$admin=$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
function Read-Cim($class,$properties) {
    try {
        Get-CimInstance -ClassName $class -OperationTimeoutSec 25 -ErrorAction Stop | ForEach-Object {
            $instance=$_; $record=[ordered]@{}
            foreach ($property in $properties) {
                try { $value=$instance.$property; if ($value -is [datetime]) { $value=Iso $value }; $record[$property]=$value } catch { $record[$property]=$null; Add-Issue $class ($property+': '+$_.Exception.Message) }
            }
            [pscustomobject]$record
        }
    } catch { Add-Issue $class $_.Exception.Message }
}
function Convert-Event($e) {
    $data=[ordered]@{}; $values=@(); $shutdown=$null; $message=''; $messageError=$false
    try { $message=Short $e.Message; if (-not $message) {$messageError=$true} } catch { $messageError=$true }
    try {
        [xml]$xml=$e.ToXml(); $i=0
        foreach ($n in $xml.SelectNodes("//*[local-name()='EventData']/*[local-name()='Data']")) {
            $key=$n.GetAttribute('Name'); if (-not $key) {$key='param'+$i}; if ($data.Contains($key)) {$key=$key+'_'+$i}
            $v=Short $n.InnerText 2000; $data[$key]=$v; $values+= $v; $i++
        }
        foreach ($n in $xml.SelectNodes("//*[local-name()='UserData']//*[not(*)]")) {
            $key=$n.LocalName; if ($data.Contains($key)) {$key=$key+'_'+$i}; $data[$key]=Short $n.InnerText 2000; $i++
        }
    } catch { Add-Issue 'Event XML' ($e.LogName+'/'+$e.RecordId+': '+$_.Exception.Message) }
    if ($e.Id -eq 6008 -and $e.ProviderName -eq 'EventLog' -and $values.Count -ge 2) {
        $raw=($values[1]+' '+$values[0]) -replace '[\u200e\u200f\u202a-\u202e]',''
        $parsed=[datetime]::MinValue
        if ([datetime]::TryParse($raw,[Globalization.CultureInfo]::CurrentCulture,[Globalization.DateTimeStyles]::AssumeLocal,[ref]$parsed)) {
            if ($parsed -le $e.TimeCreated -and $parsed -ge $e.TimeCreated.AddDays(-7)) { $shutdown=Iso $parsed }
        }
    }
    [pscustomobject]@{time=(Iso $e.TimeCreated); log=$e.LogName; provider=$e.ProviderName; id=$e.Id; level=$e.Level; record=[string]$e.RecordId; message=$message; messageUnavailable=$messageError; data=$data; shutdownTime=$shutdown}
}
Write-Host 'Collecting current processes, drivers, services and system inventory...'
$processes=@(Get-ProcSnapshot)
$services=@(Read-Cim Win32_Service @('Name','DisplayName','State','StartMode','ProcessId','ExitCode','PathName'))
$kernelDrivers=@(Read-Cim Win32_SystemDriver @('Name','DisplayName','State','StartMode','ExitCode','PathName'))
$drivers=@(Read-Cim Win32_PnPSignedDriver @('DeviceName','DeviceID','DriverVersion','DriverDate','DriverProviderName','Manufacturer','InfName','IsSigned'))
$devices=@(Read-Cim Win32_PnPEntity @('Name','PNPDeviceID','ConfigManagerErrorCode','Status','Service') | Where-Object {$null -ne $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -ne 0})
$system=[ordered]@{
    os=@(Read-Cim Win32_OperatingSystem @('Caption','Version','BuildNumber','LastBootUpTime','TotalVisibleMemorySize','FreePhysicalMemory'))
    cpu=@(Read-Cim Win32_Processor @('Name','NumberOfCores','NumberOfLogicalProcessors'))
    gpu=@(Read-Cim Win32_VideoController @('Name','DriverVersion','DriverDate','Status','PNPDeviceID'))
    disks=@(Read-Cim Win32_DiskDrive @('Model','InterfaceType','Size','Status'))
    bios=@(Read-Cim Win32_BIOS @('Manufacturer','SMBIOSBIOSVersion','ReleaseDate'))
    updates=@(Read-Cim Win32_QuickFixEngineering @('HotFixID','Description','InstalledOn'))
}
$usb=@(Read-Cim Win32_USBController @('Name','PNPDeviceID','Status','ConfigManagerErrorCode'))
$ram=@(Read-Cim Win32_PhysicalMemory @('Manufacturer','PartNumber','Capacity','Speed','ConfiguredClockSpeed','DeviceLocator'))
$system.board=@(Read-Cim Win32_BaseBoard @('Manufacturer','Product','Version'))
$thermal=@()
try { $thermal=@(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -OperationTimeoutSec 5 -ErrorAction Stop | Where-Object { $_.CurrentTemperature -gt 0 } | ForEach-Object { [pscustomobject]@{zone=$_.InstanceName; celsius=[math]::Round($_.CurrentTemperature/10-273.15,1); source='ACPI thermal zone (not CPU/GPU package)'} }) } catch { Add-Issue 'ACPI thermal zones' $_.Exception.Message }
$reliability=@()
try {
    $dmtf=[Management.ManagementDateTimeConverter]::ToDmtfDateTime($since)
    $reliability=@(Get-CimInstance Win32_ReliabilityRecords -Filter "TimeGenerated >= '$dmtf'" -OperationTimeoutSec 30 | Sort-Object TimeGenerated -Descending | Select-Object -First 1000 | ForEach-Object { [pscustomobject]@{time=(Iso $_.TimeGenerated); provider=$_.SourceName; id=$_.EventIdentifier; product=$_.ProductName; message=(Short $_.Message)} })
} catch { Add-Issue 'Reliability history' $_.Exception.Message }
$dumps=@()
foreach ($location in @((Join-Path $env:windir 'Minidump'),(Join-Path $env:windir 'LiveKernelReports'),(Join-Path $env:windir 'MEMORY.DMP'))) {
    try { if (Test-Path -LiteralPath $location -ErrorAction Stop) { $items=if (Test-Path -LiteralPath $location -PathType Leaf) { Get-Item -LiteralPath $location } else { Get-ChildItem -LiteralPath $location -Filter '*.dmp' -File -Recurse -ErrorAction Stop }; $dumps+=@($items | Select-Object -First 200 | ForEach-Object {[pscustomobject]@{path=$_.FullName; time=(Iso $_.LastWriteTime); sizeMB=[math]::Round($_.Length/1MB,2)}}) } } catch { Add-Issue 'Dump inventory' ($location+': '+$_.Exception.Message) }
}
Set-ScanStatus 'event channels'
$logs=@(); $enumerationErrors=@()
try { $logs=@(Get-WinEvent -ListLog * -Force -ErrorAction SilentlyContinue -ErrorVariable +enumerationErrors) } catch { Add-Issue 'Log enumeration' $_.Exception.Message }
foreach ($err in $enumerationErrors) { Add-Issue 'Log enumeration' $err.Exception.Message }
$logs=@($logs | Sort-Object @{Expression={switch ($_.LogName) {'System' {0}; 'Application' {1}; default {2}}}},LogName)
$events=New-Object 'System.Collections.Generic.List[object]'; $coverage=New-Object 'System.Collections.Generic.List[object]'
$startUtc=$since.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); $endUtc=$scanStart.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
foreach ($log in $logs) {
    $name=$log.LogName; $status='scanned'; $note=''; $read=0; $recordErrors=0
    $enabled=$null; $logType=''; $recordCount=$null
    try { $enabled=$log.IsEnabled; $logType=[string]$log.LogType } catch { Add-Issue $name $_.Exception.Message }
    try { $recordCount=$log.RecordCount } catch { Add-Issue $name ('Record count unavailable: '+$_.Exception.Message) }
    if ($coverage.Count % 25 -eq 0) { Write-Host ('Channels {0}/{1} | Events {2} | {3}' -f $coverage.Count,$logs.Count,$events.Count,$name) }
    $oldest=($logType -in @('Analytical','Analytic','Debug'))
    if ($null -eq $enabled) { $status='error'; $note='Channel metadata unavailable.' }
    elseif (-not $enabled) { $status='disabled'; $note='Not enabled; not changed.' }
    elseif ($events.Count -ge $TotalLimit) { $status='global-limit'; $note='Skipped after global event limit.' }
    else {
        $limit=[math]::Min($PerLog,$TotalLimit-$events.Count)
        $time="TimeCreated[@SystemTime >= '$startUtc' and @SystemTime <= '$endUtc']"
        $predicate='(Level=1 or Level=2 or Level=3)'
        if ($name -eq 'System') { $predicate='(Level=1 or Level=2 or Level=3 or EventID=12 or EventID=13 or EventID=17 or EventID=18 or EventID=19 or EventID=37 or EventID=86 or EventID=41 or EventID=1001 or EventID=1074 or EventID=6005 or EventID=6006 or EventID=6008 or EventID=7045)' }
        elseif ($name -eq 'Application') { $predicate='(Level=1 or Level=2 or Level=3 or EventID=1000 or EventID=1001 or EventID=1002)' }
        elseif ($name -like '*WindowsUpdateClient*') { $predicate='(Level=1 or Level=2 or Level=3 or EventID=19 or EventID=20 or EventID=43)' }
        $xpath=if ($AllLevels) { "*[System[$time]]" } else { "*[System[$time and $predicate]]" }
        Write-Progress -Activity 'Reading Windows Event Logs' -Status "$name ($($events.Count) events)" -PercentComplete ([math]::Min(100,[int](100*$coverage.Count/[math]::Max(1,$logs.Count))))
        try {
            $argsLog=@{LogName=$name;FilterXPath=$xpath;MaxEvents=($limit+1);ErrorAction='Stop'}
            if ($oldest) {$argsLog.Oldest=$true; $argsLog.Force=$true}
            Get-WinEvent @argsLog | ForEach-Object {
                $record=$_
                try { if ($read -lt $limit) { $events.Add((Convert-Event $record)); $read++ } else { $status='capped'; $note="More than $limit matching events; only $(if($oldest){'oldest'}else{'newest'}) retained." } }
                catch { $recordErrors++; Add-Issue $name ('Event conversion: '+$_.Exception.Message) }
                finally { try { $record.Dispose() } catch {} }
            }
            if ($read -eq 0) {$status='empty'}
        } catch {
            if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { $status='empty' } else { $status='error'; $note=$_.Exception.Message; Add-Issue $name $note }
        }
    }
    if ($recordErrors -gt 0) { if ($status -in @('scanned','empty')) { $status='partial' }; $note=($note+' '+$recordErrors+' event records could not be converted.').Trim() }
    $coverage.Add([pscustomobject]@{log=$name; enabled=$enabled; type=$logType; records=$recordCount; scanned=$read; status=$status; note=$note})
}
Write-Progress -Activity 'Reading Windows Event Logs' -Completed
Set-ScanStatus 'monitor and repair history'
$samples=New-Object 'System.Collections.Generic.List[object]'
try {
    if (Test-Path -LiteralPath $watchDir) {
        foreach ($f in (Get-ChildItem -LiteralPath $watchDir -Filter 'samples-*.jsonl' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 5)) {
            # Stream input; retain up to 20,000 samples across the latest five sessions.
            $stream=[IO.File]::Open($f.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
            $reader=New-Object IO.StreamReader($stream,$utf8)
            try { while (-not $reader.EndOfStream) {
                $line=$reader.ReadLine()
                if ($samples.Count -ge 20000) { break }
                try { $s=$line | ConvertFrom-Json; if ([datetime]$s.time -ge $since.ToUniversalTime()) { $samples.Add($s) } } catch { Add-Issue 'Monitor sample' ('Unreadable sample in '+$f.Name) }
            } } finally { $reader.Dispose(); $stream.Dispose() }
        }
    }
} catch { Add-Issue 'Monitor history' $_.Exception.Message }
$repairs=@()
try {
    $repairDir=Join-Path $root 'Repairs'
    if (Test-Path -LiteralPath $repairDir) {
        foreach ($f in (Get-ChildItem -LiteralPath $repairDir -Filter '*.json' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 100)) {
            try { $repairs+=@(Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json) } catch { Add-Issue 'Repair history' $f.Name }
        }
    }
} catch { Add-Issue 'Repair history' $_.Exception.Message }
$report=[ordered]@{windowsDirectory=$env:windir; repairs=$repairs;version='0.3.2'; generated=(Iso (Get-Date)); scanStart=(Iso $scanStart); since=(Iso $since); admin=$admin; allLevels=[bool]$AllLevels; perLog=$PerLog; totalLimit=$TotalLimit; system=$system;usb=$usb;ram=$ram;thermal=$thermal; events=$events.ToArray(); coverage=$coverage.ToArray(); issues=$issues.ToArray(); processes=$processes; services=$services; kernelDrivers=$kernelDrivers; drivers=$drivers; devices=$devices; reliability=$reliability; dumps=$dumps; samples=$samples.ToArray()}
# Commit the collected data before optional analysis and rendering. A preview
# or HTML failure must never discard the evidence already collected.
Set-ScanStatus 'saving raw report'
$jsonPath=Join-Path $OutputDirectory 'Report.json'
$json=ConvertTo-Json -InputObject $report -Depth 10 -Compress
Save-TextFile $jsonPath $json
$warnings=New-Object 'System.Collections.Generic.List[string]'
$previewPath=Join-Path $OutputDirectory 'Preview.json'
Set-ScanStatus 'native dashboard analysis'
try {
    . (Join-Path $PSScriptRoot 'Triage.ps1')
    $preview=Get-NativePreview ([pscustomobject]$report)
    Save-TextFile $previewPath (ConvertTo-Json -InputObject $preview -Depth 10 -Compress)
} catch {
    $detail='Native analysis: {0} (line {1})' -f $_.Exception.Message,$_.InvocationInfo.ScriptLineNumber
    $warnings.Add($detail); Add-Issue 'Native analysis' $detail; [Console]::Error.WriteLine($detail)
    try {
        $report.issues=$issues.ToArray()
        $preview=Get-BasicPreview ([pscustomobject]$report) $detail
        Save-TextFile $previewPath (ConvertTo-Json -InputObject $preview -Depth 10 -Compress)
    } catch { $detail='Basic preview: '+$_.Exception.Message; $warnings.Add($detail); Add-Issue 'Basic preview' $detail; [Console]::Error.WriteLine($detail) }
}
$htmlPath=Join-Path $OutputDirectory 'Report.html'
Set-ScanStatus 'HTML report export'
try {
    $template=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'dashboard.html'))
    $engine=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'engine.js'))
    $ui=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'dashboard.js'))
    $base64=[Convert]::ToBase64String($utf8.GetBytes($json))
    $html=$template.Replace('/*__ENGINE__*/',$engine).Replace('/*__UI__*/',$ui).Replace('__REPORT_BASE64__',$base64)
    Save-TextFile $htmlPath $html
} catch { $detail='HTML export: '+$_.Exception.Message; $warnings.Add($detail); [Console]::Error.WriteLine($detail) }
if (-not ($coverage.ToArray() | Where-Object { $_.status -in @('scanned','empty','capped','partial') } | Select-Object -First 1)) { $warnings.Add('No event channel could be read. Check permissions and coverage.') }
if ($warnings.Count -gt 0) { Set-ScanStatus 'report saved' 'partial' ($warnings -join "`r`n") } else { Set-ScanStatus 'report saved' 'complete' }
Write-Host "Raw data: $jsonPath"; Write-Host "Events: $($events.Count) | Channels: $($coverage.Count) | Issues: $($issues.Count)"
if (-not $NoOpen -and (Test-Path -LiteralPath $htmlPath -PathType Leaf)) { Invoke-Item -LiteralPath $htmlPath }

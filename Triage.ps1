# Native dashboard preview: structured events, not definitive root cause analysis.
function Get-Field($Event,[string[]]$Names) {
    if ($null -eq $Event.data) { return '' }
    foreach ($name in $Names) {
        if ($Event.data -is [Collections.IDictionary] -and $Event.data.Contains($name) -and $Event.data[$name]) { return [string]$Event.data[$name] }
        $property=$Event.data.PSObject.Properties[$name]
        if ($null -ne $property -and $property.Value) { return [string]$property.Value }
    }
    return ''
}
function Get-Signal($Event) {
    $p=[string]$Event.provider; $id=[int]$Event.id; $level=[int]$Event.level
    if (($p -match '(^|-)kernel-power$' -and $id -eq 41) -or ($p -eq 'EventLog' -and $id -eq 6008)) { return 'Restart marker' }
    if ($p -match '(^bugcheck$|wer-systemerrorreporting$|^save dump$)' -and $id -eq 1001) { return 'Bugcheck' }
    if ($p -match 'whea-logger$') { if ($id -in 17,19) { return 'Hardware context' }; if ($level -in 1,2) { return 'Hardware / firmware' }; return 'Hardware context' }
    if ($p -eq 'Display' -and $id -eq 4101) { return 'GPU timeout' }
    if ($p -match '^(nvlddmkm|amdkmdag|amdwddmg|igfx|igdkmd64|igdkmdn64)$' -and $level -in 1,2,3) { return 'GPU driver context' }
    if ($p -eq 'Windows Error Reporting' -and $id -eq 1001 -and ((Get-Field $Event @('EventName')) -match '^LiveKernelEvent$' -or $Event.message -match 'LiveKernelEvent')) { if ((Get-Field $Event @('P1')) -match '^(0x)?(117|141)$' -or $Event.message -match '(?im)^\s*(?:P1|Code)\s*:\s*(?:0x)?(?:117|141)\b') { return 'Graphics live kernel' }; return 'Live kernel event' }
    if ($p -match '^(disk|storahci|stornvme|storport|iastor.*|ntfs|microsoft-windows-ntfs)$' -and $id -in 7,11,15,51,55,57,98,129,140,153,154,157) { return 'Storage / I/O' }
    if ($p -match '(usb|usbhub|usbxhci|ucx)' -and $level -in 1,2,3) { return 'USB / controller' }
    if (($p -match 'kernel-processor-power$' -and $id -eq 37) -or ($p -match 'kernel-power$' -and $id -eq 86)) { return 'Thermal / throttling' }
    if ($p -match '^(Microsoft-Windows-Servicing|Microsoft-Windows-CBS|Microsoft-Windows-WindowsUpdateClient)$' -and $level -in 1,2,3) { return 'Windows servicing context' }
    if ($p -eq 'Service Control Manager' -and $id -in 7000,7001,7009,7011,7023,7024,7026,7031,7034 -and (Get-Field $Event @('ServiceName','param0')) -match 'EasyAntiCheat|BattlEye|BEService|vgc|vgk|FACEIT') { return 'Anti-cheat context' }
    if ($p -eq 'Application Error' -and $id -eq 1000 -and (Get-Field $Event @('ModuleName','param3')) -match '^(dxgi|d3d11|d3d12|d3d9|vulkan-1)\.dll$') { return 'Graphics API context' }
    if ($p -eq 'Application Error' -and $id -eq 1000 -and (Get-Field $Event @('AppName','param0')) -match '^(RTSS|MSIAfterburner|obs64|Discord|GameOverlayUI|Overwolf|GameBar)\.exe$') { return 'Overlay context' }
    if ($p -match 'resource-exhaustion-detector$' -and $id -eq 2004) { return 'Memory pressure' }
    if ($p -match 'memorydiagnostics-results$' -and $level -in 1,2) { return 'Memory diagnostic' }
    if (($p -eq 'Application Error' -and $id -eq 1000) -or ($p -eq 'Application Hang' -and $id -eq 1002)) { return 'Application crash / hang' }
    if ($p -eq 'Service Control Manager' -and $id -in 7000,7001,7009,7011,7023,7024,7026,7031,7034) { return 'Service / driver context' }
    if ($p -match 'kernel-pnp$' -and $id -in 219,411) { return 'Device / driver context' }
    return ''
}
function Get-ComponentPreview($Event,$Report) {
    $p=[string]$Event.provider; $id=[int]$Event.id
    $names=New-Object 'System.Collections.Generic.List[string]'; $paths=New-Object 'System.Collections.Generic.List[string]'
    $driver=''
    if (($p -eq 'Application Error' -and $id -eq 1000) -or ($p -eq 'Application Hang' -and $id -eq 1002)) {
        $app=Get-Field $Event @('AppName','param0'); $path=Get-Field $Event @('AppPath')
        if (-not $path -and $id -eq 1000) { $path=Get-Field $Event @('param10') }
        if ($app) { $names.Add($app) }; if ($path) { $paths.Add("Event: $path") }
        if ($id -eq 1000) {
            $module=Get-Field $Event @('ModuleName','param3'); $modulePath=Get-Field $Event @('ModulePath','param11')
            if ($module) { $names.Add($module) }; if ($modulePath) { $paths.Add("Event module: $modulePath") }
        }
        if ($app -and -not $path) {
            foreach ($proc in @($Report.processes | Where-Object { $_.path -and (($_.path -split '[\\/]')[-1]) -eq $app } | Select-Object -First 5)) { $paths.Add("Current match (unverified): $($proc.path)") }
        }
    } elseif ($p -eq 'Display' -and $id -eq 4101) { $driver=Get-Field $Event @('DriverName','param0') }
    elseif ($p -eq 'Service Control Manager') { $driver=Get-Field $Event @('ServiceName','param0') }
    elseif ($p -match 'kernel-pnp$') { $driver=Get-Field $Event @('DriverName','ServiceName') }
    elseif ($p -match '^(nvlddmkm|amdkmdag|amdwddmg|igfx|igdkmd64|igdkmdn64|disk|storahci|stornvme|storport|iastor.*|ntfs)$') { $driver=$p }
    elseif ($p -eq 'Windows Error Reporting' -and $id -eq 1001 -and (Get-Field $Event @('EventName')) -match '^(APPCRASH|BEX64?|AppHang.*)$') { $name=Get-Field $Event @('P1'); if ($name) { $names.Add($name) } }
    if ($driver) {
        $names.Add($driver); $key=$driver -replace '^\\Driver\\','' -replace '\.sys$',''
        foreach ($service in @(@($Report.kernelDrivers)+@($Report.services) | Where-Object { $_.Name -eq $key -or $_.DisplayName -eq $key } | Select-Object -First 5)) {
            if ($service.PathName) { $paths.Add("Current inventory (unverified): $($service.PathName)") }
        }
    }
    [pscustomobject]@{name=($names -join '; '); path=($paths -join ' | ')}
}
function Get-PreviewRows($Report,[int]$Limit=300) {
    # Sort by timestamp; cap native preview, retain the full offline report.
    foreach ($event in @($Report.events | Sort-Object time -Descending)) {
        $signal=Get-Signal $event
        if (-not $signal) { continue }
        $component=Get-ComponentPreview $event $Report
        [pscustomobject]@{time=$event.time; signal=$signal; provider=$event.provider; id=$event.id; name=$component.name; path=$component.path; detail=$event.message; data=$event.data; shutdownTime=$event.shutdownTime}
        $Limit--; if ($Limit -le 0) { break }
    }
}
function Get-NextSteps($Rows) {
    $signals=@($Rows | ForEach-Object { $_.signal })
    $steps=New-Object 'System.Collections.Generic.List[string]'
    if ($signals -contains 'Bugcheck') { $steps.Add('BSOD: analyze the matching dump in WinDbg (!analyze -v); do not blame a driver from the stop code alone.') }
    if ($signals -contains 'GPU timeout' -or $signals -contains 'Live kernel event' -or $signals -contains 'Graphics live kernel' -or $signals -contains 'GPU driver context') { $steps.Add('Graphics/live-kernel evidence: inspect event and dump, check GPU driver version and recent updates; use monitoring to reproduce.') }
    if ($signals -contains 'Hardware / firmware' -or $signals -contains 'Hardware context') { $steps.Add('WHEA evidence: investigate the recorded hardware source, temperatures, firmware and stability. SFC cannot fix failing hardware.') }
    if ($signals -contains 'Storage / I/O') { $steps.Add('Storage evidence: back up important data; check drive health and controller. Consider CHKDSK online scan after backup.') }
    if ($signals -contains 'Memory pressure' -or $signals -contains 'Memory diagnostic') { $steps.Add('Memory evidence: inspect process usage, commit/pagefile and memory diagnostics. Monitor before reproducing.') }
    if ($signals -contains 'Application crash / hang') { $steps.Add('Application failures: inspect the event application and module paths. A faulting module alone is not proof of the cause.') }
    if ($signals -contains 'Restart marker') { $steps.Add('Unexpected reboot: Kernel-Power 41/6008 are symptoms, not proof of PSU failure. Correlate with events before the real shutdown and dumps.') }
    if ($steps.Count -eq 0) { $steps.Add('No specific diagnostic signal in the native preview. Check coverage, enable monitoring and use the full correlation report.') }
    return $steps.ToArray()
}
function Get-BasicPreview($Report,[string]$Failure) {
    [ordered]@{
        version=$Report.version;generated=$Report.generated;since=$Report.since;admin=$Report.admin;allLevels=$Report.allLevels
        eventCount=@($Report.events).Count;channelCount=@($Report.coverage).Count;issueCount=@($Report.issues).Count;processCount=@($Report.processes).Count;deviceCount=@($Report.devices).Count;sampleCount=@($Report.samples).Count
        anchor='Incident analysis unavailable; collected evidence retained.';anchorKnown=$false;focus=@();signals=@();steps=@('Native analysis failed. Inspect collected Events and Full HTML report if available.',$Failure);events=@($Report.events | Select-Object -First 500)
        processes=@($Report.processes);drivers=@($Report.kernelDrivers);pnp=@($Report.drivers);services=@($Report.services);coverage=@($Report.coverage);dumps=@($Report.dumps);repairs=@($Report.repairs);devices=@($Report.devices);issues=@($Report.issues);reliability=@($Report.reliability);system=$Report.system;usb=@($Report.usb);ram=@($Report.ram);thermal=@($Report.thermal)
    }
}
function Get-EventTime($Value) {
    $parsed=[datetimeoffset]::MinValue
    if ($null -ne $Value -and [datetimeoffset]::TryParse([string]$Value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$parsed)) { return $parsed.UtcDateTime }
    return $null
}
function Get-NativePreview($Report) {
    $all=@($Report.events | Sort-Object time -Descending)
    $markers=@($all | Where-Object { (Get-EventTime $_.time) -and (Get-Signal $_) -in @('Restart marker','Bugcheck','Application crash / hang','Live kernel event','Graphics live kernel','Graphics API context','Overlay context') })
    $latestSystem=$markers | Where-Object { (Get-Signal $_) -in @('Restart marker','Bugcheck') } | Select-Object -First 1
    $marker=$markers | Select-Object -First 1
    $latestSystem=if ($marker -and (Get-Signal $marker) -in @('Restart marker','Bugcheck')) { $marker } else { $null }
    $focus=@(); $anchorKnown=$false; $anchorLabel='No recorded incident in collected events.'
    if ($marker) {
        $anchor=Get-EventTime $marker.time; $anchorKnown=(-not $latestSystem); $anchorLabel="Latest recorded application/live incident: $($marker.time) (event report time)"
        if ($latestSystem) {
            $shutdown=$markers | Where-Object { $_.provider -eq 'EventLog' -and $_.id -eq 6008 -and (Get-EventTime $_.shutdownTime) -and [math]::Abs(((Get-EventTime $_.time)-$anchor).TotalMinutes) -le 5 } | Select-Object -First 1
            if ($shutdown) { $anchorKnown=$true; $anchor=Get-EventTime $shutdown.shutdownTime; $anchorLabel="Latest system incident: $($shutdown.shutdownTime) (reported shutdown time)" }
            else { $anchorLabel="Latest system restart marker: $($marker.time). Actual crash time unknown; nearby events may be post-boot." }
        }
        $near=@($all | Where-Object { $stamp=Get-EventTime $_.time; $null -ne $stamp -and $stamp -ge $anchor.AddMinutes(-30) -and $stamp -le $anchor.AddMinutes(2) })
        $focusReport=[pscustomobject]@{events=@($marker)+$near;processes=$Report.processes;kernelDrivers=$Report.kernelDrivers;services=$Report.services}
        $focus=@(Get-PreviewRows $focusReport 100 | Sort-Object provider,id,time -Unique | Sort-Object time -Descending)
    }
    $recent=@(Get-PreviewRows $Report 300)
    # Reliability message layouts vary by locale. Only explicit LiveKernelEvent and code fields qualify.
    $reliabilitySignals=@(foreach($rec in @($Report.reliability)) {
        if($rec -and $rec.provider -match '^(Windows Error Reporting|Microsoft-Windows-WER.*)$' -and $rec.message -match '(?i)LiveKernelEvent' -and $rec.message -match '(?im)^\s*(?:P1|Code)\s*:\s*(?:0x)?(?:117|141)\b') {
            [pscustomobject]@{time=$rec.time;signal='Graphics live kernel';provider=('Reliability: '+$rec.provider);id=$rec.id;name=$rec.product;path='';detail=$rec.message;data=$null;shutdownTime=$null}
        }
    })
    $recent=@(@($recent)+@($reliabilitySignals) | Sort-Object time -Descending | Select-Object -First 300)
    [ordered]@{
        version=$Report.version;generated=$Report.generated;since=$Report.since;admin=$Report.admin;allLevels=$Report.allLevels
        eventCount=@($Report.events).Count;channelCount=@($Report.coverage).Count;issueCount=@($Report.issues).Count;processCount=@($Report.processes).Count;deviceCount=@($Report.devices).Count;sampleCount=@($Report.samples).Count
        anchor=$anchorLabel;anchorKnown=$anchorKnown;focus=$focus;signals=$recent;steps=@(Get-NextSteps $focus);events=@($all | Select-Object -First 500)
        processes=@($Report.processes);drivers=@($Report.kernelDrivers);pnp=@($Report.drivers);services=@($Report.services);coverage=@($Report.coverage);dumps=@($Report.dumps);repairs=@($Report.repairs);devices=@($Report.devices);issues=@($Report.issues);reliability=@($Report.reliability);system=$Report.system;usb=@($Report.usb);ram=@($Report.ram);thermal=@($Report.thermal)
    }
}

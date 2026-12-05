# Evidence and symptom rules. No numerical probability or hardware verdict is inferred.
function Get-SymptomOptions {
    @(
        [pscustomobject]@{id='none';label='Not specified';causes=@()}
        [pscustomobject]@{id='game-exit';label='Game closes; Windows still responds';causes=@('Game files','GPU driver','Anti-cheat','Graphics API')}
        [pscustomobject]@{id='image-freeze';label='Image freezes; sound continues';causes=@('GPU driver','GPU overheating','Graphics API')}
        [pscustomobject]@{id='audio-loop';label='Sound loops / entire system hangs';causes=@('RAM instability','CPU overheating','XMP / EXPO','Overclock / undervolt')}
        [pscustomobject]@{id='usb-off';label='Mouse and keyboard lights turn off';causes=@('USB controller','Chipset driver','PSU / power','BIOS / firmware')}
        [pscustomobject]@{id='usb-hang';label='Mouse and keyboard lit but unresponsive';causes=@('RAM instability','GPU driver','CPU overheating','Overclock / undervolt')}
        [pscustomobject]@{id='restart';label='PC suddenly restarts / powers off';causes=@('PSU / power','RAM instability','CPU overheating','Overclock / undervolt')}
        [pscustomobject]@{id='black-fans';label='Black screen; fans speed up';causes=@('GPU driver','GPU overheating','PSU / power')}
        [pscustomobject]@{id='one-game';label='Only one game crashes';causes=@('Game files','Anti-cheat','Graphics API','GPU driver','Background software')}
        [pscustomobject]@{id='all-games';label='Multiple demanding games crash';causes=@('GPU driver','GPU overheating','CPU overheating','PSU / power','RAM instability','XMP / EXPO','Overclock / undervolt','SSD / NVMe')}
    )
}
function Get-CauseMatrix($Report,[string]$Symptom='none') {
    $sym=@(Get-SymptomOptions | Where-Object id -eq $Symptom)[0]; $hyp=@($sym.causes)
    $focus=@($Report.focus | Where-Object { $null -ne $_ }); $all=@($Report.signals | Where-Object { $null -ne $_ })
    $rules=@(
        @('GPU driver','GPU timeout|GPU driver context|Graphics live kernel','Check graphics event/dump, driver version, rollback or vendor update if justified.')
        @('PSU / power','Restart marker','Restart is nonspecific. Check power delivery, cables and a known-good PSU; do not open the PSU.')
        @('RAM instability','Memory diagnostic|Memory pressure|Hardware / firmware','Memory pressure is not a RAM fault. Run Windows Memory Diagnostic or a dedicated memory test.')
        @('CPU overheating','Thermal / throttling','Firmware throttling or ACPI zones do not prove CPU overheating. Check actual CPU package temperature during reproduction.')
        @('GPU overheating','GPU timeout|Graphics live kernel','Check actual GPU core/hotspot temperature during reproduction; TDR alone is not temperature evidence.')
        @('XMP / EXPO','Hardware / firmware|Hardware context|Memory diagnostic','BIOS profile status is not reliably exposed by Windows. Record BIOS settings; test at stock memory settings.')
        @('Overclock / undervolt','Hardware / firmware|Hardware context','Windows inventory cannot confirm tuning settings. Compare stability at vendor defaults.')
        @('USB controller','USB / controller','Check USB event device identity, port/cable, controller and device error codes.')
        @('Chipset driver','USB / controller|Device / driver context','Review chipset/USB device provider, installed driver version and vendor documentation.')
        @('BIOS / firmware','Hardware / firmware|Hardware context|Thermal / throttling','Compare BIOS version with board vendor advisories. Never flash automatically.')
        @('SSD / NVMe','Storage / I/O','Back up data, check storage health, firmware and controller events; CHKDSK is a filesystem check, not a hardware test.')
        @('Game files','Application crash / hang','Use the game launcher verify-files function; no game manifest comparison is performed.')
        @('Anti-cheat','Anti-cheat context','Inspect the named anti-cheat service/file and vendor logs. Do not disable protections automatically.')
        @('Graphics API','Graphics API context|GPU timeout|Graphics live kernel','Review faulting graphics module and test supported alternate API; module presence alone is not causation.')
        @('Background software','Overlay context','Review listed background process/service paths; close optional overlays manually for an A/B test.')
        @('Windows corruption','Windows servicing context','Use Repair Center: DISM ScanHealth and SFC Verify before repair; log signals alone do not prove corruption.')
    )
    foreach($rule in $rules) {
        $name=$rule[0]; $pattern='^(?:'+$rule[1]+')$'; $near=@($focus | Where-Object { $_.signal -match $pattern }); $history=@($all | Where-Object { $_.signal -match $pattern }); $related=if($near.Count){$near}else{$history}
        $state=if($near.Count -and $Report.anchorKnown){'Related incident evidence'}elseif($near.Count){'Nearby restart context'}elseif($history.Count){'Other recorded context'}elseif($hyp -contains $name){'Symptom hypothesis only'}else{'Not established'}
        $details=@($related | Select-Object -First 3 | ForEach-Object { "$($_.provider) / $($_.id) / $($_.name) / $($_.path)" })
        if($name -in @('USB controller','Chipset driver')) {
            $usbErrors=@($Report.usb | Where-Object {$null -ne $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -ne 0} | Select-Object -First 5)
            if($usbErrors.Count){$details+=@($usbErrors | ForEach-Object { "Current controller error: $($_.Name) | Code $($_.ConfigManagerErrorCode) | $($_.PNPDeviceID)" });if($state -in @('Not established','Symptom hypothesis only')){$state='Current inventory context'}}
        }
        if($name -eq 'Background software') {
            $procs=@($Report.processes | Where-Object { $_.name -match '^(RTSS|MSIAfterburner|obs64|Discord|GameOverlayUI|Overwolf|NVIDIA Share|GameBar)$' } | Select-Object -First 8)
            if($procs.Count){ $details+=@($procs | ForEach-Object { "Current process (not a conflict): $($_.name) | $($_.path)" }); if($state -eq 'Not established' -or $state -eq 'Symptom hypothesis only'){$state='Current inventory context'} }
        }
        if($name -in @('PSU / power','CPU overheating','GPU overheating','XMP / EXPO','Overclock / undervolt','Game files','RAM instability','Windows corruption')) {
            if($near.Count -or $history.Count){$state='Indirect evidence; needs verification'}
        }
        [pscustomobject]@{cause=$name;status=$state;symptom=($hyp -contains $name);evidence=($details -join "`n");next=$rule[2];priority=if($near.Count){0}elseif($hyp -contains $name){1}elseif($history.Count){2}else{3}}
    }
}

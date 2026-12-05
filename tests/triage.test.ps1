# Run on Windows: powershell -NoProfile -ExecutionPolicy Bypass -File tests/triage.test.ps1
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\Triage.ps1')
. (Join-Path $PSScriptRoot '..\Causes.ps1')
function Assert($Condition,$Message) { if (-not $Condition) { throw $Message } }
$event=[pscustomobject]@{provider='Microsoft-Windows-Kernel-Power';id=41;level=1;time='2026-12-05T12:00:00Z';data=[pscustomobject]@{BugcheckCode=0};message='Unexpected restart'}
Assert ((Get-Signal $event) -eq 'Restart marker') 'Kernel-Power must remain a marker'
$report=[pscustomobject]@{focus=@([pscustomobject]@{signal='Restart marker';provider=$event.provider;id=41;name='';path=''});signals=@();processes=@();usb=@();anchorKnown=$false}
$rows=@(Get-CauseMatrix $report 'restart')
Assert ($rows.Count -eq 16) 'Expected 16 causes'
$psu=$rows | Where-Object cause -eq 'PSU / power'
Assert ($psu.status -eq 'Indirect evidence; needs verification') 'PSU must not be attributed to event 41'
Assert ($psu.symptom) 'Restart symptom mapping missing'
$gpu=[pscustomobject]@{provider='Windows Error Reporting';id=1001;level=4;data=[pscustomobject]@{EventName='LiveKernelEvent';P1='141'}}
Assert ((Get-Signal $gpu) -eq 'Graphics live kernel') 'Live kernel 141 signal missing'
$whea=[pscustomobject]@{provider='Microsoft-Windows-WHEA-Logger';id=19;level=2}
Assert ((Get-Signal $whea) -eq 'Hardware context') 'Corrected WHEA must remain context'
$rows=@(Get-CauseMatrix $null 'one-game')
Assert (($rows | Where-Object cause -eq 'Game files').status -eq 'Symptom hypothesis only') 'No data must remain a hypothesis'
Write-Output 'Native triage synthetic checks passed.'

# Regression: invalid/missing event timestamps must not discard collected evidence.
$bad=[pscustomobject]@{provider='EventLog';id=6008;level=2;time='not-a-date';shutdownTime='bad';data=@{};message='Bad timestamp'}
$fixture=[pscustomobject]@{version='0.3.2';events=@($bad,$event);coverage=@();issues=@();processes=@();devices=@();samples=@();kernelDrivers=@();drivers=@();services=@();dumps=@();repairs=@();reliability=@();usb=@();ram=@();thermal=@()}
$native=Get-NativePreview $fixture
Assert ($native.eventCount -eq 2) 'Invalid timestamp must not remove evidence'
Assert ($native.anchor -match 'Latest system restart marker') 'Valid marker must anchor incident'
Assert ($null -eq (Get-EventTime 'invalid')) 'Invalid timestamps must return null'
$basic=Get-BasicPreview $fixture 'Synthetic analysis failure'
Assert ($basic.eventCount -eq 2 -and $basic.events.Count -eq 2) 'Fallback preview lost evidence'
Assert ($basic.signals.Count -eq 0 -and $basic.steps -match 'Synthetic analysis failure') 'Fallback must disclose missing analysis'
Write-Output 'Scan recovery regression checks passed.'

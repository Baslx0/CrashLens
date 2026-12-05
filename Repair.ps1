#requires -Version 5.1
[CmdletBinding()]
param([ValidateSet('Menu','CheckHealth','ScanHealth','RestoreHealth','VerifyFiles','RepairFiles','DiskScan','SystemRepair')][string]$Action='Menu',[switch]$Confirmed)
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Windows is required.' }
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$principal=New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Start CrashLens as administrator to use repairs.' }
$system=[Environment]::SystemDirectory
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { $system=Join-Path $env:windir 'Sysnative' }
$drive=$env:SystemDrive
if ($drive -notmatch '^[A-Za-z]:$') { throw 'Invalid system drive.' }
$commands=[ordered]@{
 CheckHealth=@('dism.exe','/Online','/Cleanup-Image','/CheckHealth')
 ScanHealth=@('dism.exe','/Online','/Cleanup-Image','/ScanHealth')
 RestoreHealth=@('dism.exe','/Online','/Cleanup-Image','/RestoreHealth')
 VerifyFiles=@('sfc.exe','/verifyonly')
 RepairFiles=@('sfc.exe','/scannow')
 DiskScan=@('chkdsk.exe',$drive,'/scan')
}
$root=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CrashLens\Repairs'
New-Item -ItemType Directory -Path $root -Force | Out-Null
try { $repairLock=[IO.File]::Open((Join-Path $root 'repair.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) } catch { throw 'Another repair session may be active. Do not run multiple repairs.' }
function Run-Repair([string]$Name) {
 $spec=$commands[$Name]; $exe=Join-Path $system $spec[0]; $arguments=@($spec | Select-Object -Skip 1)
 $command=($spec -join ' '); $started=[datetime]::UtcNow.ToString('o'); $id=[guid]::NewGuid().ToString('N'); $log=Join-Path $root "$id.txt"; $err=Join-Path $root "$id.stderr.txt"
 $record=[ordered]@{runnerPid=$PID;action=$Name;command=$command;started=$started;finished=$null;exitCode=$null;status='running';stdout=$log;stderr=$err;error=$null}
 $recordFile=Join-Path $root "$id.json"
 $record | ConvertTo-Json | Set-Content -LiteralPath $recordFile -Encoding UTF8
 Write-Host "Running $command. Do not interrupt. Output: $log"
 try {
  $p=Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $system -RedirectStandardOutput $log -RedirectStandardError $err -Wait -PassThru -NoNewWindow
  $record.exitCode=$p.ExitCode; $record.status='completed'; $p.Dispose()
 } catch { $record.status='failed'; $record.error=$_.Exception.Message }
 finally { $record.finished=[datetime]::UtcNow.ToString('o'); $record | ConvertTo-Json | Set-Content -LiteralPath $recordFile -Encoding UTF8 }
 if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 30 | Out-Host }
 if (Test-Path -LiteralPath $err) { Get-Content -LiteralPath $err -Tail 15 | Out-Host }
 Write-Host "Status: $($record.status); exit code: $($record.exitCode). Read the native output; completion is not proof of repair."
 return ($record.status -eq 'completed' -and $record.exitCode -eq 0)
}
if ($Action -eq 'Menu') {
 $options=@('CheckHealth','ScanHealth','VerifyFiles','DiskScan','RestoreHealth','RepairFiles','SystemRepair')
 for ($i=0;$i -lt $options.Count;$i++) { Write-Host "$($i+1). $($options[$i])" }
 Write-Host '0. Exit'; $choice=Read-Host 'Choose one action'
 if ($choice -notmatch '^[1-7]$') { return }; $Action=$options[[int]$choice-1]
}
if ($Action -in @('RestoreHealth','RepairFiles','SystemRepair','DiskScan')) {
 Write-Warning 'This action may modify system files or the filesystem. DISM may contact Windows Update. Back up important files first. No automatic restart is requested.'
 if (-not $Confirmed -and (Read-Host "Type YES to run $Action") -cne 'YES') { Write-Host 'Cancelled.'; return }
}
if ($Action -eq 'SystemRepair') {
 if (-not (Run-Repair 'RestoreHealth')) { Write-Warning 'DISM did not return zero; SFC was not started.'; exit 1 }
 if (-not (Run-Repair 'RepairFiles')) { exit 1 }
} elseif (-not (Run-Repair $Action)) { exit 1 }
exit 0

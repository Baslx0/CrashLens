# CrashLens 0.2.0 — experimental Windows diagnostics

A local Windows crash investigation toolkit with read-only diagnostics and an optional, separate repair runner. PowerShell 5.1 collects evidence and creates a standalone HTML dashboard and JSON report. The browser does not connect to a server. No Python, Node, or installation is required on Windows. Intended for Windows 10/11; Windows execution has not been verified for this build.

## Usage

1. Extract the ZIP to a local folder. Right-click `Start.cmd` and choose **Run as administrator** (optional, but recommended for access to protected channels). The report opens in the default browser. The launcher uses a process-local PowerShell execution-policy bypass; it does not change system policy. Inspect the script before running it elevated.
2. Use **Diagnosis** to choose an incident; **Coverage** shows unavailable, disabled or truncated channels.
3. For every event level, run `Scan-All.cmd`. This still has explicit event limits and a seven-day window.
4. If crashes recur, run `Watch.cmd` before reproducing the fault, then run `Start.cmd` after reboot. The monitor records top 15 processes by CPU and memory every ~10 seconds for up to 8 hours by default. Stop with Ctrl+C. It does not install a service or auto-start after reboot.

Reports: `%LOCALAPPDATA%\CrashLens\Reports\` (per scan, timestamped directory). Monitor: `%LOCALAPPDATA%\CrashLens\Monitor\`. Delete those folders manually to remove collected data. Running as a different admin account changes the LocalAppData location. Use the same account for monitoring and scanning.

Custom commands (from PowerShell in the extracted folder):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\CrashLens.ps1 -Days 14 -PerLog 1000
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\CrashLens.ps1 -Days 3 -AllLevels -PerLog 5000 -TotalLimit 100000
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\CrashLens.ps1 -Watch -Interval 5 -WatchMinutes 120
```

## Repair Center

Right-click `Repair.cmd` and select **Run as administrator**. Choose one action. The menu runs a fixed set of Windows commands using absolute system executable paths, never arbitrary input or commands taken from event logs. The offline HTML report lists the commands and repair history, but cannot execute them. A new scan imports metadata for the latest 100 runs; native stdout/stderr are saved separately under `%LOCALAPPDATA%\CrashLens\Repairs\`. The runner records raw exit codes, not a claim that a problem was repaired. Back up important data first. No forced reboot or offline CHKDSK is performed.

| Action | Command |
| --- | --- |
| CheckHealth | `DISM /Online /Cleanup-Image /CheckHealth` |
| ScanHealth | `DISM /Online /Cleanup-Image /ScanHealth` |
| RestoreHealth | `DISM /Online /Cleanup-Image /RestoreHealth` |
| VerifyFiles | `sfc /verifyonly` |
| RepairFiles | `sfc /scannow` |
| DiskScan | `chkdsk %SystemDrive% /scan` (NTFS; may make online corrections) |
| SystemRepair | DISM RestoreHealth, then SFC scannow only if DISM returns zero |

Actions that may change the system require typing `YES`. Do not interrupt repairs or start several repair sessions together. Repair output can contain private paths. Keep in mind that a filesystem or Windows repair will not resolve every hardware or driver crash.

## Scope and interpretation

- Enumerates Windows Event Log channels, including application/service channels; reads enabled accessible channels. Default: critical/error/warning plus selected informational diagnostic IDs. Limits: 500 events/channel and 25,000 total, 7 days; System and Application are prioritized. All-level launcher raises caps to 1,500 and 50,000. Analytic/debug channels may require oldest-first reading or may not be queryable while enabled. The dashboard explicitly records coverage and skips. Not an unlimited export of every event, text log, ETL or archived EVTX file.
- Correlates Kernel-Power 41, EventLog 6008 and bugcheck 1001 records around boot (5-minute grouping heuristic); if the localized 6008 date/time parses, uses the reported shutdown time, otherwise uses a restart marker and flags the timing uncertainty. Correlation uses -30/+2 minutes. Fast or delayed restarts can be grouped incorrectly; events and reports may be delayed.
- Detects WHEA, graphics TDR/live kernel events, storage faults, memory pressure, app failures, service and PnP issues. Provider + event ID matching reduces false positives. Strong signals are not probabilities or definitive root causes. Kernel-Power 41 is an unclean-shutdown marker, not proof of a bad PSU. A driver/module name is not proof of fault.
- Diagnosis and Events display application and module names/paths from structured fault records, plus current driver/service and process inventory matches. Current paths are explicitly labeled historical-unverified; ambiguous names may have multiple matches. Missing paths are not guessed. Some event formats do not expose a component. Monitor samples now include executable paths when available.
- Captures current processes (including executable path when accessible), services, PnP drivers, kernel driver services, problem devices, OS, CPU, GPU, disks, BIOS and installed hotfix inventory. No process command lines or memory dump contents are read. Current state is not pre-crash state. Process CPU seconds are cumulative; monitor CPU is a sampled rate normalized across logical CPUs.
- Enumerates up to 1,000 reliability records and up to 200 dump file paths per directory. Does not analyze dump stacks, inspect ETL traces, read arbitrary app log files, run hardware stress tests or verify signatures beyond Windows inventory. Use WinDbg `!analyze -v` on relevant dumps for more detail. The absence of a dump or event is not proof of absence of a crash.
- Monitor history report imports the latest five session files with a 20,000-sample cap, retaining only samples within the requested day window. Session files remain on disk until manually deleted. Abrupt power loss may lose the final sample; monitoring must be running before a crash to provide historical evidence.
- Event message and structured field lengths are capped (8,000/2,000 characters). Provider metadata can be missing. Some process and system properties can be inaccessible. A scan may take considerable time on systems with many logs; do not assume it is complete until the report is created.

## Privacy and safety

No telemetry, uploads by CrashLens, API keys, driver/service changes, or automatic repairs. The separate repair runner can modify Windows files or the filesystem with your explicit confirmation; DISM RestoreHealth may access Windows Update. Files are written locally. Report HTML is generated with base64-encoded JSON, text-only DOM rendering and a restrictive CSP. Reports can still contain sensitive usernames, paths, device IDs and event text. Do not post a full report publicly without review. A report is not a sanitized export. Do not run code obtained from untrusted sources with administrator privileges.

## Verification

`node --test tests/engine.test.js` runs synthetic regression tests of the classification/correlation engine. `node --check dashboard.js` checks UI syntax. No Windows runtime, real crash, browser rendering, or end-to-end collector test has been performed in the build environment. Treat this as an experimental build.

## References

- https://support.microsoft.com/en-us/windows/experience/backup-recovery/using-system-file-checker-in-windows
- https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/chkdsk
- https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/event-id-41-restart
- https://learn.microsoft.com/en-us/troubleshoot/windows-server/performance/troubleshoot-unexpected-reboots-system-event-logs
- https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.diagnostics/get-winevent?view=powershell-5.1
- https://learn.microsoft.com/en-us/windows-hardware/drivers/whea/whea-hardware-error-events
- https://learn.microsoft.com/en-us/windows-hardware/drivers/debugger/bug-check-0x124---whea-uncorrectable-error

# CrashLens 0.3.2 — experimental Windows diagnostics

A local Windows crash investigation toolkit with read-only diagnostics and an optional, separate repair runner. PowerShell 5.1 collects evidence and creates a standalone HTML dashboard and JSON report. The browser does not connect to a server. No Python, Node, or installation is required on Windows. Intended for Windows 10/11; Windows execution has not been verified for this build.

## Usage — one launcher

1. Extract the entire archive into a local folder and double-click **Start.cmd**. The native WPF dashboard opens. On first launch it starts a standard scan automatically; subsequent launches load the latest report. Click Scan now or Deep scan to refresh.
2. Restart as administrator inside the app to access protected logs and the Repair Center (UAC consent required). No automatic repair or restart occurs.
3. Diagnosis and Recent signals show the latest incident preview, provider, application/driver, and paths. Events shows up to 500 recent records; Full HTML report opens the complete collected dataset with incident selection. The live monitor runs for up to eight hours while the dashboard is open; start before reproducing the fault and scan again after reboot.
4. Smart triage asks which symptom occurred, then ranks 16 cause categories using related event evidence, current inventory and symptom hypotheses. It is a rule-based assistant, not a causal predictor. Reliability shows the Windows reliability records; Hardware displays current BIOS, board, RAM, storage, GPU, USB and available ACPI zone data.

Reports: `%LOCALAPPDATA%\CrashLens\Reports\`. Monitor: `Monitor`, repair output: `Repairs`, worker output: `Sessions` under the same CrashLens directory. These contain private local data. Delete manually when no longer needed. Use the same Windows account for monitoring and scanning.

## Scan recovery and troubleshooting

Each scan writes `ScanStatus.json` with the current stage and any failure details. Raw `Report.json` is committed before native analysis or HTML export. If an optional stage fails, the dashboard keeps the collected evidence and labels the scan partial; a basic preview is attempted when analysis fails. Missing optional output is not a successful analysis. On a fatal scan error the Activity tab opens automatically with the worker exit code, stage, stdout/stderr and log path. Review those logs for private paths before sharing. Windows runtime testing is still required.

## Repair Center

All repair actions are available inside the dashboard. Administrator permission and explicit confirmation are required; only fixed commands are executed. The native runner records stdout, stderr, exit codes and history. DISM RestoreHealth can access Windows Update. Back up important data first. Closing the app is blocked during a repair; no forced restart, offline CHKDSK or automatic driver changes are performed.

| Action | Command |
| --- | --- |
| CheckHealth | `DISM /Online /Cleanup-Image /CheckHealth` |
| ScanHealth | `DISM /Online /Cleanup-Image /ScanHealth` |
| RestoreHealth | `DISM /Online /Cleanup-Image /RestoreHealth` |
| VerifyFiles | `sfc /verifyonly` |
| RepairFiles | `sfc /scannow` |
| DiskScan | `chkdsk %SystemDrive% /scan` (NTFS; may make online corrections) |
| SystemRepair | DISM RestoreHealth then SFC scannow if DISM returns zero |

## Diagnostic scope of smart triage

The 16 categories include GPU driver, PSU/power, RAM instability, CPU/GPU overheating, XMP/EXPO, overclock/undervolt, USB controller, chipset driver, BIOS/firmware, SSD/NVMe, game files, anti-cheat, graphics API, background software and Windows corruption. A restart marker cannot diagnose a PSU. Corrected WHEA is context. LiveKernelEvent 117/141 indicate graphics timeouts, not necessarily a BSOD. Neither TDR nor ACPI zones establish CPU/GPU overheating. Windows generally cannot establish XMP/EXPO or tuning status, verify game assets against a manifest, measure PSU health or prove an overlay/anti-cheat conflict; the app explicitly recommends manual checks. No stress testing or firmware changes occur.

## Scope and interpretation

- Enumerates Windows Event Log channels, including application/service channels; reads enabled accessible channels. Default: critical/error/warning plus selected informational diagnostic IDs. Limits: 500 events/channel and 25,000 total, 7 days; System and Application are prioritized. Deep scan raises caps to 1,500 and 50,000. Analytic/debug channels may require oldest-first reading or may not be queryable while enabled. The dashboard explicitly records coverage and skips. Not an unlimited export of every event, text log, ETL or archived EVTX file.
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

`node --test tests/engine.test.js` runs synthetic regression tests of the classification/correlation engine. `node --check dashboard.js` checks UI syntax. The JS engine synthetic regression suite and XAML XML well-formedness were checked on Linux. Windows runtime, WPF rendering, PowerShell triage tests, actual collection and repairs are unverified. On Windows run `powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\App.ps1 -SmokeTest` and `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\triage.test.ps1`. Treat this as an experimental build.

## References

- https://support.microsoft.com/en-us/windows/experience/backup-recovery/using-system-file-checker-in-windows
- https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/chkdsk
- https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/event-id-41-restart
- https://learn.microsoft.com/en-us/troubleshoot/windows-server/performance/troubleshoot-unexpected-reboots-system-event-logs
- https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.diagnostics/get-winevent?view=powershell-5.1
- https://learn.microsoft.com/en-us/windows-hardware/drivers/whea/whea-hardware-error-events
- https://learn.microsoft.com/en-us/windows-hardware/drivers/debugger/bug-check-0x124---whea-uncorrectable-error

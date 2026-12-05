# Changelog

## 0.3.2 — scan recovery hotfix

- Save the raw report before native analysis and HTML generation; preserve partial results and attempt a basic native preview when analysis fails.
- Record scan stage, failure details and worker output; automatically show Activity on fatal failures.
- Isolate unreadable event records and channel metadata; normalize CIM date values and guard invalid incident timestamps.
- Windows runtime verification is pending.

## 0.3.1 — startup hotfix

- Fix WPF startup SelectNodes overload error by avoiding enumerable namespace manager pipeline output.
- Exclude template-scoped names and report missing controls explicitly.
- Include the source line in startup errors; smoke-test failures write to stderr instead of displaying a modal.
- Windows runtime verification remains pending.

## 0.3.0 — experimental

- Single Start.cmd launcher, native black WPF dashboard with background scan, monitoring and repair workers.
- Smart triage: 16 categories and nine symptom choices, evidence status and manual next checks.
- USB/controller, thermal/throttling, servicing, graphics API, anti-cheat and overlay context; reliability and hardware tabs.
- Preserved full offline HTML report, JSON and repair logs. Removed separate launcher files.
- Added synthetic JS regression cases and Windows-native triage tests (Windows execution pending).

## 0.2.0 — experimental

- Pure black dashboard with visible application/module/driver names, paths and provenance.
- Added fixed-command, administrator-only Repair Center with confirmation for potentially modifying actions and local logs.
- Added repair history and monitor executable paths to reports.
- Added regression tests for component identification; retained crash correlation and original collector features.
- Windows execution and native repair results remain unverified.

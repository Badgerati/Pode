---
name: pode-verify
description: Verify Pode changes before finishing - build the listener, run Pester under pwsh (Windows PowerShell 5.1 is left to CI), run PSScriptAnalyzer, and check CRLF line endings. Use after making code, test, or locale changes in this repo, or when asked to verify/check the work.
---

# Verify Pode changes

Run each step and report the real results (pass/fail counts, any findings). Don't claim success for a step you skipped; say it was skipped and why.

## 1. Build

Needed on a fresh clone (no `src/Libs`) and after any change in `src/Listener`:

```powershell
Invoke-Build Build
```

- Needs the .NET SDK. Add `-SkipYarnInstall` if `src/Misc/libs` already exists and `package.json` hasn't changed.
- After a listener change, later steps must run in a **new** process (a loaded `Pode.dll` can't be unloaded). Each `pwsh -NoProfile -Command ...` call below is a new process.

## 2. Tests under pwsh

```powershell
pwsh -NoProfile -Command "Invoke-Build TestNoBuild"
```

- Run the suite under `pwsh` only. Windows PowerShell 5.1 takes too long locally and is covered by the GitHub Actions CI matrix; say so in the report.
- The code must still work in 5.1. When a change could behave differently there (new syntax, cmdlets, .NET APIs, or a new function verb: approved-verb checks only reflect 5.1 under `powershell.exe`), check that specific code with a quick `powershell.exe -NoProfile -File <script>` rather than the full suite. For a verb: `powershell.exe -NoProfile -Command "Get-Verb <Verb>"`.
- Narrow while iterating with `-TestType Unit` (or `Compliance`, `Integration`), but do a full run at the end.
- Integration tests bind local ports; if they fail with address-in-use errors, check for a leftover Pode process before blaming the change.
- If `Invoke-Build` is missing, tell the user (`Install-Module InvokeBuild -Scope CurrentUser`) rather than installing it unasked.
- Failures: show the failing test names and messages. Before calling a failure pre-existing, check whether the test touches changed code, and say so explicitly if it doesn't.

## 3. PSScriptAnalyzer

```powershell
'./src', './tests' | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Recurse -Settings ./PSScriptAnalyzerSettings.psd1 }
```

This includes the repo's custom rule in `analyzers/AvoidNewObjectRule.psm1` (use `[Type]::new()`, not `New-Object`). Must report no findings for the files you changed. Report any pre-existing findings in untouched files separately rather than fixing them unasked.

## 4. Line endings

```powershell
git ls-files --eol -- <changed and new files>
```

Every file you created or edited must show `w/crlf` (not `w/lf` or `w/mixed`). For untracked new files, use `git add -N <file>` first or check the bytes directly. Leave line endings of files you didn't touch alone.

## 5. Docs (only if docs or public help changed)

Under `pwsh`: `Invoke-Build DocsBuild`. Don't use `mkdocs build --strict`. Note that `DocsHelpBuild` rewrites link targets in `docs/**/*.md`; don't commit that churn unless it's intended.

## 6. Report

Summarise: build result, `pwsh` test results (passed/failed/skipped), any targeted 5.1 checks, lint findings, EOL check, and anything skipped (including that the full 5.1 run is left to CI).

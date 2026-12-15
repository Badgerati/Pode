---
name: pode-add-public-function
description: Checklist for adding a new exported (public) Pode function, or an alias - code, help, manifest export, locale strings, tests, docs. Use whenever a new function is added to src/Public or a public function is renamed.
---

# Add a public Pode function

Work through every step; the compliance tests catch most omissions, but not all.

## 1. Name and place it

- `Verb-PodeNoun`: the verb must be approved in **Windows PowerShell 5.1** (`powershell.exe -NoProfile -Command "Get-Verb"`). `Build` and `Deploy`, for example, are not.
- Add it to the existing capability file in `src/Public/` (e.g. `Routes.ps1`, `Timers.ps1`). Only create a new file for a genuinely new capability; if you do, note that its docs folder will be `docs/Functions/<FileName>/`.
- Check the name isn't already used anywhere in `src/` (duplicates fail `Contract.Tests.ps1`).

## 2. Write it

```powershell
<#
.SYNOPSIS
    One line.

.DESCRIPTION
    A short paragraph.

.PARAMETER Name
    What it is. (Every parameter needs a .PARAMETER entry.)

.EXAMPLE
    Add-PodeThing -Name 'Example'
#>
function Add-PodeThing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Name
    )

    # body
}
```

- Help goes **above** `function`. `[CmdletBinding()]` on public functions. Plain `param()` + body; no `begin`/`process`/`end` unless needed.
- PowerShell 5.1 compatible only: no `??`, `?.`, ternary, `&&`/`||`, `ValidateNotNullOrWhiteSpace`, or 7-only cmdlets.
- New private helpers it needs go in the matching `src/Private/<Capability>.ps1`, without help or `[CmdletBinding()]`, still named `Verb-PodeNoun`.
- Errors: `throw ($PodeLocale.<key> -f ...)` with the English message as a comment above. For a new message, use `/pode-add-locale-message`.

## 3. Export it

- Add the name to `FunctionsToExport` in `src/Pode.psd1`, under the `# <capability>` comment group it belongs to.
- For an alias: `New-Alias`/`Set-Alias` in the same Public file, and add it to `AliasesToExport`.
- Renaming? Update the manifest, every caller in `src/`, `examples/`, `tests/` and `docs/`, and consider keeping the old name as an alias for compatibility (ask the user).

## 4. Test it

- Add Pester 6 tests to `tests/unit/<SameFileName>.Tests.ps1` (create it if missing, with the same structure as existing files: `param()` and suppressions at the top, then `InModuleScope -ModuleName 'Pode' { ... }`).
- Use only Pester 6 `Should-*` assertions (`Should-Be`, `Should-BeString -CaseSensitive`, `Should-Throw -ExceptionMessage '*text*'`); the legacy `Should -Be` syntax fails `Contract.Tests.ps1`. See the pitfalls under "Tests" in CLAUDE.md (collections, piped arrays, types in parentheses).
- If it touches the listener/HTTP pipeline, consider an integration test in `tests/integration/`.

## 5. Document it

- The function page under `docs/Functions/` is generated from the help; don't write it by hand.
- Mention it in the relevant `docs/Tutorials/` (or `Servers/`, `Hosting/`, `Getting-Started/`) page with a short example, referencing it as ``[`Add-PodeThing`]``; `DocsHelpBuild` fills in the link.
- Don't touch `docs/release-notes.md`.
- Optionally add or update an `examples/*.ps1` script; it needs the full header (`.SYNOPSIS`, `.DESCRIPTION`, `.EXAMPLE`, `.LINK`, `.NOTES` with `Author: Pode Team` / `License: MIT License`).

## 6. Verify

Run `/pode-verify`.

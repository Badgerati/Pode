# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Project

`Pode` is a Cross-Platform PowerShell framework for creating REST APIs, Web Sites, and TCP/SMTP servers.

Pode is primarily written in PowerShell at `src/Public` and `src/Private`, but the backend Socket Listener is written in .NET at `src/Listener`. Various localisations are supported in `src/Locales`.

Pode servers are written starting with `Start-PodeServer`, and can listen on various IP/Ports and hostnames. Routes, Handlers, Middleware, etc. can be written allowing Pode to serve static or dynamic content, or process additional backend logic in Timers/Schedules.

When a Request is received by Pode's .NET Socket Listener, it is processed; parsed; then added to a Queue ready for Pode's PowerShell layer to process further via Routes/Middleware/etc. The .NET side is multi-threaded via Threads/Tasks for async, while on the PowerShell side Runspaces are used for threading.

## Layout

- `src/Pode.psd1`: module manifest. Public Functions and Aliases are exported explicitly in `FunctionsToExport` and `AliasesToExport` (no wildcards), grouped under `# <capability>` comments.
- `src/Pode.psm1`: loads the `$PodeLocale` strings from `src/Locales`, loads `Pode.dll` from `src/Libs/<tfm>/` (the highest `netX` folder not above the running .NET version, else `netstandard2.0`), dot-sources `src/Private/*.ps1` then `src/Public/*.ps1`, and exports the public Functions and Aliases.
- `src/Pode.Internal.psm1` / `src/Pode.Internal.psd1`: used when importing Pode into its internal Runspaces, so that all public and private functions are exported.
- `src/Public/`: exported functions. `src/Private/`: internal helpers.
- `src/Locales/<culture>/Pode.psd1`: localised strings for 13 cultures (`ar`, `de`, `en`, `en-us`, `es`, `fr`, `it`, `ja`, `ko`, `nl`, `pl`, `pt`, `zh`). `en` is the reference. Files are UTF-8 without a BOM.
- `src/Listener/`: the .NET socket listener for Pode (`Pode.csproj`).
- `src/Libs/`, `src/Misc/libs/`: build outputs (gitignored). `Libs` holds `Pode.dll` per target framework; `Misc/libs` holds third-party web assets (Swagger, ReDoc, etc.) copied from `pode_modules` by yarn.
- `examples/`: runnable, commented example scripts.
- `tests/unit/`, `tests/integration/`, `tests/compliance/`: Pester tests (see [Tests](#tests)). `tests/perf/`: performance tests, not run by the build.
- `pode.build.ps1`: InvokeBuild build script (see [Build](#build)).
- `docs/`: mkdocs documentation (see [Documentation](#documentation)).
- `.github/workflows/`: CI runs the tests under Windows PowerShell 5.1 and pwsh LTS, 7.5, 7.6 and preview; plus PSScriptAnalyzer and docs workflows.

## Build

`pode.build.ps1` is run with `Invoke-Build <Task>`. Tool and module versions are pinned in the `$Versions` hashtable near the top (Pester `6.0.1`, PlatyPS, MkDocs, mkdocs-material, mike, Yarn).

| Task | Does |
| --- | --- |
| `Default` | Lists the available tasks. |
| `Build` | Runs `BuildDeps` and `Yarn` (yarn install into `pode_modules`, then `MoveLibs` to `src/Misc/libs`), deletes `src/Libs`, then builds the listener for each of `-TargetFrameworks` (default `netstandard2.0`, `net8.0`, `net9.0`, `net10.0`). Needs the .NET SDK and yarn. `-SkipYarnInstall` skips the yarn install. |
| `TestDeps` | Installs the pinned Pester for the current user if missing. |
| `TestNoBuild` | Runs `TestDeps`, then Pester for each `-TestType` (default `Compliance`, `Unit`, `Integration`) using `./tests/<type>/Setup.ps1` as the container. Writes `TestResults.xml`. Fails if any test, block or container fails. |
| `Test` | `Build`, then `TestNoBuild`. |
| `DocsDeps` | Runs `ChocoDeps`; installs mkdocs if missing, mkdocs-material and mike when the installed version differs, and PlatyPS. |
| `DocsHelpBuild` | Runs `IndexSamples`, `DocsDeps` and `Build`, then regenerates `docs/Functions/` with PlatyPS and fills in links for bare ``[`Name-PodeX`]`` references across `docs/**/*.md`. |
| `Docs` | `DocsHelpBuild`, then `mkdocs serve --open`. `DocsNoBuild` serves without regenerating. |
| `DocsBuild` | `DocsHelpBuild`, then `mkdocs build --quiet`. |
| `DocsDeploy` | `DocsHelpBuild`, then `git fetch origin gh-pages --depth=1` and `mike deploy --push --update-aliases $Version <alias>`, where alias is `dev` when `-PreRelease` is set, otherwise `latest`. |

Other tasks cover packaging (`Pack`, `Compress`, `ChocoPack`, `DockerPack`, `PowershellPack`), deployment, cleaning (`Clean*`), `StampVersion`, `SetupPowerShell` and `ReleaseNotes`.

## Development

- **Build before importing.** A fresh clone has no `src/Libs`, so run `Invoke-Build Build` before `Import-Module ./src/Pode.psm1 -Force` (the path import is needed due to the `$version$` placeholder in `src/Pode.psd1`).
- **After changing C# in `src/Listener`**, rebuild and use a new PowerShell session: a loaded `Pode.dll` can't be unloaded.
- Run the tests with `Invoke-Build Test` (or `Invoke-Build TestNoBuild` when already built) under `pwsh` only; Windows PowerShell 5.1 is too slow locally and is covered by GitHub Actions. Use `-TestType Unit` etc. to narrow.
- Run PSScriptAnalyzer with the repo settings: `'./src', './tests' | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Recurse -Settings ./PSScriptAnalyzerSettings.psd1 }`.
- PRs target `develop`. Branches are named after issues, for example `Issue-1599`.
- Skills: `/pode-verify` (build, test under `pwsh`, lint, line endings), `/pode-add-locale-message` (new `$PodeLocale` string in all locales), `/pode-add-public-function` (checklist for a new exported function).

## Documentation

- `docs/` is mkdocs (Material theme), configured by `mkdocs.yml` at the root:
  - `index.md`.
  - `Getting-Started/`: guides for beginners.
  - `Tutorials/`: one page (or folder) per topic.
  - `Hosting/`: ways to host Pode (CLI, IIS, Windows Services, etc.).
  - `Servers/`: the server types Pode supports (Web, SMTP, TCP, etc.).
  - `Functions/`: one page per public function, in sub-folders named after the `src/Public/<Name>.ps1` file defining it. Generated from comment-based help by `Invoke-Build DocsHelpBuild` and gitignored. Don't edit these by hand; change the help and regenerate.
  - `release-notes.md`: maintained manually by the maintainer. **Don't edit it.**
- Build the docs with `Invoke-Build DocsBuild`, or serve them locally with `Invoke-Build Docs`, under `pwsh`. These need platyPS, mkdocs and mkdocs-material; they aren't supported in Windows PowerShell 5.1. Don't use `mkdocs build --strict`.
- Outside `docs/Functions/`, reference a public function as ``[`Start-PodeServer`]`` (square brackets around a backticked name, no URL) whenever it's mentioned in prose. `DocsHelpBuild` fills in the relative link.
- Writing style: short headings (for example "Features", not "What it can do"), brief prose, and tables or examples over explanation. Use emojis only where they add impact, such as feature, use-case or tip lists.

## Tests

- Pester 6 (pinned in `$Versions`). Each folder has a `Setup.ps1` that imports `./src/Pode.psm1` (unit also loads `$PodeLocale`); the build runs it as the Pester container, so run tests through `Invoke-Build`.
- **Assertions:** use only Pester 6 `Should-*` assertions (for example `Should-Be`, `Should-BeString -CaseSensitive`, `Should-Throw -ExceptionMessage`). The legacy `Should -Be` syntax is rejected by `Contract.Tests.ps1`. Pitfalls:
  - `Should-Be` is case-insensitive and type-coercing. `-ExceptionMessage` and `-FullyQualifiedErrorId` are `-like` patterns, so escape or wildcard any `[` or `]`.
  - `Should-Be` refuses a collection as the expected value: use `Should-BeCollection` (which **ignores order**), or `Should-BeEquivalent -Actual $x -Expected @(...)` for nested arrays (piping flattens them). Wrap a `[byte[]]` expected value as `@($bytes)`.
  - Piping an array into a single-value assertion asserts on the whole array. To check each item, use `Should-All { $_ | Should-HaveType ([hashtable]) }`.
  - Pass types in parentheses: `Should-HaveType ([hashtable])`, not `[hashtable]` (a string in argument mode).
  - `Should-BeTrue`/`Should-BeFalse` require a `[bool]`; `Should-BeTruthy`/`Should-BeFalsy` don't. `Should-NotBeNull` passes on `''` and `@{}`: use `Should-NotBeEmptyString`, or `.Count | Should-BeGreaterThan 0`.
  - There's no `-Not -Throw`: just run the code (`$null = & { ... }`). `Should-Throw` also passes on non-terminating errors (`Write-Error`).
- `tests/unit/`: `<Name>.Tests.ps1` named after the `src/Public` or `src/Private` file it covers (for example `Helpers.Tests.ps1`, `CronParser.Tests.ps1`). Not every file has tests. Tests run inside `InModuleScope -ModuleName 'Pode' { ... }` so private functions are reachable, and typically mock `$PodeContext`.
- `tests/integration/`: start real Pode servers on local ports and call them; assets in `images/`, `public/`, `specs/`, `views/`.
- `tests/compliance/Contract.Tests.ps1` checks:
  - every exported function's parameters have help descriptions;
  - every public function and alias is in `src/Pode.psd1`;
  - every public and private function noun starts with `Pode` (case-sensitive), and its verb is approved (by `Get-Verb` in the running shell, so 5.1-only verbs are only caught by the 5.1 CI run);
  - each `examples/*.ps1` (outside asset folders) has `.SYNOPSIS`, `.DESCRIPTION`, `.EXAMPLE`, `.LINK`, and `.NOTES` with `Author: Pode Team` and `License: MIT License`;
  - there are no duplicate function definitions;
  - no file under `tests/` uses the legacy `Should` command (found by parsing, so comments and strings are ignored).
- `tests/compliance/Localization.Tests.ps1` checks every `$PodeLocale.<key>` used in `src` exists in `en`, every locale has exactly `en`'s keys, and no `throw` uses a literal string.

## Compatibility

- The module must support **Windows PowerShell 5.1 and PowerShell 7+** (`PowerShellVersion = '5.1'`, `CompatiblePSEditions = 'Desktop','Core'`).
- Don't use attributes, types, operators or cmdlets that exist only in PowerShell 7. For example, use `ValidateNotNullOrEmpty` (not `ValidateNotNullOrWhiteSpace`), and don't use `??`, `?.`, the ternary operator, or `&&` and `||`.
- The tests must pass in both, but locally run them under `pwsh` only: CI covers 5.1. When 5.1 compatibility is in doubt, check the specific code in `powershell.exe` with a quick script rather than the full suite.
- **Listener:** `src/Listener/Pode.csproj` always targets `netstandard2.0` (for 5.1), and adds `net8.0`, `net9.0` and `net10.0` when the installed SDK supports them. Use `#if` / `#else` / `#endif` to run more performant code on newer targets (existing code uses `#if NETCOREAPP2_1_OR_GREATER`; `NET8_0_OR_GREATER` etc. are also available).
- **`LangVersion` is `7.3` for every target**, so C# syntax newer than 7.3 won't compile, even inside an `#if` block. Newer APIs are fine under `#if`; newer syntax isn't.

## Code conventions

- **Function names:** use approved verbs that exist in **Windows PowerShell 5.1** (for example `Deploy` and `Build` are not available in 5.1). Prefix the noun with `Pode` (for example `Start-PodeServer` or `Add-PodeRoute`). This applies to private functions too.
- **Files:** group functions into one `.ps1` file per capability (for example `Public/Routes.ps1` or `Private/Authentication.ps1`). Don't create one file per function.
- **Function shape:** plain `param()` block followed by the body. Don't add `begin`/`process`/`end` blocks unless explicitly required. Never use inline parameters (`function New-PodeThing($a, $b)`). In the `param()` block, put each attribute, the type and the name on separate lines.
- **Style** (from `.github/CONTRIBUTING.md`): opening braces on the same line as `function`, `foreach`, `if`, etc.; use `!` instead of `-not`; don't end lines with `;`.
- **Avoid slow pipeline cmdlets** in new or changed `src/` code (existing uses are fine; don't refactor them unasked):

  | Instead of | Use |
  | --- | --- |
  | `ForEach-Object` | `foreach ($i in $items) { }` |
  | `Where-Object` | `@(foreach ($i in $items) { if (...) { $i } })` |
  | `Select-Object -ExpandProperty Name` / `-First 1` / `-Last 1` | `($items).Name` / `(@($items))[0]` / `(@($items))[-1]` |
  | `Measure-Object` | `.Count` / `.Length` |
  | `New-Object` | `[Type]::new()` |
- **`[CmdletBinding()]`:** use on new public functions; omit on new private functions. Leave it as-is on existing private functions that already have it.
- **Comment-based help:** put it directly **above** the `function` keyword, not inside the body, and only for public functions. Include `.SYNOPSIS`, `.DESCRIPTION`, a `.PARAMETER` entry for each parameter, and at least one `.EXAMPLE`. This help is the source of the generated docs.
- **Errors:** throw with a message from `$PodeLocale`, never a literal string, with the English message as a comment on the line above:

  ```powershell
  # [Timer] Name: Timer already defined
  throw ($PodeLocale.timerAlreadyDefinedExceptionMessage -f $Name)
  ```

  A new message must be added to every locale file (use `/pode-add-locale-message`).
- **Examples:** each script starts with the help header checked by `Contract.Tests.ps1`, then imports `$podePath/src/Pode.psm1` (the parent of the script's folder) if present, else the installed `Pode` module with `-MaximumVersion 2.99`. See `examples/Caching.ps1`.
- **Linting:** code must pass PSScriptAnalyzer with no findings, including the custom rule in `analyzers/` (which flags `New-Object`).
- **Line endings:** `.gitattributes` enforces CRLF only for `*.ps1`, `*.psm1`, `*.psd1` and `*.md`; leave other files' line endings as they are. Any file you create or edit must use CRLF; check with `git ls-files --eol <files>` that none you touched are `w/lf` or `w/mixed`.

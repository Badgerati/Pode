---
name: pode-add-locale-message
description: Add a new localised $PodeLocale message to every Pode locale file and use it in code. Use when Pode code needs a new error/exception or console message, or when a throw would otherwise use a literal string.
---

# Add a Pode locale message

Pode never throws or prints literal user-facing strings. Every message lives in `src/Locales/<culture>/Pode.psd1` and is read via `$PodeLocale.<key>`. `tests/compliance/Localization.Tests.ps1` fails if a key used in `src` is missing from `en`, if any locale's key set differs from `en`'s, or if any `throw` uses a literal string.

## 1. Check for an existing message

Search `src/Locales/en/Pode.psd1` for a message that already says what you need (many are generic with `{0}` placeholders, e.g. `timerParameterMustBeGreaterThanZeroExceptionMessage`). Reuse it if it fits.

## 2. Choose the key

- camelCase, descriptive, ending in `ExceptionMessage` for anything thrown, or `Message` for console/log text.
- Must be unique: grep all of `src/Locales/en/Pode.psd1` first.
- Use `{0}`, `{1}`… placeholders for values, filled with `-f`.

## 3. Add it to all 13 locale files

Cultures: `ar`, `de`, `en`, `en-us`, `es`, `fr`, `it`, `ja`, `ko`, `nl`, `pl`, `pt`, `zh`.

- Add the entry as the **last line** inside `@{ ... }` in each file, before the closing `}`.
- Align `=` with the surrounding entries' column, matching the existing formatting.
- `en` and `en-us`: the English text. `en` is British English, `en-us` American spelling where it differs (e.g. "serialisation" / "serialization").
- Other cultures: a real translation into that language, keeping placeholders (`{0}`), PowerShell/Pode names, parameter names, and technical terms (e.g. `ScriptBlock`, `Route`) unchanged.
- Quoting: single quotes by default. Use double quotes only if the text contains a single quote (as existing entries do), and then escape any `$` or backtick.
- Files are **UTF-8 without BOM, CRLF**. Edit them with the Edit tool so non-ASCII text (ja, zh, ko, ar…) and the encoding are preserved. Don't rewrite them with `Out-File`/`Set-Content` under Windows PowerShell 5.1.

## 4. Use it in code

Put the English message as a comment on the line above, describing the shape of the message:

```powershell
# [Timer] Name: Timer already defined
throw ($PodeLocale.timerAlreadyDefinedExceptionMessage -f $Name)
```

Always wrap the `throw` argument in parentheses.

## 5. Verify

- Run `Invoke-Build TestNoBuild -TestType Compliance` (or use `/pode-verify`).
- Confirm with `git ls-files --eol src/Locales` that every locale file is still `w/crlf`.

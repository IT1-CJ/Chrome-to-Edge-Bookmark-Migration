# Chrome → Edge Bookmark Migration

PowerShell script for IT teams migrating users from Google Workspace to Microsoft 365. Deploys via any RMM tool and runs silently in the user's context — no interaction required.

---

## What it does

1. **Finds** the user's Chrome bookmarks (checks `Default` profile first, then `Profile 1–9`)
2. **Backs up** the raw bookmarks JSON to the user's Desktop (timestamped)
3. **Exports** a portable HTML file to the Desktop (importable by any browser)
4. **Closes** Microsoft Edge gracefully before touching its files
5. **Backs up** any existing Edge bookmarks in-place
6. **Imports** Chrome bookmarks directly into Edge's profile

Both Chrome and Edge are built on Chromium and share the same bookmarks file format, so no conversion is needed — the file copies cleanly.

---

## Requirements

| Requirement | Detail |
|---|---|
| OS | Windows 10 / Windows 11 |
| PowerShell | 5.1 or later (inbox on all supported Windows versions) |
| Run context | **Logged-in user** — NOT SYSTEM. Profile paths (`%LOCALAPPDATA%`) must resolve to the correct user. |
| Chrome | Must have been launched at least once so the bookmarks file exists |
| Edge | Pre-installed (standard on Windows 10 1803+ and Windows 11) |

---

## RMM Deployment

### Command to run

```powershell
powershell.exe -ExecutionPolicy Bypass -File ".\Migrate-ChromeBookmarksToEdge.ps1"
```

### Run as

Set the RMM job to execute as the **logged-in user**, not Local System / SYSTEM account. Most RMM platforms expose this as a toggle on the job or policy:

| Platform | Setting |
|---|---|
| NinjaRMM | Run As → `Logged-on User` |
| ConnectWise Automate | Run As → `Logged In User` |
| Datto RMM | Run As → `Currently Logged In User` |
| Kaseya VSA | Run As → `Currently Logged In User` |

### What the RMM will capture

All output is written to stdout in a consistent format your RMM tool can log:

```
[2025-06-01 09:14:02][INFO] Chrome → Edge Bookmark Migration starting
[2025-06-01 09:14:02][INFO] User: jsmith | Machine: DESKTOP-A1B2C3
[2025-06-01 09:14:02][INFO] Chrome bookmarks found: C:\Users\jsmith\AppData\Local\Google\Chrome\User Data\Default\Bookmarks
[2025-06-01 09:14:02][INFO] Total bookmarks found: 147
[2025-06-01 09:14:02][INFO] JSON backup saved:  C:\Users\jsmith\Desktop\Chrome_Bookmarks_2025-06-01_0914.json
[2025-06-01 09:14:02][INFO] HTML export saved:  C:\Users\jsmith\Desktop\Chrome_Bookmarks_2025-06-01_0914.html
[2025-06-01 09:14:02][INFO] Microsoft Edge is not running.
[2025-06-01 09:14:02][INFO] Existing Edge bookmarks backed up: ...Bookmarks.PreMigration_2025-06-01_0914
[2025-06-01 09:14:02][INFO] Chrome bookmarks imported into Edge.
[2025-06-01 09:14:02][INFO] ─────────────────────────────────────────────
[2025-06-01 09:14:02][INFO] Migration complete.
[2025-06-01 09:14:02][INFO]   Bookmarks migrated : 147
[2025-06-01 09:14:02][INFO]   JSON backup        : C:\Users\jsmith\Desktop\Chrome_Bookmarks_2025-06-01_0914.json
[2025-06-01 09:14:02][INFO]   HTML export        : C:\Users\jsmith\Desktop\Chrome_Bookmarks_2025-06-01_0914.html
[2025-06-01 09:14:02][INFO]   Edge will load the imported bookmarks on next launch.
[2025-06-01 09:14:02][INFO] ─────────────────────────────────────────────
```

---

## Exit codes

Use these to build pass/fail logic in your RMM policy:

| Code | Meaning | Action |
|---|---|---|
| `0` | Success | Bookmarks backed up and imported into Edge |
| `1` | Chrome bookmarks not found | Chrome may not have been launched yet, or was never installed |
| `2` | Failed to parse bookmarks JSON | Bookmarks file may be corrupt or locked |
| `3` | Failed to write Desktop backup | Desktop path unavailable or permissions issue |
| `4` | Edge import failed | Desktop backup still available for manual import |

---

## What gets created on the user's Desktop

| File | Format | Purpose |
|---|---|---|
| `Chrome_Bookmarks_<date>.json` | Chromium JSON | Raw backup; can be used to restore bookmarks to Edge or Chrome manually |
| `Chrome_Bookmarks_<date>.html` | Netscape Bookmark HTML | Human-readable; importable into Edge, Chrome, Firefox, or any browser |

Both files are timestamped so repeated runs do not overwrite previous backups.

### Manual import from the HTML file (if needed)

If the automatic Edge import fails or a user needs to import on a different machine:

1. Open Edge and go to `edge://favorites/`
2. Click the **...** menu → **Import favorites**
3. Select **Import from other browsers** or **Import from file**
4. Choose the `.html` file from the Desktop

---

## File paths reference

| File | Path |
|---|---|
| Chrome bookmarks | `%LOCALAPPDATA%\Google\Chrome\User Data\Default\Bookmarks` |
| Edge bookmarks | `%LOCALAPPDATA%\Microsoft\Edge\User Data\Default\Bookmarks` |
| Edge pre-migration backup | `%LOCALAPPDATA%\Microsoft\Edge\User Data\Default\Bookmarks.PreMigration_<timestamp>` |
| Desktop JSON backup | `%USERPROFILE%\Desktop\Chrome_Bookmarks_<timestamp>.json` |
| Desktop HTML export | `%USERPROFILE%\Desktop\Chrome_Bookmarks_<timestamp>.html` |

---

## How the import works

Chrome and Edge both use the Chromium bookmarks format — a JSON file with this structure:

```
Bookmarks
├── roots
│   ├── bookmark_bar   ← Bookmarks toolbar
│   ├── other          ← Other bookmarks
│   └── synced         ← Mobile bookmarks
└── version / checksum
```

The script copies Chrome's file directly to Edge's profile directory. Edge reads it on next launch — the checksum embedded in the file remains valid because the content is unchanged.

Existing Edge bookmarks (typically just Microsoft's defaults on a fresh machine) are renamed to `Bookmarks.PreMigration_<timestamp>` before the copy, so nothing is permanently deleted.

---

## Troubleshooting

**Exit code 1 — Chrome bookmarks not found**

The script checks the `Default` profile and `Profile 1` through `Profile 9`. If the user has a non-standard profile name, locate it manually:

```
%LOCALAPPDATA%\Google\Chrome\User Data\
```

Each subfolder that contains a `Bookmarks` file is a profile.

**Exit code 4 — Edge import failed, Edge profile directory missing**

Edge creates its `Default` profile directory the first time it launches. If Edge has never been opened on the machine, the directory won't exist. The script attempts to create it automatically — if that also fails, have the user launch Edge once, then re-run the script.

**Edge shows no bookmarks after the script ran**

Edge was likely open during the import (or reopened before the file write completed). Re-run the script, or manually copy the JSON backup from the Desktop to:

```
%LOCALAPPDATA%\Microsoft\Edge\User Data\Default\Bookmarks
```

with Edge closed.

**User has multiple Chrome profiles**

The script imports the first profile it finds (Default → Profile 1 → …). If the user actively used a non-default profile, locate the correct `Bookmarks` file and run a manual copy to the Edge path above.

---

## Repository contents

```
├── Migrate-ChromeBookmarksToEdge.ps1   # Main migration script
└── README.md                           # This file
```

---

## Background — why this approach

During a Google Workspace → M365 migration, end users expect their browsing environment to carry over to Edge. The options are:

| Approach | Pros | Cons |
|---|---|---|
| Ask users to export/import manually | Simple | High support volume; many users skip it |
| Edge's built-in "Import from Chrome" UI | Easy for individuals | Requires user action; not scalable |
| **RMM script (this repo)** | Silent, scalable, logged, no user action | Edge must be relaunched once |
| Roaming profile / sync | Persistent going forward | Requires Entra ID sign-in to Edge; doesn't help for pre-migration bookmarks |

The RMM script is the right call for bulk rollout. Once users are on Entra-joined machines and signed into Edge with their M365 account, bookmark sync takes over for any changes going forward.

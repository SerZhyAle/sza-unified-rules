# ABOUT-PAGE - pointer

| Field | Value |
| --- | --- |
| Contract | `ABOUT-PAGE` |
| Version | 1.2, active |
| Home | the shared contracts catalog, domain `about-page/` (the path is in [CLAUDE.md](../../CLAUDE.md)) |
| Role | **consumer**: PQ Control Panel (`PQShell.exe`, `PQShellModern.exe`) and the `pq` command line. The owner is `shared` |

## What binds here

- Rules 1 to 5 bind both panels. Neither has a settings surface requiring a separate entry point: the **About**
  button of the legacy top bar opens `tools/harness/portfolio/gui/src/FormAbout.vb`, and the `Shell -> About..`
  command of the modern panel opens `tools/harness/portfolio/gui/modern/Ui/DoctorReportsAboutDialogs.cs`
  (`DoctorReportsAboutModel.cs`). English is their only shipped locale.
- Rule 6 binds `pq`: `pq -Help` (and a bare `pq`) prints the version and, in its description, the line
  `Author: Serhii Zhyhunenko - https://sza.od.ua`. `pq` has no `version` verb.
- Rule 7 does not apply: none of the programs has a watch app or a watch face.
- Rule 8 does not apply: it names the Windows products of the portfolio, and neither panel nor `pq` is among them.

## What this repo must do to stay conformant

- Each panel's version is the build's own: `PQShell.vbproj` and `PQShell.Modern.csproj` both read `CANON_VERSION`
  into `Version`. `pq` reads the same file at run time. None is typed by hand.
- The program page is the repository's front page - neither program has a row in `SITE-FAMILY-MAP` section 2 - and
  the documentation link is the portfolio guide on the same host. A row in that table, once there is one, replaces
  the program page.
- The author block carries the name and the site only.

## Evidence

- Legacy `PQShell.exe` and `pq -Help` read statically on 2026-11-27 (`CANONR-0251`).
- Modern `PQShellModern.exe` (`2026.12.25.6`) About dialog built, rendered live on `STAGING2` (`1920x1080` at 100%,
  125%, and 150% DPI in Light and Dark themes) showing version `2026.12.25.6`, author block, links, and working
  `F1` help routing to `dialog.about` on 2026-12-25 (`CANONR-0964`). Legacy `PQShell.exe` About capture and click
  verification of each link remain owed until legacy publication.

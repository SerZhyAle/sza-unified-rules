# Google Play - the first public presence of an Android product

Reference for `store-publish` (Leg 4) and `release`. Recorded from `deviceinfo_mob` on 2026-11-13 (DeviceInfo for
Android and Wear OS, overlay B), where every step below ran for real on the owner's order; written so
StreamsPlayer_mob, Tourist_mob, filler_mob and any new overlay-B product repeat it from this page and not from a copy.
Sections 0 to 6 cover what exists **before any bundle is uploaded**: the GitHub repository, the Pages site, the Play
Console app, the store settings, the listing, the form factors, and the notices to the family. Section 7 covers the
Play Developer API upload and its review boundary; section 8 covers publishing a full release through Play Console in
the owner's signed-in Chrome when no API publisher is used. Both release sections run only as part of an authorized release.
Section 9 covers an APK offered anywhere else: its signing key must be registered with Android developer verification.

First re-run: `streamsplayer_mob`, 2026-11-13. Three corrections from it are folded in below (S0060): what `.gitignore`
hides, the tracked `PLAN/` and `docs/` prose, and a Pages site that answers before its landing exists.

Second re-run, the same product (S0061): the second Play app, the sign-in declaration, the content-rating branches for
third-party content, the target audience rule, the Data safety form, the deep links that work, the owner's decision per
app and the gates after the first commit are folded in below.

Third re-run, `tourist_mob`, 2026-11-13 (S0063): the history of a repository that already had commits, the images of the push set, a site with no privacy page, the ephemeral-processing answer, the activity category, the target audience before any rating, the queue robot during the push, the gates that run without the plugin, the plugin path, and the console details of the Wear OS step, the asset panel and the screenshots are folded in below.

Fourth re-run, `filler_mob`, 2026-11-13 (S0065): an earlier removed app of the same product on the account, an unborn branch, a product whose code is not ported yet, a console id bound before its build, the read-back of typed console values, a transient git lock, and the price words that the listing check flags are folded in below.

This file is read from the plugin cache, whose version folder changes with every deploy. Resolve the plugin root from `~/.claude/plugins/installed_plugins.json` (the `sza@sza-unified-rules` entry) or `~/.gemini/config/plugins/sza`, never from a hard-coded version; the `spec-draft` skill's Step 0 does the same.

## The one-way steps

Each binds a frozen anchor, accepts terms or publishes something. **Each needs the owner's explicit yes in chat at that
moment, even when the order covers the whole run** - an order that says "set it all up" is not the yes for a legal
declaration.

| Step | Why it cannot be undone |
| --- | --- |
| The package name in the Play create-app form | The application id is bound to the account from that click - a frozen anchor earlier than the first upload |
| Pricing "Free" | A published free app can never become paid |
| The Developer Program Policies and US export laws declarations | Legal declarations |
| The IARC terms of use in the content rating questionnaire | Accepted terms |
| The Wear OS review policy opt-in | A policy agreement |
| A public GitHub repository and a Pages deploy | Outward-facing: the order must name them ("create the repository on GitHub on my behalf"). Everything tracked, including the prose of `docs/`, becomes public |

## Order, and why

1. **Decide in the repository first** (a ticket on the day, the S0008 shape in `deviceinfo_mob`): application id,
   license, remote name, channel and site pages. The id is the one that cannot be revised after
   step 4. The console may bind the decided id before the build carries it (section 0).
2. GitHub repository. 3. Pages site. 4. Play Console app. 5. Notices to the family. 6. Records.

Pages comes before the console because the console wants the privacy policy URL answering 200; the store contact website
and the repository homepage wait for the landing (section 2), so Pages may go live with the privacy pages alone. The
family notices come last because a notice names URLs that must already answer.

## 0. Preconditions in the repository

- Owner decisions recorded: application id, license, remote name, channel and site pages. The specification workspace
  and its archives stay ignored and untracked, including in repositories that previously published them
  ([REPOSITORY_LAYOUT.md](../../../rules/REPOSITORY_LAYOUT.md) role map).
- **The console may bind the decided id before the build carries it.** On the filler_mob run the build still carried a
  provisional id (`com.sza.filler.provisional`) under a release guard that refuses release packaging while the id ends
  in `.provisional`, and the console app was created with the decided id, which binds it. The build switch stays with the
  release ticket, because it lifts the guard and needs a build. The record names that ticket, and no bundle goes to the
  console under the provisional id.
- **The product's own publication tickets come first.** Read them before the first push. A product that already has
  publication tickets (GitHub, Play, family links) carries open owner inputs in them: what is public, the history shape,
  the support route, the AI line, the app access, the watch face, the audience, the graphics. Ask all of them in one
  batch, then push.
- **Count the Play apps.** A product with a second package id (a watch face, a companion app) is a second Play app: its
  own create-app form (the package name binds there), its own declarations, IARC questionnaire and Data safety form. Ask
  for the second app explicitly, as FastMediaSorter does; do not infer it from the tree.
- **A product whose code is not ported yet.** Its source manifest is the first input of the privacy page, the Data safety
  answers and the listing, but the order describes the finished product ([surface checks](../../feature-to-site/SKILL.md#before-you-ship)), while the
  [release privacy checks](../../release/SKILL.md#before-you-ship) need the page
  and the form to match what ships. On the filler_mob run the one empty activity had no permission and no INTERNET, while
  the upstream code the port carries uses a system folder picker with a persistable grant, an app-specific external files
  directory and StatFs, and has no service and no network. So audit the upstream source the port carries as well, and write
  into `docs/play/PLAY_DATA_SAFETY.md` the clause that a port adding a permission, a library, a service or a network call
  changes the page and the form in the same edit.
- `.gitignore` carries the signing leak globs (`*.jks`, `*.keystore`, `keystore.properties`, and the like),
  `local.properties`, `build/` and `temp/`. The canon's `*token*` and `*secret*` globs stay, with a narrow per-file
  negation for any product source they hide (step 1.2).
- `site/` holds the privacy pages in every shipped locale, and the rendered landing once it exists; the renderer has a
  byte-exact `-Check`. A product with no landing yet goes ahead with the privacy pages alone (section 2, step 5). A product
  with no privacy page at all needs the minimum of [SITE_CONFIGURATION.md](../../../rules/SITE_CONFIGURATION.md) section 6.
  The page text comes from a permission and network audit of the source manifest of every source set (variant removals
  with `tools:node="remove"` included) and of the network code. A merged manifest left in `build/` by an earlier build is
  stale - it lacks permissions added since - and is not the audit's source.
- `docs/play/PLAY_LISTING.md` (the texts per locale and the console fields) and `docs/play/PLAY_DATA_SAFETY.md` (Data
  safety, App content and IARC answers) are the single sources; the 512 icon and the 1024x500 feature graphic are render
  targets of the product's store-asset renderer.
- **Hold the queue before the first push.** A portfolio-queue robot may still write into the tree while the import is
  prepared: on the Tourist_mob run it created eight tickets during the run, and one of them failed the docs style gate
  minutes before the import commit. Check `pq` for the project and hold it (`pq hold <key>`, see the
  [portfolio-queue](../../portfolio-queue/SKILL.md) skill), or state in chat that the import takes whatever is on disk.
  Rerun the product's gates immediately before `git add -A`.

## 1. GitHub repository (about 5 minutes)

1. `gh auth status`, from the PowerShell tool on the reference machine - `gh` is not on the Git Bash PATH there. Clear
   a stale `GITHUB_TOKEN` first ([GITHUB_INTERACTION.md](../../../rules/GITHUB_INTERACTION.md) section 5). The `gh` token
   there has the scopes `repo, gist, read:org` and no `workflow`; pushing `.github/workflows/*` still worked because
   `git push` goes through Git Credential Manager (`credential.helper=manager`), whose token carries it. These are facts
   of that machine; another machine shows the same symptoms in the same places.
2. Scan what `git add -n .` would stage: no file over 300 KB, no private key, token or password pattern (a test fixture is
   the only expected hit), no `*.jks`, `*.keystore`, `*.p12`, `*.pem`, `*.apk` or `*.aab`; `gradle-wrapper.jar` is expected.
   Three more scans, each a finding when it hits:
   - **What `.gitignore` hides.** `git add -n .` cannot show an ignored file, so the clone that will exist after the push
     is checked from the other side: `git ls-files --others --ignored --exclude-standard --directory` lists the ignored
     files on disk (fully ignored directories collapse to one line). Read it for source, tests and fixtures. The leak
     globs `*token*` and `*secret*` hid `RoomSecretStore.kt`, `UiSizeTokens.kt` and its test on 2026-11-13, and the `*.p12`
     glob hid the self-signed test identity of a TLS test: a fresh clone would not have compiled. `check-compliance.ps1`
     names the first kind as `SZA-SEC05`; the fix is a narrow per-file negation with a why-comment, the glob stays
     ([REPOSITORY_LAYOUT.md](../../../rules/REPOSITORY_LAYOUT.md) "Secrets"). A test identity that is tracked on purpose
     raises `SZA-SEC01` until a dated exemption in `.sza-canon.json` says why.
   - **Prose that becomes public.** The scan covers the text of `PLAN/` (when it is tracked) and `docs/`, not only code: a
     private address can sit inside an owner quote in a ticket (one was found in a ticket of `streamsplayer_mob` and
     redacted before the push). `git grep --no-index --exclude-standard -I -n -o -E
     "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}" -- PLAN docs` lists every address in the push set, before the
     first commit and after it (drop `--no-index --exclude-standard` once tracked); then grep for the owner's own
     phone, street and machine paths, which only the owner can name. The commit author address is the owner's own git
     setting, the same in every public repository, and is not a finding.
   - **Specification workspace.** Ignore the configured workspace and archive, then untrack any tracked files with
     `git rm -r --cached` for those paths. Keep the working files and verify the index and ignore rules.
   - **Images.** Look at every image in the push set, montaged to save turns: a capture can show what no text scan finds.
     On the Tourist_mob run an emulator's notification shade showed the emulator's signed-in Google account name, and a
     location capture was safe only because its ticket recorded a fixed `geo fix`. Record a disposition for each image.
   - **The history.** A push carries every commit, not only the tree: an address removed from a ticket stays in each
     commit that carried it. Before the first public push, list the commits with `git rev-list --all`, and the commits
     whose diff adds or removes a match with `git log --all --oneline -G "<pattern>"` (the pattern of the prose scan
     above). Where the history holds a match, redact it without touching the working tree, which may hold other sessions'
     edits and makes `git filter-branch` refuse: first `git bundle create <file outside the repository> --all`; then for
     each commit in order, `git read-tree` into a temporary `GIT_INDEX_FILE`, `git update-index --cacheinfo` with the
     redacted blob, `git write-tree`, and `git commit-tree` with the already rewritten parent (`-p`) and the original
     author and committer names, emails and dates (`GIT_AUTHOR_*` and `GIT_COMMITTER_*` from `git show -s --date=raw`);
     finally `git update-ref` with the old value. The gates of step 3 run again after the rewrite, as in step 7.
3. Fast gates green before the first commit: the landing `-Check`, the spec-catalog validator, the release-queue
   validator, and `check-compliance.ps1` (its parameter is `-RepoRoot`, not `-Root`).
4. Write the commit message to a file and run `git commit -F <file>`: a PowerShell here-string piped to `git commit -F -`
   arrives as a pathspec argument and fails. The co-author trailer goes in the message.
   - **Unborn branch.** A repository that `git init` created may have no commit yet and an unborn branch named `master`,
     while this runbook pushes `main`. Before the first commit, run `git branch --show-current`; if it names `master`, run
     `git symbolic-ref HEAD refs/heads/main` first. A rename after the push would have to move the remote's default branch
     as well. (filler_mob, 2026-11-13: the `.git` folder had no commit.)
   - **Transient index lock.** Right after `git add -A` on a Windows checkout, `git commit` can fail once with
     `Unable to create .git/index.lock: File exists`; a second later the lock was gone and the same commit succeeded
     (filler_mob, 2026-11-13). Look at the lock first: its age, and whether a git process is alive (`filedo query processes --name git.exe --json` in the
     PowerShell tool; native fallback when FileDO is absent: `Get-Process git`). Retry once. Never delete the lock blindly, because a live process may own it.
5. `gh repo create <owner>/<Name> --public --description "<category-first description>" --source . --remote origin`, then
   `git push -u origin main`. **`--homepage "https://<owner>.github.io/<Name>/"` only when the landing already answers
   200** (the Pages site root answers 404 until a landing exists, section 2); otherwise leave the homepage empty and set it
   later with `gh repo edit --homepage <url>`.
6. `gh repo edit --enable-wiki=false --enable-projects=false --add-topic <up to 20 topics>` ([PROMOTION.md](../../../rules/PROMOTION.md)
   on repository metadata). License detection (`gh api repos/<owner>/<repo>/license`) answers within a minute.
7. Run the step 3 gates again after the first commit. Until a commit exists, a gate that compares with HEAD reports
   COULD NOT VERIFY; the first commit turns it into a real check ([NEW_PROJECT_CHECKLIST.md](../../../rules/NEW_PROJECT_CHECKLIST.md)
   section 6).

## 2. GitHub Pages from `site/` (about 5 minutes)

1. Copy [templates/github-pages.yml](../../../templates/github-pages.yml) to `.github/workflows/pages.yml`: it triggers on a
   push to `main` that touches `site/**`, the site tooling or the workflow itself, plus `workflow_dispatch`; the `check`
   job runs the renderer's `-Check`, and the `deploy` job (`needs: check`) runs `configure-pages@v5`,
   `upload-pages-artifact@v3` (`path: site`) and `deploy-pages@v4`
   ([SITE_CONFIGURATION.md](../../../rules/SITE_CONFIGURATION.md) section 4).
   Any gate that the `check` job calls must run without the plugin, because the runner has none: the Tourist_mob docs
   gate is called with its `-NoHarness` switch. A gate that needs the installed plugin cannot run there, so give it a
   no-plugin switch and call that.
2. **Trap: `core.autocrlf` on the Windows runner.** It checks out with `core.autocrlf=true`, so LF render targets become
   CRLF and a byte-exact `-Check` fails in CI while it passes locally. The template's first step of the check job is
   `git config --global core.autocrlf false`, before `actions/checkout`.
3. Enable Pages with the workflow build type: `gh api -X POST repos/<owner>/<repo>/pages -f build_type=workflow`. The first
   push run may start before Pages exists; re-run it or push again.
4. Watch: `gh run watch <id> --exit-status`; on failure `gh run view <id> --log-failed`.
5. Verify every page and asset with `curl -s -o /dev/null -w "%{http_code} %{url_effective}\n" -L <url>`, then every external
   link the pages carry (extract each `href` and `src` from the live HTML). The one expected non-200 is the Play button,
   until the listing is published.
   **A site with no landing yet.** The root `https://<owner>.github.io/<Name>/` answers 404 while the pages beside it
   (`privacy.html` and its locales, `sitemap.xml`, `robots.txt`) answer 200 - measured for `streamsplayer_mob` on
   2026-11-13. That is a valid state: Pages goes live with the privacy pages alone, which is all the console needs. The
   repository homepage and the Play "website" field (step 3.4) stay **empty** until the root answers 200; the
   product's landing ticket sets both, and the hub card and the notices of section 5 wait for the same 200.

## 3. Play Console app (about 40 minutes in the owner's browser)

A personal developer account with the owner signed in; Claude in Chrome tools did the clicking on 2026-11-13. App pages
live under `/console/u/0/developers/<accountId>/app/<appId>/`. **Guessed paths redirect to Home** (`main-store-listing`,
`advanced-settings`, `app-content/finance-declaration`): navigate through the dashboard and the App content overview
(`app-content/overview`) and click "Start declaration" instead. These paths open their page when typed directly (the
2026-11-13 run): `app-content/privacy-policy`, `app-content/ads-declaration`, `app-content/testing-credentials`,
`app-content/target-audience-content`, `app-content/data-privacy-security`, `app-content/ad-id-declaration`,
`app-content/government-apps`, `app-content/finance`, `app-content/health`, `app-content/content-rating-overview`; and
`store-settings` and `advanced-distribution?tab=releaseTypes` (the form factors). The redirect note holds for every other
slug.

**Read every typed value back.** After typing into a console field, read the field's value before saving, not only the
character counters of a listing field. On the filler_mob run, select-all and typing over the contact email in the IARC
questionnaire left a stray character in it; only a triple-click, Delete and a retype fixed it. Read the value, not the count.

1. Search the account's app list for the name first, so there is no duplicate app. **An earlier app of the same product is
   a finding, not a duplicate to skip.** When the search finds an app with another package id that is removed or
   unpublished, open its Policy status before the create-app form and tell the owner what it says. The owner's earlier yes
   for the package name did not know it, so the one-way yes of step 2 is asked again with that fact in hand. A corrected new
   version is allowed; re-publishing the violation is not. The console shows only the generic policy line, so the original
   notice - in the owner's mailbox - is read before the first "Send for review" (section 4). Creating the draft app sends
   nothing for review. (filler_mob, 2026-11-13: an app of the same name from 2018, "Removed by Google", Policy status "Not
   adhering to Google Play Developer Program policies", rejected on 2018-06-07.)
2. **Create app.** App name (30 characters); the package name - the form asks for it at creation and has "Check
   availability" (ONE-WAY: the application id is bound to the account from this click); default language `en-US`; type
   App; Free (ONE-WAY); the declarations - Developer Program Policies and US export laws (ONE-WAY: ask). Google adds an
   automatic installer check, on by default; leave it. **Before this form**, read the planned title and short
   description for price and promotion words - "free", "best", "#1", "new" and the like - even when the word names a
   technical thing; step 5 has the flags that follow.
3. **App content**, each item saved separately ("Change saved. Send for review in Publishing overview"), from
   `PLAY_DATA_SAFETY.md`. Verify each claim against the product before declaring it - the manifests and dependencies, not
   memory.
   - Privacy policy URL: the hosted page, which must answer 200 first.
   - Sign in details (formerly App access): "No" when no part is restricted. An app with a server-side feature has a
     restricted part: the console requires the "full access" checkbox, and the review login is entered by the owner.
     Target audience and the Data safety submit stay locked until Sign in details is saved. The agent never types the
     review login or password, so this is an owner step that blocks three items at once: say so up front and do the
     other declarations first. The "Any other information" field takes 500 characters; leave room in it for the owner's
     server address.
   - Ads: No.
   - Target audience: the owner's choice for this app, asked per app and never carried over from another app's answer.
     A choice that differs from the owner's latest stated decision was refused by the auto-mode safety classifier until
     the owner answered it explicitly. Answer it after the content rating: when the ESRB rating is Teen or higher, the
     console disables the groups under 13. On a brand-new app, before any questionnaire, the page already disables those
     groups: the unrated default is Teen or higher. When the app wants them, file the content rating questionnaire first.
     Then a summary step, then Save.
   - Advertising ID: No - after checking that no `AD_ID`, ads, Firebase or analytics is in the manifests or dependencies.
   - Government apps: No.
   - Financial features: "My app doesn't provide any financial features" (bottom of the list), Next, Save.
   - Health apps: "My app does not have any health features" - after checking there is no `BODY_SENSORS` permission, no
     `ACTIVITY_RECOGNITION` permission and no step-counter sensor in the manifests and dependencies - Next, Save. Health is
     not only body sensors: a phone step counter (steps and cadence tiles) is "Activity and fitness". A ticked feature
     opens a second step, "Regional requirements" (nothing was required on the 2026-11-13 account), then Save.
   - Data safety: Overview Next, then "Does your app collect or share any of the required user data types?" No, Next; the
     preview reads "No data collection declared / No data shared with third parties"; Save. The Data safety form is one form per app, with no form-factor choice: the phone and Wear OS share it, so a source that says to fill each form
     factor separately is wrong. When data is declared, the per-type questions (collected or shared, ephemeral, optional,
     purposes) open from "Open <type> questions"; the Data types step is an accordion that shows only the open section's
     checkboxes. "My app does not allow users to create an account" then asks whether users log in with outside accounts
     and how accounts are created. Ephemeral processing does not change the store preview: declaring precise location and
     in-app search history as collected, not shared, processed ephemerally still shows "No data collection declared / No
     data shared with third parties", because Play does not show ephemerally processed data on the listing. The deletion
     question is optional, and its third answer is "No, but user data is automatically deleted within 90 days". A "not
     collected" answer must hold by construction: the FastMediaSorter answer rests on a tile-quantized coordinate, and a
     full-precision fix sent to a third-party API is declared as collected - the owner's rule is to declare strictly by
     the facts.
   - Content rating: Start questionnaire; the product contact email; category "All Other App Types"; the IARC terms of use
     checkbox (ONE-WAY: ask); downloaded content No, user content sharing No, online content No, age-restricted products
     No; then Miscellaneous - location sharing No, digital purchases No, cash rewards or NFT No, web browser or search
     engine No, news or educational No; Save (Next stays disabled until Save), Next, Summary (Everyone, L for all ages on a
     device-information utility), Save. **A fresh questionnaire per app, never a copied rating id**
     ([SECURITY_AND_PRIVACY.md](../../../rules/SECURITY_AND_PRIVACY.md) section 5). An app that plays
     third-party content does not get the utility answers. "Online content: Yes" opens the violence, sexuality, language
     and controlled-substance branches, and each has follow-ups that appear as you answer: click each question, because
     answering by radio index misfires. Check the catalog for adult content before answering: "pornographic: Yes" puts
     the app outside Play policy. Measured on 2026-11-13 for an app with 37 audio stations in an adult rubric and no
     pornographic video, the result for the "can provide access" answers was ESRB Teen with "Diverse Content: Discretion Advised", PEGI Parental guidance, USK 16, ClassInd 16 and IARC 12+, not Mature. Answer honestly.
   - The overview then reads "You're all caught up".
4. **Store settings.** App category (a dropdown, the option is near the end - Tools for a utility), Save; the store listing
   contact details: the product email and the **website - the product landing, not the repository**, Save; with no landing
   yet (section 2) the website field stays empty; its `https://` placeholder is not a value, so leave it as it is. External marketing is left on.
5. **Default store listing** (`store-listings/default/edit`, reached from the dashboard "Set up your store listing"):
   - Set the short and full description with `form_input` on the field refs; the counters confirm the value registered.
   - App icon: "Add assets" opens a side panel whose single hidden `input[type=file]` is not multiple - **upload one file
     per call**: the icon first, then click the feature graphic's "Add assets" and upload the 1024x500 file. The side panel stays open over the form until its own close is clicked.
   - **Price words.** The console's automated check does not read "Free space" as a technical term: on the filler_mob run the
     title "Filler: Fill Free Space" and the short description "Fill a storage's free space .." were flagged under App quality guidance
     ("app name: Should not use keywords that indicate price or promotion"; the short description guideline). The
     flags show only in the listing editor, not at create-app. After the first listing save, read the editor for "App quality
     guidance" lines; a save of a clean text makes them disappear, and the replacement wording is the owner's to choose, so
     ask it with the other open inputs.
   - "Save as draft" (Next belongs to the review step, which requires the mandatory AI asset declaration - see section 8).
   - Languages: the language chip, Manage languages, search and tick each shipped locale (`ru-RU`, `uk` on the reference
     product), Apply; fill each language's name, short and full description, "Next language", Save as draft. Graphics fall
     back to the default language unless a translation holds its own copies (section 8). One "Save as draft" saves every language at once. A translated listing inherits the default
     language's screenshots, and the first edit copies them into that language (on the Tourist_mob run, 10 / 8 in `ru-RU`
     and `uk`, which blocked every save). Removing them returns the language to inheritance; uploading the language's own
     files then replaces the inherited set. Give localized captures distinct file names (`ru_01_<name>.png`,
     `uk_01_<name>.png`), because the panel identifies thumbnails by file name.
   - Phone screenshots (2 to 8, 16:9 or 9:16, 320 to 3840 px) are required to finish the listing and come from a real
     device check; the dashboard stays at 10 of 11 setup tasks until then. The screenshot panel's file input accepts several files, but they
     land in upload-completion order, not in the order given: drag the thumbnails in the section to reorder (a left-click
     drag works), or upload one file per call.
   - **Storefront card check:** apply the portfolio storefront card rules ([PROMOTION.md](../../../rules/PROMOTION.md) §2,
     [UI_UX.md](../../../rules/UI_UX.md) §8) - the 80-char short description leads with verb + user outcome without
     repeating the app title or naming `"Android"`, and the first phone/tablet/watch screenshots show the primary task
     populated with realistic localized demo content (never empty states, welcome placeholders, or settings dialogs),
     visually checked at card scale in EN/RU/UK before review.
6. **Wear OS.** Test and release, the form factor chip, Manage form factors (Advanced settings, the Form factors tab), "Add
   form factor", Wear OS. The console then lists three steps: Wear OS screenshots for every listing, a Wear bundle on a
   testing track, and the opt-in to the Wear OS review policy (ONE-WAY: ask). The third step stays locked until the first two are done, so a
   pre-upload run never reaches it. Android XR shows as Active by Google's default;
   leave it - never shrink reach ([PLATFORM_OVERLAYS.md](../../../rules/PLATFORM_OVERLAYS.md) Overlay B). The asset side panel stays bound
   to the section it was opened for: a click on a collapsed section's hidden "Add assets" does not rebind it. Expand the
   section and click its visible "Add assets" first, or the Wear OS screenshots land in Phone screenshots ("10 / 8, Too many images", and the save fails).

## 4. Not part of this run

The upload keystore, the release bundles, the app signing key import at the first upload, any track release and any "Send
for review" - the release, with its pre-flight and its update-over-a-prior-install proof. Where section 3, step 1 found an earlier removed
app of the same product, the release reads that app's original notice first and checks the new listing against it before the
first "Send for review": a corrected new version is allowed, re-publishing the violation is not. The account-level "Declare your
trader status" banner belongs to the owner, not to a product (the dates are below). The console
shows setup finished only after the screenshots exist.

The account-level dates of the Play policy announcement of 2026-10-29 (Play Console Help, answer 18100766) are the owner's
too, none a product's:

- **Trader status:** the declaration opens in November 2026, and every existing account answers it by 2027-02-01 (Help answer
  17594752; missing it risks blocked app updates). A trader also confirms each app under App content, and from 2027-03-01
  users see a trader's contact details and terms-of-service link.
- **Japan:** a seller into or out of Japan completes the authorization by 2026-12-01, or payments are held globally
  (Payments Center answer 17595997).
- **Play Age Signals:** the API is open to every developer; it is how a product tailors features and content by age.
- **App quality:** the memory and code-optimization requirements bind from 2027-02-15 (Help answer 19029379). Unlike the
  dates above they are per product: the release checks code coverage before every upload and records the Android vitals
  memory figures after it ([release](../../release/SKILL.md) Phase 2 and Phase 8).

Permission declarations are per product, not per account: the restricted permissions, their dates and the system alternative
that comes first are in [SECURITY_AND_PRIVACY.md](../../../rules/SECURITY_AND_PRIVACY.md) section 3, and each product's
merged manifest is checked against them at its pre-flight.

## 5. Notices to the family (about 10 minutes)

1. **Canon:** one `spec-draft` ticket refreshing `rules/contrib/<repo>.md` and the product's channel-matrix row.
2. **Hub** (the SITE-FAMILY-MAP owner): the new row and a hub card - entered only after the product's URL answers
   (rule 5 of that contract) and, by the owner's word, after the Play listing is published; the card links the landing
   first, then the listing.
3. **Every product in the map's consumers line:** one ticket to add the new tool to its footer grid from its own source
   (dictionary, footer template, generator) - no body cross-link (rule 4 of that contract).
4. **`spec-draft.ps1` and a profiled project with no `PLAN/TICKET_TEMPLATE.md` (the hub and OneClickRunner were,
   on 2026-11-13):** refused until S0098 (2026-11-17), when the owner ordered the fallback the plain-capture path
   already takes - `capture-draft.ps1` now lays the ticket out from the canon's scaffold template and prints a line
   saying so; the profile's numbering, grammar and archive are untouched, and giving the project its own form stays
   `init-task-flow`'s call (the owner's). A profile with no **ledger** is still refused (exit 2, the half-set-up
   guard): the way through is the owner's - either the scaffold (`init-task-flow`, which also renders launchers and
   queue files there), or write the ticket by hand as `PLAN/<next id>_<slug>.md` from the canon template, which the
   portfolio queue sync registers (TASK-FLOW rule 65 - a ticket file written to `PLAN/` with no ledger row is
   registered by the sync, where the profile says so). A project with no profile at all is not refused: it gets a
   plain capture.

## 6. Records in the product repository

`CLAUDE.md` (the remote, Pages and the console app as dated facts), `docs/RELEASE.md` (the owner steps: what is done and
what remains), `docs/play/PLAY_LISTING.md` (website = the landing) and the release ticket's DO list.

## 7. Publishing a release through the API

This procedure applies to every Android product shipping to Google Play, including a phone app, a Wear OS app and a
watch face. The `release` skill supplies the release spine and pre-flight. Apply the `GOOGLE-PLAY` requirements,
including the 0.4 amendment (section 8). Use the API for signed AAB transfer after the checks below. Use Play Console
for app setup, App content declarations and the review or publication actions the release requires.

**Managed publishing is OFF across all nine portfolio Play apps** (switched off across the eight remaining apps on
2026-12-16; `com.sza.knc` already had it off; proposed in `GOOGLE-PLAY`
`PROPOSAL-2026-12-16-managed-publishing-off-and-lifecycle-api.md`, pending). No Play Developer API method publishes
changes held under managed publishing (Android Publisher API v3 discovery revision `20261215`), and approved changes
publish automatically with no "press Publish" step - **sending a production release for review is the last
owner-controlled point**.

**One release train, one review submission.** The phone bundle, the Wear bundle and the listing changes of one release go
together: one edit and one successful commit per application id, so Google opens one review for that batch. Never send a
second submission for the same application id in the same train - each one restarts the review, and the previous release
waited 11 days for it. The commit guard in step 6 refuses a commit while a review is open; this rule keeps a train from
ever needing that refusal. A watch face with its own application id is a separate app with its own edit and review, so it
is committed in the same work session, right after the other members of the train, and never held back for a later
release.

1. **Bind the release.** The owner must have ordered this exact release. Require a written pre-flight PASS for the
   version and each artifact, the frozen application id and upload signer, monotonic version codes, no reach regression,
   the current target-API requirements, and the applicable `GOOGLE-PLAY` checks. For any Android bundle, run [check-gson-keep.ps1](../../../tools/check-gson-keep.ps1) (exit 1 stops the upload: Gson below 2.11 with TypeToken and no R8 keep rule). For every signed bundle of the train, Wear and watch-face bundles included, run [check-play-dex-coverage.ps1](../../../tools/check-play-dex-coverage.ps1) with `-Kind app` or `-Kind game` (the Store-settings category): any exit but 0 stops the upload - more than 10 MB of code (a game: 50 MB) with a figure under 25% in optimization, shrinking or obfuscation, no R8 report above the threshold, or figures that cannot be read. For any module declaring
   `android.hardware.type.watch`, run [check-wear-splash.ps1](../../../tools/check-wear-splash.ps1) and
   [check-wear-scrollbar.ps1](../../../tools/check-wear-scrollbar.ps1) before uploading any Wear OS bundle (exit 1 stops
   the upload on WO-V15 splash violations or scrolling screens/layouts lacking a scroll indicator; for visual splash frame
   proof without a full build, use the resource-only emulator probe recorded in the Android type memory `splash-screen-proof-without-build`), verify each
   Wear target reports `round` (never `hw.lcd.circular=false` / `notround`) via
   [check-wear-round-avd.ps1](../../../tools/check-wear-round-avd.ps1) (`dumpsys activity configuration` `round` and
   `ro.boot.emulator.circular=1`), and pass the blocking `GOOGLE-PLAY` rule 24 ("Watch shapes", `WO-V16`) round-shape
   walk on glass for every Wear OS artifact: store flavor (minified release build), default font size, both round sizes
   (`192 dp` and `227 dp`), mid-gesture included, covering every screen and every reachable state (modes behind a switch,
   locked or overlay states, secondary tiles, and the longest shipped languages) with one capture per state and an
   explicit walked screen-and-state list recorded as evidence; a walk recorded without that list (or run on a `notround`
   target) counts as not run and stops the upload, while unchanged sections from a valid prior `round` walk carry
   forward via [check-walk-scope.ps1](../../../tools/check-walk-scope.ps1) with the diff reason recorded (see
   [release](../../release/SKILL.md#phase-2---pre-flight-gate-pay-locally-before-you-pay-ci) Phase 2).
   Run [check-wear-listing-surfaces.ps1](../../../tools/check-wear-listing-surfaces.ps1)
   (`pwsh -NoProfile -File <root>/tools/check-wear-listing-surfaces.ps1 -RepoRoot <repo>`, or `-ManifestPath <merged store manifest>`)
   to verify that every listing language's full description names each Wear OS surface declared in the watch bundle's
   manifest (tile services with `androidx.wear.tiles.action.BIND_TILE_PROVIDER`, complication data sources, watch faces)
   and claims none it does not ship. Local mode gates the texts written when the API edit writes the checked listing
   descriptions in the same edit as the bundles; when the edit does not write listing texts (or as post-edit read-back before
   sending for review), run `check-wear-listing-surfaces.ps1 -RepoRoot <repo> -Live` (transient `edits.insert` ->
   `edits.listings.list` -> `edits.delete` under the `GOOGLE-PLAY` section 9 per-application lock) to verify what Play
   actually holds; a miss or live read failure (exit 1 or 2) blocks sending the batch for review.
   Before uploading any bundle, require a passing per-module device walk on universal APKs built from the signed release AABs
   (update over published build, clean-install first launch, every activity, and main data flows - never debug builds
   alone; see [release](../../release/SKILL.md) Phase 2 and
   [RELEASE_AND_DISTRIBUTION.md](../../../rules/RELEASE_AND_DISTRIBUTION.md) §2). Identify the
   exact signed AAB and localized release notes from the release's own sources. A missing input or an unproven check
   stops the upload.
2. **Bind access and check the publisher.** Use a service account authorized to upload and commit for every target app.
   The shared release probe and new or updated publishers use `SZA_PLAY_SERVICE_ACCOUNT_JSON` to locate the key file
   outside every repository. Keep key contents out of logs and commits. A successful track read establishes read access
   only. Before opening the publishing edit, confirm that the client can send the required review guard in step 6 and
   handle every artifact and track of the intended batch in a single edit. Stop if the client lacks either capability.
3. **Serialize work by application id.** Coordinate one work session for each app across publishers, Play Console writes
   and readers that open edits. A new edit replaces the same API user's active edit. Edits from different users can
   coexist until one commits, and a Console write invalidates API edits for the app. Finish and delete any transient
   track-discovery edit before opening the publishing edit. Treat an edit-deleted response as invalidation and reconcile
   which operation changed the app state before proceeding.
4. **Select the app, tracks and review batch.** Record the intended package, signed AAB, version code, release notes and
   exact track id per artifact. Confirm each track against the target app before opening the publishing edit. Google's
   guide lists `qa` and `wear:qa`, and `GOOGLE-PLAY` rule 12 cites `wear:internal` in its observations. First
   testing uses the applicable internal track. Phone and Wear changes in the same release for one application id share
   one edit and one successful commit. A watch face with its own id has its own edit and review batch. Apply rules 28-31
   when planning separate phone and Wear releases for a shared id. Check Publishing overview for pending Console changes
   that an automatic commit would send for review. Stop if that batch differs from the owner's release order.
5. **Stop before unsupported first use.** For each application id, record evidence of an accepted prior artifact. Stop
   before API bundle upload and commit if that history is missing. Google's edits guide describes a first APK in Play
   Console. First-AAB acceptance through the API remains **Unverified**, including on an app whose tracks read empty.
   Compare the merged release manifest with the previous release for new foreground-service types and permissions.
   Save and confirm each required new declaration in App content before upload, outside any API edit. If the form is
   unavailable or cannot save, stop before the API write sequence. Delete an already-open edit or let it expire before
   any Console save. An API `draft` becomes inspectable after commit. Form visibility during an uncommitted upload and
   acceptance of a first draft commit before declaring remain **Unverified**. Use draft and held commits only after the
   first-use checks pass. A documented Console bootstrap needs separate authorization for the exact release and its
   uploads, saves, commits and review submission. Record the observed results before resuming the API path.
6. **Prepare and commit once.** In one edit, upload the same-app bundles, attach each to its chosen track with the release
   notes, include changed listing content and validate when supported. When updating or re-entering listing copy without
   a new bundle, diff the repository's listing files against the tag of the release under review and send only what that
   build ships (section 8). If a version code is already present, verify the
   stored artifact's identity before using it. Immediately before each commit request, verify the authorized batch and
   confirm in Publishing overview that the entire app is clear of review, including other tracks and Console-only changes.
   Send `changesInReviewBehavior=ERROR_IF_IN_REVIEW` on the automatic commit and on the held fallback. Use the fallback
   with `changesNotSentForReview=true` only after the refusal that names that parameter under `GOOGLE-PLAY` rule 18.
   An active or unknown review, missing guard or `CHANGES_ALREADY_IN_REVIEW` stops the commit path. Record the edit and
   its ownership, the review observation, guard, mode and result. A lost or indeterminate commit response requires
   independent read-back before another release action. Never retry that commit. An edit-based read waits until the
   publishing edit has ended.
7. **Read back and prove.** After the edit ends, verify each package, exact track, version code, rollout status and notes
   languages. Record any available `applications.tracks.releases.list` summary with its track and observation time. This
   GET opens no edit and returns per-release lifecycle (`IN_REVIEW`, `APPROVED_NOT_PUBLISHED`, `NOT_APPROVED`, `PUBLISHED`)
   for **track releases only** - not store-listing-only or App content declaration changes, and not app-wide policy
   verdicts; `HTTP 403 "Listing releases quota exceeded."` is `no data` (`unverified`). With managed publishing off, an
   approved release moves straight to `PUBLISHED` (`APPROVED_NOT_PUBLISHED` means managed publishing is unexpectedly ON
   and must be cleared in Play Console Publishing overview). Check Publishing overview for the app-wide batch and review
   verdict and Console Policy status and App content for claims and declarations. Prove public serving on the store page
   and with the served artifact. Verify an update over a real prior install when applicable. Keep each observation with
   the authorized release and its signed artifact.

The FastMediaSorter Python publisher inspected for this rollout commits each invocation, including `draft`, and omits
the required review guard in both modes. Its local key lookup and metadata can differ from the target app's release
inputs. Its `--dry-run` stops before API calls. This publisher is ineligible until it meets step 2. The product owns any
publisher migration.

Google's references: [edit concurrency](https://developers.google.com/android-publisher/concurrency-considerations),
[commit and review behavior](https://developers.google.com/android-publisher/api-ref/rest/v3/edits/commit),
[track status and form-factor identifiers](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.tracks),
[draft releases](https://developers.google.com/android-publisher/tracks),
[the edits guide](https://developers.google.com/android-publisher/edits),
[AAB upload](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.bundles/upload),
[foreground-service declarations](https://support.google.com/googleplay/android-developer/answer/13392821) and
[release lifecycle read-back](https://developers.google.com/android-publisher/api-ref/rest/v3/applications.tracks.releases/list).

## 8. Publishing a release through Play Console (Claude in Chrome)

Use this path when an authorized release goes through Play Console in the owner's signed-in Chrome without opening a
Play Developer API edit - for example a first track release, the Wear OS policy opt-in, a multi-language listing rollout,
or an app without an API publisher. Proven end to end on `Tourist_mob` `2.61.2021.513` (2026-12-02, `TOURST-0094`):
phone `production`, `wear:production`, 13 listing languages, new graphics, and the Wear OS opt-in in one submission of
20 changes, plus the watch face in its own console app in the same sitting.

Apply the same [release](../../release/SKILL.md) pre-flight and `GOOGLE-PLAY` rules as section 7: bind the exact release
and artifacts first, run [check-wear-splash.ps1](../../../tools/check-wear-splash.ps1) and
[check-wear-scrollbar.ps1](../../../tools/check-wear-scrollbar.ps1) before uploading any Wear `.aab`, pass
[check-wear-listing-surfaces.ps1](../../../tools/check-wear-listing-surfaces.ps1) locally before editing listings and run
`check-wear-listing-surfaces.ps1 -Live` (read-only transient edit deleted afterwards under the `GOOGLE-PLAY` section 9
app lock) before clicking "Send changes for review" so Play's stored descriptions - not only repository files - are proven
to name every declared Wear surface (tile, complication, and watch-face declarations with no unshipped surface claimed;
exit 1 or 2 blocks sending the batch for review), verify target round shape (`round`, never `notround`) with
[check-wear-round-avd.ps1](../../../tools/check-wear-round-avd.ps1), and complete the blocking
`GOOGLE-PLAY` rule 24 ("Watch shapes", `WO-V16`) every-state round-shape walk on `192 dp` and `227 dp` with
per-state captures and a walked screen-and-state list (scoping unchanged sections from a valid prior `round` walk via
[check-walk-scope.ps1](../../../tools/check-walk-scope.ps1)) before uploading any Wear `.aab`,
serialize against any concurrent API edit (`GOOGLE-PLAY` rule 19 / section 8A), navigate the
console UI instead of guessing URLs, and read typed field values back before saving (section 3).

- **Browser safety boundary:** never read cookies or stored passwords, and never accept or toggle the remote-debugging
  Allow prompt yourself. Stop immediately at a password, 2FA, OAuth consent, or payment form.
- **AAB upload via `file_upload` (direct vs over 10 MB):** when the signed `.aab` is under 10 MB, `file_upload` carries
  it directly into the release page's `.aab` `<input type="file">` in one call. Over 10 MB, `file_upload` refuses the
  call: split the signed `.aab` locally into parts under 10 MB, inject one hidden `<input type="file">` per part into
  the page, fill each part with `file_upload`, join the parts in page JS into one `File`, verify its SHA-256 via
  `crypto.subtle.digest` against the local `.aab` hash, and pass the joined `File` to the console's `.aab`
  `<input type="file">` via `DataTransfer` plus a dispatched `change` event.
- **Asset side panel slot binding:** an upload into the asset side panel attaches to the slot whose "Add assets" button
  opened it. Expand and click the target slot's own visible "Add assets" button before calling `file_upload` on the side
  panel's input (consistent with section 3 steps 5-6).
- **Re-entering a listing without a new bundle:** before re-entering or re-submitting a store listing without uploading a
  new bundle (for example, resolving a listing rejection or Wear OS surface omission on a release already under review),
  diff the repository's listing files (such as `PLAY_LISTING*.md` across all shipped locales) against the **tag of the
  release under review** (`git diff <release-tag> -- <listing-paths>`), and enter only what that build ships. Leave out
  any post-tag feature copy committed later on `main` that the build under review does not contain (observed on
  `filler-mob` `FILLER-0104`: post-tag commit `f133f71` added the "Use app folder" button to `PLAY_LISTING*.md` after
  `v2.61.2032.158`, so entering the files verbatim would have claimed an unshipped feature).
- **Listing artwork across every language:** a listing translation can hold its own icon and feature graphic copies (and
  miss phone screenshots) instead of falling back to the default language. On an artwork release, inspect and replace the
  icon and feature graphic in every listing language, not only the default one, and check phone screenshots per
  language.
- **AI asset declaration (store-listing Review step):** saving the default store listing stops at a Review step with a
  mandatory "AI asset declaration" ("Don't label assets" or "Label assets as created or edited using AI", Play Console
  Help answer 17262077). It is a legal declaration: ask the owner for the choice (never guess or pick a default), select
  the owner's answer before finishing the Review step, and record the answer with the release.
- **Loading a local JSON (multi-language listing texts):** inject a hidden `<input type="file">`, fill it with
  `file_upload`, and read it in the page with `FileReader` rather than inlining large multi-locale payloads.
- **Filling Angular fields:** set the value through the native `HTMLInputElement` or `HTMLTextAreaElement` `value`
  setter and dispatch `input`, `change`, and `blur` events. Assigning `.value` directly does not register in Angular
  forms and will not save.
- **Add-languages dialog on RTL rows:** in Manage languages, the dialog's "Next" button misbehaves when an RTL language
  row is present. Tick the target languages through the menu's radio or checkbox items by script instead.
- **Long JS loops (over ~45 s):** synchronous or awaited JS longer than about 45 s times out the browser tool. Start
  the loop unawaited, write progress and results to `window.__out`, and poll `window.__out` in separate calls.
- **Tab health:** if screenshots on a tab time out or return zero size, retries will not repair it. Open a new tab and
  continue there.
- **Rule 7 per track:** "Significantly higher than your previous version code" reappears on each production track
  (`production`, `wear:production`, and the watch face's `wear:production`) even when internal testing already holds
  codes of the same family (`GOOGLE-PLAY` section 12B). Clear it with "Proceed anyway" per track.
- **Managed publishing off - shape 1 salvo:** every Save queues under Publishing overview (`Changes not yet submitted
  for review`), and one "Send N changes for review" submits the whole salvo (`GOOGLE-PLAY` 0.6 shape 1 / section 10
  item A.1 and section 12D). Read the change count on Publishing overview and record it with the release (rule 16).
  With managed publishing off across the portfolio, clicking "Send N changes for review" is the last owner-controlled
  point - Play publishes automatically once approved with no further Publish step (and no Play API publish method exists).
- **Release-page flags naming R8 symbols:** a release-page warning such as "Restricted foreground service types:
  `BOOT_COMPLETED` receivers" is distinct from the rule 22 commit refusal and does not block Save or "Send changes for
  review" (`GOOGLE-PLAY` section 12A). Resolve the named symbol against the mapping inside the **shipped** AAB
  (`BUNDLE-METADATA/com.android.tools.build.obfuscation/proguard.map`, rule 5), never against a local build. R8
  horizontal/class merging can merge coroutine lambdas into unrelated classes, so record whether a real call path exists
  or only a merge artifact; like rule 11, treat the flag as cleared only after a fresh upload shows it gone.

## 9. An APK offered outside Google Play - Android developer verification

Applies to every signed APK that leaves for a GitHub Release, SourceForge, a forum, another store or the product's own
site: phone, watch app and watch face, every flavor. Google registers an app as a pair - package name **and** signing
key. "Registered" beside a package name in the console covers only the keys listed on its page, and Google Play adds only
the app signing key by itself. An APK signed with the upload key or a release key of your own needs its own entry. On
2026-12-14 all 17 package names of the account read Registered, and three of them had an APK, offered or ready to be, signed with a
key that was not listed (CANONR-0440).

1. **Run the check before the APK is offered.**
   [check-android-registration.ps1](../../../tools/check-android-registration.ps1)
   (`pwsh -NoProfile -File <root>/tools/check-android-registration.ps1 -Apk <file or folder> -Record <the product's Play record>`)
   reads the package name (`aapt2 dump packagename`) and every signer certificate (`apksigner verify --print-certs`) of
   the exact files to be offered, and requires each pair in the record. Exit 1 or 2 stops the offer on every channel.
2. **On a missing pair, read the package's page**: Play Console > Manage account > Android developer verification > the
   package (`https://play.google.com/console/u/0/developers/<account>/android-developer-verification/packages/<applicationId>`).
   Compare the full SHA-256, never the package's own state.
3. **When the key is not listed, add it**: Add key > SHA-256 fingerprint > Add key. It read "In review" and then "Verified"
   within minutes on all three packages. The owner's go for the release covers this step for a package already on the
   account. A package name new to the account binds there, so it takes the owner's yes like the create-app form.
4. **When the console asks for proof**, it shows a snippet: build any APK with that application id, put the snippet into
   `assets/adi-registration.properties`, sign it with the key in question and upload it on that page. The proof APK is
   never distributed. `com.sza.fastmediasorter.photos` (2026-12-13) and the three keys of 2026-12-14 needed none.
5. **Record the pair once the page reads Verified**, one line in the product's Play record with the full fingerprint, then
   run the check again: `` | `<applicationId>` | `<SHA-256 with colons>` | Verified | <date read> | ``. A shortened
   fingerprint does not count.

Repeat it for a new application id, a new flavor suffix and a key change. A store that signs the file with its own key
(Galaxy Store can) is checked on the file it serves, because that is the key to register.

**Where the requirement reaches users** (read 2026-12-14; read the guide again before you rely on it): since 2026-09-30 in
Brazil, Indonesia, Singapore and Thailand, for installs from Google Play, HONOR App Market, OPPO App Market, Samsung Galaxy
Store, Palm Store, V-Appstore and GetApps. A direct download is not covered yet; in 2027 it covers every app on certified
devices worldwide. The check blocks on every channel all the same: a file published today is still downloaded then. ADB
installs need no registration. **Unverified:** what a device does with a registered package signed by an unlisted key, and
how a key rotated with signature scheme v3 is judged.

The rule is proposed to `GOOGLE-PLAY` (`PROPOSAL-2026-12-14-android-developer-verification.md`, pending). A live reading
without a browser exists, the Android Developer ID Status API; it needs a Google Cloud project with an API key and is not
set up here.

Google's references: [the guide](https://developer.android.com/developer-verification/guides),
[its FAQ](https://developer.android.com/developer-verification/guides/faq),
[adding a key](https://support.google.com/googleplay/android-developer/answer/16762301) and
[the Status API](https://developer.android.com/developer-verification/guides/check-registration-status).

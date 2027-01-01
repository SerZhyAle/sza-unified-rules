# Microsoft Store machine channel

Reference for `store-publish` and `release`. The Store Developer CLI and submission API can read an existing
product through an Entra application. The default Store submission flow remains manual in Partner Center.
The submission-channel rules 19-26 of `WINDOWS-STORE` 0.4 (accepted 2026-11-12, section D of its amendment of that
date) bind the channel. Each rule marks what was **Measured** (read-only, 2026-11-11) and what stays **UNVERIFIED**:
no submission has gone through the machine path, and an unverified mark is not a promise. A first publication and
age rating use Partner Center.

## Owner setup and rotation

1. Associate the tenant in Partner Center using a native work account with tenant administrator authority and
   MFA. A personal Microsoft account cannot perform the association. Security defaults require MFA on the new
   work account before sign-in. After association, User management still asks for an Entra sign-in; sign in
   with the work account to manage the application.
2. Register an Entra application in Partner Center and give it a working Windows role. Manager (Windows) was
   used; a narrower role has not been proven. Prefer a certificate to a client secret. The owner keeps the
   credential and account identifiers outside repositories, agent chats and logs.
3. The owner configures `msstore` in their own terminal. With version 0.3.9.7, interactive
   `msstore reconfigure` stalled at organization discovery; the working route supplied `--tenantId`,
   `--sellerId`, `--clientId`, and `--clientSecret` or a certificate option such as
   `--certificateThumbprint`. Do not paste values into agent chat or shared files. A command-line secret may
   remain in shell history: clear the session and persistent shell history after configuration, using that
   shell's own history controls. Avoid exposing the command in a transcript or log.
4. Record the credential's expiry date and role in the owner's expiry list, and set a reminder in advance
   (the lead is the owner's choice, `WINDOWS-STORE` rule 21; 30 days is its example). Rotate before expiry: create the replacement, configure and verify it with a
   read-only call, then remove the old credential. A key pasted into an agent chat is exposed: rotate it and
   remove the old key, even if no agent used it. Never record its value.

## Read-only preflight

The owner can verify access with `msstore apps list`, `msstore submission status <Store ID>` and
`msstore submission get <Store ID>`. Do not print configuration or raw submission JSON: it can contain
sensitive URLs and account data. A `get` returns the last published submission when no submission is pending;
read the status and the CLI's message, not the existence of JSON. The CLI wraps JSON at console width, even
inside an escape sequence. Remove raw CR and LF before parsing; escaped `\r\n` in values must remain intact.

For a configured channel, before the release tag read the product's Store ID from its identity file, resolve the plugin root `<root>` as in `spec-all` Step 0 (never assume `$env:CLAUDE_PLUGIN_ROOT` in a tool shell), and run:

```powershell
pwsh -NoProfile -File "<root>/tools/Store-Preflight.ps1" `
    -StoreId $storeId -ProductName $productName -PackageVersion $msixVersion
```

The product name is a display name, never an account identifier. The optional `PackageVersion` is the
four-part MSIX version about to be built; provide it for a release to compare it with every live package.
The script calls only `submission get` through an internal allow-list. It never displays the CLI response or
configuration. Exit codes: `0` means the checks passed; `1` means pending/non-published submission, no live
submission, invalid or missing data, non-Free pricing, or a candidate version that is not greater than every
live package version; `2` means the CLI is missing or the channel call failed and the Store step is manual.
An ambiguous or malformed successful response is exit `1`, not a pass. The preflight does not prove a write
will succeed or verify credential expiry; check the owner's expiry record separately. After a tag, report a
channel failure and continue the other release channels.

## Prepare and publish

Prepare the unsigned package and listing, verify both, and use Partner Center manually when the channel is
unavailable. When configured, run the shared machine write path ([Store-Submission.ps1](../../../tools/Store-Submission.ps1)):

```powershell
pwsh -NoProfile -File "<root>/tools/Store-Submission.ps1" `
    -IdentityFile $identityFile -ProductName $productName -Package $msixPath `
    -ListingDir $listingDir -EvidencePath $evidenceJsonl
```

- **Default run (prepare only):** validates the identity file, unsigned MSIX (`<Identity>` read-back, no
  `AppxSignature.p7x`), and local listing copy caps (rule 9, 21-word search-term limit, rule 15 forbidden terms),
  checks live eligibility (`Published`, `PriceId` `Free`, no mandatory update or Store-managed consumables,
  candidate version strictly greater than live), uploads via `msstore publish <msix> -id <StoreId> -nc`, sends
  the whole submission object with updated `BaseListing` fields over UTF-8 stdin to `msstore submission
  updateMetadata <StoreId> -s`, reads back to verify version and texts, and stops at an uncommitted draft while
  printing the draft identity and console address (`https://partner.microsoft.com/dashboard/products/<StoreId>`).
  Preparing a draft changes live Store state; it is not a dry run.
- **Listing inputs:** pass `-ListingJson` or `-ListingDir` (`@@Field` decks, `-Fields`, `-ReplaceExisting`
  required to overwrite non-empty standing copy per rule 12), or `-ListingPath none` for package-only updates.
  `-ListingPath csv-import` is refused (`mixed-edit`, rules 23(f) and 24).
- **Listing languages:** a source language goes to the Store column with the same key; the built-in map (`pt` ->
  `pt-br`, `en` -> `en-us`, `zh` -> `zh-hans`) is used only when the Store has no such column. An entry of an explicit
  `-LocaleMap` is tried first. The languages are compared with the live listing before the upload, so a missing
  language or two sources for one column refuse with nothing uploaded and no draft left.
- **Resuming a channel-created draft:** pass `-ResumeChannelDraft` (with `-EvidencePath` or
  `-ChannelSubmissionIds`) to update or commit an existing `PendingCommit` draft created by this channel without
  running `msstore publish` over it. Never modify a console-created submission through the machine path; the owner
  handles or clears it in Partner Center.
- **Publish (`-Commit`):** commits the prepared draft to certification (`msstore submission publish`, optional
  `-Poll` and status check). It needs one owner act inside an owner-requested release, and the evidence names which:
  - **console** (`ownerConfirmation: console`): the owner types `<StoreId> <PackageVersion>` at the prompt;
  - **session** (`ownerConfirmation: session`): the owner typed exactly those words in this attended chat. Ask, wait
    for the answer, and pass it on unchanged with `-SessionConfirmation '<StoreId> <PackageVersion>'
    -SessionConfirmationRef '<ticket, session, date>'`. Never compose it yourself from a "yes" or a general go. It
    covers this one version;
  - **standing** (`preAuthorized: true`): `-PreAuthorized -PreAuthorizationRef <ref>` names a recorded
    `WINDOWS-STORE` 0.7 owner decision for the product. Never use it for a one-release answer.

  Unattended robot passes (`SZA_TICKET_SOURCE=robot`) are always refused `-Commit`.
- **Exit codes:** `0` draft prepared (or committed); `1` refused or `*Failed` status (never retried automatically,
  rule 26); `2` channel unavailable (CLI missing/unconfigured, token refused, or expired `-CredentialExpiry`) - print
  one manual-path line and continue the release without failing. Conformance rung 6 stays `UNVERIFIED` until the
  first real draft passes through the channel.

## The evidence a release keeps

Both [Store-Preflight.ps1](../../../tools/Store-Preflight.ps1) and
[Store-Submission.ps1](../../../tools/Store-Submission.ps1) support `-Json` for a sanitized single-line result
omitting account identifiers, credentials, and upload URLs. For every write run, pass `-EvidencePath <file.jsonl>`
to append one rule-26 JSON line per run (`time`, `storeId`, `packageVersion`, `submissionId`, `mode`, `listingPath`,
`statusValues`, optional sanitized `statusDetails`, `refusal`, `ownerConfirmation`/`ownerConfirmationRef` or
`preAuthorized`/`preAuthorizationRef`). Account
identifiers (`sellerId`, `tenantId`, `clientId`), credentials, and SAS upload addresses are never recorded;
rotation of an exposed or expired credential is recorded by date only.

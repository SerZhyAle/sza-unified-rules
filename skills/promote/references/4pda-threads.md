# 4PDA product threads - creation and update procedure

Reference for the [promote](../SKILL.md) skill. Covers creating and updating official product threads on
`4pda.to/forum` under the owner's signed-in account (`SZA`), in Russian, with compact real screenshots and
section-compliant templates.

Third-party forum rules change without notice. Rules below were researched on 2026-11-28; the Android developer
section, its rules and the release post were read live on 2026-12-04. Re-read the rules of the target section in
the live browser before every create or update pass and record the new date in the product ticket.

Executor tags follow [PROMOTION.md](../../../rules/PROMOTION.md) §1 rule 9: **A** the agent alone, **A·GO** the
agent after the owner's explicit go naming the product(s) and action, **A→O** the agent up to a human boundary
(sign-in, CAPTCHA, 2FA, moderation consent), **O** the owner alone.

---

## 1. Forum rules and section mapping

### Global rules that bind every pass

- **Rule 1.8 (no unagreed commercial/advertising spam):** pure advertising, paid promotion, referral links,
  monetized wrappers or promotional spam are forbidden without Administration approval. An author's own
  informative, discussion-oriented thread for a free / open-source application following the section template is
  allowed; active author presence also prohibits third-party mods without author consent.
- **Rule 2.1.3 (single account):** one account only (`SZA`). Never register a second account.
- **Rules 3.1-3.2 (language):** natural, readable Russian prose. Raw machine translation from store listings is
  rejected by moderators.
- **Anti-warez:** only legal freeware, open-source builds and official links. Never link or attach cracked
  software or third-party repacks.
- **No duplicates:** before creating a thread, search `4pda.to/forum` by **product name** and (for Android) by
  **package name** (`applicationId`, e.g. `com.sza.fastmediasorter`), and list every topic the owner ever
  started: `index.php?act=search&query=&username=SZA&forums=all&subforums=1&source=top&sort=dd&result=topics`.
  That list also names archived and trashed topics. A live thread switches the action to `UPDATE`; an archived or
  trashed one of the same product makes revive-or-create an owner decision.
- **Canon truth & no competitors ([PROMOTION.md](../../../rules/PROMOTION.md) §1 rule 4):** every stated feature
  must be shipped today (no "planned" or "in development" claims), every version number read from the release
  manifest/tag, and zero competitor product names anywhere in the post.

### Section mapping by product platform

| Platform | Target 4PDA section | Creation flow | Header media & template |
| --- | --- | --- | --- |
| **Android**, the owner's own apps (phone / tablet / TV / Wear OS) | **«Android - Разработка и программирование» -> «Создание программ и игр под Android»** (`showforum=550`) | Open **«Универсальный мастер тем»** in the root (`index.php?act=zfw&f=284`). Moderators move the topic to the appropriate subforum. Follow the wizard's header fields. A release goes through **«Релизер»** (section 3.2) | Square icon **120-200 px** (the only image outside spoiler); real screenshots inside `[spoiler=Скриншоты]`; strictly 1-sentence short description; required `Требуется Android`, `Русский интерфейс`, `Разработчик`, `Домашняя страница`, `Google Play` (or `Нет`), `Имя пакета`, `Скачать` with working APK |
| **Windows PC** (desktop utilities & apps) | **«Компьютеры и периферия» -> «Софт»** (or **«Софт от форумчан (Ваши программы)»**) | Open the standard form in **«Мой компьютер (десктоп)»** (`index.php?act=post&do=new_post&f=609`) and follow pinned **«Оформление шапок тем по программам для ПК»**. Moderators move the topic to the appropriate subforum. | Header logo or main UI shot at **320x240 px**; additional real screenshots inside `[spoiler=Скриншоты]`; capabilities in `[LIST][*]..[/LIST]`; supported Windows versions, languages, license, `[url]` official site & GitHub/winget/Store download links |

Note on `Программы -> Для ПК` under `Безопасность в сети`: that subsection holds VPN clients only and is
**not** the Windows desktop software section (observed 2026-11-15 in `CANONR-0023`).

**«Android - Программы» is not where the owner's own apps live.** The live Fast Media Sorter thread sits in the
developer section, while an earlier thread of the same product is listed under «Андроидный Мусор» (author search,
2026-12-04; the topic itself answers 404, so the reason was not read). Use «Android - Программы» only on an
explicit owner choice, after reading its own rules.

### Developer section rules (in force since 2024-10-23, read live 2026-12-04)

- **1.3** - a topic with no useful activity for more than 3 months may be closed and moved to the section
  archive; reopening is asked through «Жалоба» under a post of that topic.
- **2.1** - a new topic is created in the section root through «Универсальный мастер тем»; the author may then
  correct the header or ask a moderator to.
- **2.2** - moderators may change the header structure, name and description, and move the topic.
- **3.1** - no links to paid file hosts or to resources that need registration, social networks and messengers
  included.
- **3.2** - a changelog posted in the open is recommended inside `[code]`.
- **3.3** - images go under a spoiler; in an app header the one exception is an icon up to 200 px per side.

### Live CREATE rights (CANONR-0353)

- **2026-12-05, Android subforum:** `SZA` saw no new-topic control in `showforum=550` or on `showtopic=1120883`. Both
  `index.php?act=zfw&f=550` and `index.php?act=post&do=new_post&f=550` returned
  `"У вас нет прав на создание тем в этом форуме"`.
- **2026-12-07, signed-in Chrome:** `SZA` (`showuser=63359`) was in group «Постоянный», with 56 forum posts,
  4 topics, reputation 3, warnings 0%, and the «Релизер» award. The `showforum=550` moderators were Boy77ruS
  and Papa Legba. Rules 2.1 and 2.2 describe root creation followed by moderator moves. The wizard at
  `index.php?act=zfw&f=284` opened for `SZA`.
- **2026-12-07, Windows:** `index.php?act=zfw&f=610`, `index.php?act=zfw&f=613` and
  `index.php?act=post&do=new_post&f=613` returned the same refusal. `f=607` is a category. Rule 1.1 of
  «Компьютеры и периферия» directs authors to create topics in the section root for moderators to move.
  The standard form at `index.php?act=post&do=new_post&f=609` opened for `SZA`.
- **Creation access:** `SZA` already has access to both root forms. Use the root route for the platform and
  check it live before preparing assets (section 4, step 2).

---

## 2. Media rules (icons and compact screenshots)

- **Android icon:** square PNG/JPG, **120-200 px** (target **180x180 px** from the product's 512 px store icon).
  Never exceed 200 px on the longer side.
- **Windows header image:** **320x240 px** (or matching aspect within 320x240 bounds).
- **Screenshots:**
  - Must be **real screenshots of the Russian UI** (no marketing promo renders, no device mockups with ad
    banners, no watermarks, no animated GIFs in Android header screenshots).
  - Resize to compact dimensions before uploading: **max 480 px wide** (or **max 800 px high**) for portrait
    phone screens and **max 800 px wide** for Windows desktop screens, targeting <= 250 KB per image (forum hard
    attachment cap is 200 MB; compact files keep the thread fast and clean).
  - Always place all screenshots inside `[spoiler=Скриншоты]...[/spoiler]`.
  - In Android **«Мастер тем»**, place up to 3 primary screenshots in the main field and any extras in the
    additional screenshots field.

### Compact asset preparation snippet (PowerShell, built-in `System.Drawing`)

Run in a local scratch folder (`temp/<ticket>/4pda-assets/<product>/`), never committing resized copies to
product repos:

```powershell
Add-Type -AssemblyName System.Drawing
function Resize-For4Pda {
    param([string]$Src, [string]$Dst, [int]$MaxW, [int]$MaxH)
    $img = [System.Drawing.Image]::FromFile((Resolve-Path $Src))
    try {
        $ratio = [Math]::Min([Math]::Min($MaxW / $img.Width, $MaxH / $img.Height), 1.0)
        $w = [int][Math]::Round($img.Width * $ratio)
        $h = [int][Math]::Round($img.Height * $ratio)
        $bmp = [System.Drawing.Bitmap]::new($w, $h)
        try {
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.DrawImage($img, 0, 0, $w, $h)
            $g.Dispose()
            $null = New-Item -ItemType Directory -Force -Path (Split-Path $Dst)
            $bmp.Save($Dst, [System.Drawing.Imaging.ImageFormat]::Png)
        } finally { $bmp.Dispose() }
    } finally { $img.Dispose() }
}
# Example:
# Resize-For4Pda -Src 'docs/play/icon-512.png' -Dst 'temp/4pda/icon-180.png' -MaxW 180 -MaxH 180
# Resize-For4Pda -Src 'docs/play/screenshots/phone/ru-RU/1-main.png' -Dst 'temp/4pda/shot-1.png' -MaxW 480 -MaxH 854
```

---

## 3. BBCode templates

### 3.1 Android new topic (via «Универсальный мастер тем»)

Fill the corresponding fields in the wizard (do not inject custom colors, emojis or Unicode decorations into
the title). The header it produces, newest download line first and older ones under `Прошлые версии`:

- **Название темы:** exact manifest name (optional English name in parentheses), e.g. `Fast Media Sorter` or
  `Filler: Fill Storage Space` - never `Full`, `RUS`, `Free`, `Лучший`.
- **Краткое описание:** strictly **one sentence** in Russian.
- **Описание:** natural Russian description of shipped capabilities, permissions explanation (if any), and
  supported form factors (phone, tablet, TV, Wear OS).
- **Обязательные поля:**
  - `Требуется Android:` e.g. `8.0 и выше`
  - `Русский интерфейс:` `Да`
  - `Разработчик:` `Serhii Zhyhunenko (SerZhyAle)`
  - `Домашняя страница:` official GitHub Pages product site (and/or GitHub repository)
  - `Google Play:` live Play Store URL (or `Нет`, with direct GitHub Releases source)
  - `Имя пакета:` exact `applicationId` (e.g. `com.sza.fastmediasorter`)
- **Иконка:** 180x180 px square PNG.
- **Скриншоты:** 3-5 compact real Russian screenshots under `[spoiler=Скриншоты]`.
- **Скачать:** `[spoiler=Скачать:]` with `[B]Версия: <versionName>[/B]` and the signed release APK attachment
  (plus Wear OS APK if shipped) and official GitHub Releases / Google Play links.

### 3.2 Android release post (via «Релизер»)

The proven way to ship a new version into a live thread (post `146356230` in `showtopic=1120883`, 2026-12-04).
In the reply form switch from «Ответ» to **«Релизер»**. Its fields:

| Field | What goes in |
| --- | --- |
| `Тип обновления` | `Новая версия` (the others: `Beta`, `Модификация`, `Другое`) |
| `Версия` | the released `versionName`, nothing else |
| `Минимальная версия Android` | the `minSdk` of the attached file; `Нет` is allowed only with `Другое` |
| `Краткое описание` | one line of what changed, ending `(изменения с версии <previous posted version>)`; no BB codes or links, no version or program name (the form's own text) |
| `Описание` | the body below |
| `Скриншоты` | optional, at most five |
| `Файлы программы` | the released APK of every shipped form factor, plus the sideload build when the owner ships one |

```bbcode
<one line for a notable change such as a rename, if any>
Google Play, телефон и часы: <store-url>
<other store pages, e.g. Циферблат в Google Play: <url>>
Документация на русском: <url>
Сайт приложения: <url>

[spoiler=Что нового]
[b]<Group>[/b]
[list]
[*]<shipped capability>
[/list]
[/spoiler]

[spoiler=Что исправлено]
[list]
[*]<fix>
[/list]
[/spoiler]

[spoiler=noLegal (sideload-сборка)]
[list]
[*]<what only the sideload build has - keep this spoiler only when that build is attached>
[/list]
[/spoiler]
```

Take the changes from the previous version **posted on the forum**, not from the previous release. Do not edit
the header afterwards: the section curator updates its version, date, `Скачать` line and `Прошлые версии`
(observed 2026-12-04: post at 21:21, header edited by the curator at 21:24).

### 3.3 Windows PC (`Компьютеры и периферия -> Софт`)

```bbcode
[size=4][b]<Product Name>[/b][/size]
[b]Версия:[/b] <version> | [b]Обновлено:[/b] <DD.MM.YYYY>

<Attached 320x240 header image>

[b]Краткое описание:[/b]
<1-2 natural Russian sentences explaining what the program solves.>

[b]Основные возможности:[/b]
[list]
[*] <Capability 1 - shipped, truthful>
[*] <Capability 2>
[/list]

[spoiler=Скриншоты]
<Attached compact real Russian screenshots>
[/spoiler]

[b]Поддерживаемые ОС:[/b] Windows 10 / 11 (x64)
[b]Язык интерфейса:[/b] Русский, Английский, Украинский (и др. по факту)
[b]Лицензия:[/b] Бесплатно, открытый исходный код (<MIT / Apache 2.0>)
[b]Официальный сайт:[/b] [url=<site-url>]<site-url>[/url]
[b]Исходный код и релизы:[/b] [url=<github-url>]GitHub[/url]

[spoiler=Скачать]
[b]Версия <version>:[/b]
[list]
[*] [url=<github-release-url>]GitHub Releases (установщик / portable ZIP + SHA256)[/url]
[*] winget: [code]winget install <PackageIdentifier>[/code]
[*] Microsoft Store: <Store URL if live>
[/list]
[/spoiler]
```

---

## 4. Execution order (create and update)

| # | Step | Tag | What it does |
| --- | --- | --- | --- |
| 0 | Eligibility & text check | **A** | Confirm a public release exists (no unreleased / preview-only apps unless owner explicitly orders preview). Read exact version, `minSdk` / OS, links and Russian prose from the product repo and draft/claim-check the post text at the released tag. **For `CREATE` (or unclassified products), do not resize icons/screenshots or download/stage APKs yet:** wait until step 2 confirms create-topic rights. |
| 1 | Signed-in browser session | **A→O** | Owner signs into `https://4pda.to/forum` in Chrome (account `SZA`) and enables the Chrome extension or Chrome remote debugging (`127.0.0.1:9222`, clicking Allow). Agent opens a tab, verifies the signed-in handle is `SZA`, and never reads or stores cookies or passwords. |
| 2 | Live rules, duplicate check & CREATE rights precheck | **A** | Open the target section rules and record the read date. Search by product name and Android package name and list the owner's topics (section 1). Classify as `CREATE` (no thread exists) or `UPDATE` (owner's thread exists). If another user maintains the thread, stop and ask the owner. **First step of `CREATE` (before any asset prep):** in the creation root listed in section 1, check for the new-topic or «Универсальный мастер тем» control and open the root creation endpoint (`index.php?act=zfw&f=284` for Android, `index.php?act=post&do=new_post&f=609` for Windows). Confirm that it renders the form. If the root control is absent or the root endpoint refuses rights, stop before preparing assets and follow section 5. |
| 3 | Compact asset & APK prep | **A** | Run only after `UPDATE` is confirmed or the `CREATE` rights precheck in step 2 passed. Resize icon and real Russian screenshots into `temp/<ticket>/4pda-assets/<product>/` (section 2), verify dimensions and byte sizes, and stage SHA256-verified release APKs. |
| 4 | Create or update thread | **A·GO** | Quote the owner's go naming the product(s) in the go ledger first. **Re-read the topic's last page and header right before submitting:** the owner, a product session or the curator may have acted meanwhile; a version already posted is recorded, never posted again. **Create:** «Универсальный мастер тем» (Android) or the new-topic form (Windows), attach icon, compact screenshots and release APK (when approved), preview, submit once. **Update, Android:** one «Релизер» post (section 3.2); the curator updates the header. **Update, Windows** (not yet verified live): edit the first post, then one short changelog reply. Stagger across products per `PROMOTION.md` §1 rule 7. |
| 5 | Verify & record | **A** | Open the live topic, confirm it loads, author handle `SZA`, spoilers and attachments (names and sizes against the files meant to ship; the release asset by SHA256), working links, and the header's version and date. A header the curator has not updated is reported; editing it needs its own go. Record the version and the URL in the product's release ledger under the key `forum-4pda` ([thread-updates.md](thread-updates.md) section 5), and the section in its promotion ticket. |

---

## 5. Stops

Stop immediately and hand the exact step back to the owner on any of:

- A sign-in form, password prompt, CAPTCHA, e-mail/SMS verification code, or Chrome remote-debugging Allow
  prompt when no human is present (headless queue passes never attempt live 4PDA browser steps).
- The creation root shows no new-topic or wizard control, or its creation endpoint answers
  `"У вас нет прав на создание тем в этом форуме"`. Stop before asset prep. Record the root URL, the exact
  forum message if shown, `SZA`'s visible group and post count, and the section moderators list. Hand the
  access question back to the owner.
- A moderator warning, pre-moderation hold notice, moderator dialogue, an ambiguous or disputed user question (stays **O** per `PROMOTION.md` §1 rule 9), or a live section rule stating that the product category requires Administration agreement under rule 1.8.
- An existing thread created by another forum member for the same product (curator transfer / official
  developer status is an owner decision).
- The thread already carries a post for this version, or it changes while the pass is reading it: someone else
  is working on it.
- Any control that deletes a topic, deletes an attachment irreversibly, or modifies account settings.
- Two to three failed form or upload attempts (`PROMOTION.md` §1 rule 9).

---

## 6. Release update cadence

- Update a product's 4PDA thread **only after a new public release, and at most once a month** (`PROMOTION.md` §1
  rule 7); never bump a thread without a real version update. When a thread is due, how the changes are collected and
  how the post is recorded: [thread-updates.md](thread-updates.md).
- Keep one live thread per product (never create a second thread for a new version).
- Factual replies to user questions on 4PDA may be auto-posted by an attended session in the owner's signed-in
  Chrome (`SZA`) without per-reply approval (`PROMOTION.md` §1 rule 9), after released-tag verification and live
  rules re-read ([thread-monitoring.md](thread-monitoring.md)). Moderator dialogue, warnings, and ambiguous or
  disputed questions remain **O** (section 5); headless passes detect and draft only.

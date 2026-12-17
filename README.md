<picture>
  <source media="(prefers-color-scheme: dark)" srcset="brand/offlineplus-logo-dark.svg">
  <img src="brand/offlineplus-logo-light.svg" alt="Koha OfflinePlus" width="460">
</picture>

# Koha OfflinePlus

Offline circulation for Koha that anyone at the desk can use. When Koha or the network goes down,
staff keep checking items out and in, renewing and taking payments. When Koha is back, one file per
desk goes back in and everything is replayed. It replaces Koha's Windows-only offline circulation tool.

Two parts work together:

- **The Koha plugin** exports a library's patrons and items to a file, and imports the transactions
  recorded while offline.
- **The OfflinePlus app** loads that file and runs the desk with no connection. Use it in any browser at
  **https://offlineplus.koha.pro**, or install it on Windows, Mac, Linux or Chromebook.

## Features

- **Nothing leaves the computer.** Patron, item and circulation data are kept only in the browser (or
  app window) that loaded the file. The server just hands out the app's files: it has no database and
  no data API, and every page is served with a policy (`connect-src 'none'`) that makes the browser
  itself block the page from sending data anywhere.
- **Works with no internet.** Once the app has been opened (or installed), it starts and runs with the
  network unplugged. Every scan is saved as it happens, so closing the window or a power cut loses nothing.
- **Check out, check in, renew, fines and payments.** Find patrons by card number or name. Holds,
  items already on loan and blocked patrons are flagged at the desk.
- **Many desks at once.** Each workstation keeps its own record and downloads its own transactions file.
  The plugin merges the files from every desk, puts them in time order, skips anything already imported
  and lists what needs a person (conflicts, unknown barcodes). Old `.koc` files import too.
- **Six languages.** English, Spanish, French, Welsh, Scottish Gaelic and Irish, in the plugin, the app
  and the desktop apps. Staff pick their language in the app; the plugin follows Koha's staff language.
  The non-English text is a draft waiting for review by native speakers
  ([docs/translating.md](docs/translating.md)).
- **Your currency.** Fines and payments show in Koha's active currency: £, € or $, written the way
  each language writes money (for example £12.50 or 12,50 €).
- **Weekly emailed export.** The plugin can email each library a fresh file on a chosen weekday, so a
  recent copy is on hand before Koha goes down.
- **Data expires on its own.** Each file is valid for 7 days by default (the library can set up to 30).
  After that the patron and item lists are deleted from the browser. Scans not yet sent are kept until
  they are downloaded.

## Get started

### 1. Install the plugin in Koha

Requires Koha 24.05 or later. Download `koha-offlineplus-<version>.kpz` from the latest
[release](../../releases), then in Koha go to **Administration › Manage plugins › Upload plugin**.
Details, including the weekly email: [plugin/README.md](plugin/README.md).

In Koha, open **Tools › Koha OfflinePlus**, choose a library and click **Export**.

### 2. Open the app on each desk computer

**In a browser (any computer).** Go to https://offlineplus.koha.pro while you are online. After that
first visit it opens even with no internet.

**Windows 10 and 11.** Run `Koha OfflinePlus_<version>_x64-setup.exe` from the latest release. It
installs without admin rights. The installer isn't code-signed yet, so Windows may say "Windows
protected your PC": click **More info**, then **Run anyway**.

**Mac (macOS 11 or later, Apple Silicon or Intel).** Open `Koha OfflinePlus_<version>_universal.dmg`
and drag **Koha OfflinePlus** into **Applications**. The app isn't signed by Apple yet, so the first
time you open it macOS says it can't check the app:

1. Click **Done**.
2. Open **System Settings › Privacy & Security** and scroll down.
3. Click **Open Anyway** and confirm.

On macOS 14 or older, right-click the app and choose **Open** instead. After the first time it opens
normally.

**Linux (64-bit Intel/AMD).** On Ubuntu, Debian or Linux Mint, open
`Koha OfflinePlus_<version>_amd64.deb` from the latest release and click **Install** (or run
`sudo apt install ./Koha*.deb`). It then appears in the app menu. On any other Linux, use
`Koha OfflinePlus_<version>_amd64.AppImage`: right-click it, choose **Properties**, turn on
**Allow executing file as program**, then double-click it. Nothing else to install.

**Chromebook.** Nothing to download.

1. While online, open https://offlineplus.koha.pro in Chrome.
2. Click the install icon at the right of the address bar (a screen with a down arrow), or open the
   **⋮** menu and choose **Cast, save and share › Install page as app**. Click **Install**.
3. Koha OfflinePlus now has its own icon in the launcher and on the shelf, and opens in its own window,
   with or without internet.

Downloaded transactions files go to the Chromebook's **Downloads** folder. Once installed, export
files can also be opened from the **Files** app: right-click the file and choose
**Open with › Koha OfflinePlus**. On managed Chromebooks, an administrator can install the app for every
staff account from the Google Admin console (**Devices › Chrome › Apps & extensions › Users & browsers**,
add it **By URL** with `https://offlineplus.koha.pro` and set it to **Force install**). The same
install steps work in Chrome and Edge on Windows, Mac and Linux.

### 3. When Koha goes down

1. Open the app and load the export file (drag it in, or **Choose file**).
2. Check out, check in, renew and take payments as usual.
3. When Koha is back, go to **Send to Koha** and click **Download this workstation's file**.
4. In Koha, open **Tools › Koha OfflinePlus › Import** and upload the files from every desk.
5. Check **Needs attention** at the bottom of the same page. It keeps every row that failed, or went
   through with a note (an override at the desk, a lost or withdrawn item), from every import. Fix the
   cause in Koha, or import the same file again after fixing it (only failed rows are retried), then tick
   the rows and click **Mark selected as resolved**. **Download CSV** gives the whole list.

### Upgrading the plugin

Upload the new `.kpz` in **Administration › Plugins** over the installed one. Settings, library
serials, import history and the email log are all kept: the upgrade only adds what the new version
needs. Don't uninstall first, because uninstalling deletes the import history and email log.

## Good to know

- Data lives in one browser profile on one computer. A private window, a different browser or profile,
  or clearing site data starts empty, and anything not yet downloaded there is lost. Download your file
  before clearing anything.
- Each desk downloads its own file. The plugin combines them, so there is no need to merge by hand.
- Data at rest is protected by the computer's own disk encryption (BitLocker, FileVault, or ChromeOS's
  built-in encryption), like any other file in the user's profile.

## What's in this repository

| Folder | What it is |
|---|---|
| [plugin/](plugin) | The Koha plugin (Perl). `./build.sh` makes the `.kpz` |
| [webapp/](webapp) | The app: Svelte UI, a small Rust file server, the container and the Virtualmin recipe. See [webapp/README.md](webapp/README.md) |
| [webapp/desktop/](webapp/desktop) | The Windows, Mac and Linux apps (Tauri). See [webapp/desktop/README.md](webapp/desktop/README.md) |
| [docs/](docs) | The KohaPlus file format ([format.md](docs/format.md)) and how to translate ([translating.md](docs/translating.md)) |
| [schemas/](schemas), [examples/](examples) | JSON schemas for both files, and made-up sample data |
| [brand/](brand) | Logo and app mark |

## Releasing

1. Open **Actions › release › Run workflow**, type the new version (e.g. `0.4.0`) and run it. It
   stamps that version on everything, runs the plugin tests, builds the plugin `.kpz`, the Windows
   installer, the Mac `.dmg` and the Linux `.deb` and `.AppImage` from `main`, and creates a
   **draft** release `v0.4.0` with all of them attached. No tag or version bump is needed first.
2. Open the draft under **Releases**, check it, and click **Publish**.

Releases here are immutable: once published, files can't be added or replaced, which is why they
go on while it is a draft. If a platform fails to build (GitHub sometimes has no Mac free), no draft
is made: open the run and click **Re-run failed jobs**. What already built is kept.

Publishing creates the `v*` tag, which publishes the container image to
`ghcr.io/magazinebrute/koha-offlineplus`. The hosted site runs on Virtualmin, which pulls from
Docker Hub (`docker.io/texasman35/koha-offlineplus`), so push the image there after each release
(see [webapp/README.md](webapp/README.md#build-and-run)). Chromebooks and browsers pick up the new
version by themselves the next time they open the app while online.

## Checking the file format

```sh
pip install check-jsonschema
check-jsonschema --schemafile schemas/kohaplus-export.schema.json examples/export.example.kohaplus.json
check-jsonschema --schemafile schemas/kohaplus-transactions.schema.json examples/transactions.example.kohaplus-tx.json
```

## License

Koha OfflinePlus is free software: you can redistribute it and/or modify it under the terms of
the GNU General Public License as published by the Free Software Foundation, either version 3 of
the License, or (at your option) any later version, the same license as Koha itself. See
[LICENSE](LICENSE).

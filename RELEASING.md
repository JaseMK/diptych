# Making a release

Notes for the maintainer.

1. Move the new version's notes into `CHANGELOG.md` and update the version on the website
   (`docs/index.html`: the line under the download buttons and the footer).
2. Run `make test`, commit, then tag the commit: `git tag -a v1.3.1 -m "Diptych 1.3.1"`. The app's version
   number comes from this tag.
3. Run `make dist`. It refuses to run unless the commit is tagged and the working tree is clean, and it writes
   `build/Diptych.zip` and `build/Diptych.zip.sha256`.
4. Push `main` and the tag: `git push origin main v1.3.1`.
5. Create a GitHub release for the tag, titled "Diptych X.Y.Z", with `Diptych.zip` attached. Use the
   template below for its notes, filling in the changelog entry and the checksum from
   `build/Diptych.zip.sha256`. Keep the file name `Diptych.zip`: the website's Download button links to
   `releases/latest/download/Diptych.zip`.

The website in `docs/` is published by GitHub Pages from `main`, so pushing step 4 also updates it.

## Release notes template

Replace `X.Y.Z`, the list under "What's new" and the checksum. The install steps match the "Opening Diptych
for the first time" section of the website (`docs/index.html`); if one changes, change the other.

````markdown
## What's new in X.Y.Z

- (the changelog entry for this version)

The full history is in [CHANGELOG.md](https://github.com/JaseMK/diptych/blob/main/CHANGELOG.md).

## Install

Requires macOS 15 Sequoia or later, on Apple silicon or Intel.

1. Download **Diptych.zip** below and unzip it.
2. Move **Diptych** to your Applications folder. If you're updating, quit Diptych first and choose
   **Replace**.
3. Open Diptych. The first time, and after each update, macOS blocks it (see below).

### Opening Diptych for the first time

Diptych isn't notarised by Apple yet (that needs a paid developer account), so macOS shows
**"Diptych" Not Opened** and says it couldn't check the app for malware. Diptych is open source, so you can
read the code here or build it yourself. To allow it:

1. In that message, click **Done**. Don't click **Move to Bin** (or **Move to Trash**), which deletes the app.
2. Open **System Settings**, choose **Privacy & Security** in the sidebar, and scroll down to the
   **Security** section. You'll see **"Diptych" was blocked to protect your Mac.**
3. Click **Open Anyway** and confirm with your password or Touch ID.
4. If macOS asks once more, click **Open Anyway** again. From then on Diptych opens normally, including
   when you double-click a `.md` file.

**No Open Anyway button?** It only appears for about an hour after macOS blocks the app. Try to open
Diptych again, then go back to Privacy & Security. Control-clicking the app and choosing Open no longer
skips this check on recent versions of macOS.

SHA-256 of Diptych.zip: `(from build/Diptych.zip.sha256)`
````

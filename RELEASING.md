# Making a release

Notes for the maintainer.

1. Move the new version's notes into `CHANGELOG.md` and update the version on the website
   (`docs/index.html`: the line under the download buttons and the footer).
2. Run `make test`, commit, then tag the commit: `git tag -a v1.3.1 -m "Diptych 1.3.1"`. The app's version
   number comes from this tag.
3. Run `make dist`. It refuses to run unless the commit is tagged and the working tree is clean, and it writes
   `build/Diptych.zip` and `build/Diptych.zip.sha256`.
4. Push `main` and the tag: `git push origin main v1.3.1`.
5. Create a GitHub release for the tag, with the changelog entry as its notes and `Diptych.zip` attached.
   Keep the file name `Diptych.zip`: the website's Download button links to
   `releases/latest/download/Diptych.zip`.

The website in `docs/` is published by GitHub Pages from `main`, so pushing step 4 also updates it.

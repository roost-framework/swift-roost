# Roost website

The public site at **https://roost-framework.github.io/swift-roost/**. Plain HTML, CSS,
and JavaScript; no build step, package install, analytics, or external font service.

## Preview

From the repository root:

```sh
python3 -m http.server 4077 --bind 127.0.0.1 --directory website
```

Open http://127.0.0.1:4077. The interactive Perch board runs entirely in
the browser and resets on reload. It does not connect to the Swift app or store
visitor input. The framework copy and code remain readable without JavaScript.

Create an issue in the quickstart preview, move it on the board and check the updated list.
In the playground’s Hello World controller, edit the message and switch between Text and JSON.
Use “Try a typo” to see how a missing action affects the route, then “Fix route” to restore the response.
The browser simulates both the diagnostic and the response without compiling Swift.

Open `/playground.html` for the browser playground. Counter, Greeting, and Toggle
are guided Swift examples with a JavaScript preview. Only the named numeric,
Boolean, and text values are editable; arbitrary Swift and templates are not
executed. Drafts live in the current tab and disappear on reload. Nothing is
uploaded, and no compiler service or third-party editor is required.

Visitors can jump to supported values, run with Command/Ctrl+Enter, reset, copy,
and download the Swift file. Unsupported edits retain the last working preview.
The download targets the separate local `RoostPlayground` companion project,
whose unpublished status and setup requirements are explained on the page.

## Check

```sh
node --check website/assets/theme.js
node --check website/script.js
node --check website/playground/app.mjs
node --check website/playground/examples.mjs
node --test website/playground/examples.test.mjs
python3 website/check.py
python3 website/stamp_release.py --self-test
git diff --check
```

Before publishing visual changes, review desktop, 390px and 320px layouts in a
browser. Exercise code tabs with arrow keys, copy buttons, issue title validation,
drag and drop, status changes from both panes, reset, the ZIP download, and the project structure disclosure.
Check reduced motion, keyboard focus, and the dialog's Escape/close behavior.
For the playground, exercise all three lessons, supported edits, invalid edits
with preview retention, draft switching, jump shortcuts, copy/download, and
Command/Ctrl+Enter. Confirm the editor scrolls independently on narrow screens.

## Publish

`.github/workflows/pages.yml` checks website pull requests and publishes changes
to `website/` on `main` using GitHub Actions. In repository settings, Pages uses
**GitHub Actions** as its source. Only the public HTML/CSS/JS, assets, sitemap,
robots file, and `.nojekyll` marker go into the deployment artifact.

The workflow follows GitHub's [custom Pages workflow](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages).
For a custom domain, update the canonical URL, social metadata, sitemap,
`robots.txt`, the 404 home link, and the Pages domain setting together.

## Content and identity

- Preserve the original falcon artwork; the wordmark is `roost.` with an orange dot.
- `index.html` contains the overview, code samples, preview, and links to the ecosystem.
- `assets/Perch.zip` contains the Swift sample and setup instructions. It starts from
  `roost new Perch`, `roost gen auth` and `roost gen live Issue title:string status:string --scope user_id`
  with CLI 3.10.0. Preserve the custom IssuesLive handler, index.live.hesw board and dark layout
  when refreshing the generated files. Keep the seven source excerpts in sync with the archive.
- `style.css` defines the charcoal and falcon orange palette and responsive layouts.
- `script.js` adds code copying, accessible code tabs, and the disposable preview.
- `playground.html` and `playground.css` contain the browser playground.
- `playground/examples.mjs` defines the Swift samples and validates supported edits;
  `playground/app.mjs` manages the editor and safe DOM previews. The focused Node
  tests cover the boundary between editable values and fixed program structure.
- Versions aren't edited by hand. Wrap each one in
  `<span data-release="roost-framework/<repo>">X.Y.Z</span>`: the deploy job runs
  `stamp_release.py`, which writes that repository's latest stable GitHub release
  (drafts and prereleases excluded) into `_site/index.html`. Publishing a release
  redeploys the site, so the new Roost version appears without a commit. The value in
  the source is only a fallback for local previews or an unreachable API, and
  `check.py` rejects any other X.Y.Z in the pages.
- `assets/index-social.png` is a 1200×630 capture of the hero in the dark theme,
  with the version badge and install command hidden so it never shows an old
  version. Retake it when the hero changes.
  A roost-cli release doesn't redeploy this site: its version updates on the
  next deploy, or run `gh workflow run pages.yml --ref main`.
- The status link opens the DocC article. The separate local Playground
  has its own setup and release status.
- Manrope and IBM Plex Mono are self-hosted from the [Google Fonts source repository](https://github.com/google/fonts).
  Their SIL Open Font License files are included in `assets/fonts/`.

The website was developed in a separate Git worktree to preserve the in-progress
framework rename and DX work. Deploying this site does not publish those changes.

---
title: Website Development
description: Run the website locally, edit documentation and demos, maintain credits, and understand deployment.
sidebar:
  order: 4
---

The Pomni website: a landing page with animated feature demos and the knowledge base, built with [Astro](https://astro.build) + [Starlight](https://starlight.astro.build).

## Development

From a clone of the Pomni repository, enter the website directory:

```sh
cd website
npm ci
npm run dev             # local dev server at localhost:4321
npm run build           # static build into dist/
npm run preview         # serve the built site
npm run check           # type-check content and components
npm test                # run demo and documentation tests
```

Use Node.js 26.x as declared in `package.json`. The Website workflow pins 26.13.1.

## Adding or editing a knowledge-base page

Every docs page is a Markdown (`.md`) or MDX (`.mdx`) file under `src/content/docs/`, grouped by directory:

| Directory | Sidebar group |
|---|---|
| `guides/` | Getting Started |
| `features/` | Features |
| `config/` | Configuration |
| `reference/cli/` | CLI & IPC |
| `help/` | Help |
| `developers/` | Developers |

To add a page, drop a `.md` file into the right directory with this front matter:

```markdown
---
title: Page Title
description: One-sentence summary shown in search and link previews.
sidebar:
  order: 5
---

Content starts here — no `# H1`, Starlight renders the title.
```

Most sidebar groups are generated from directories. Use `sidebar.order` for those pages and check `astro.config.mjs` for explicitly listed entries. Use `:::note`, `:::tip`, and `:::caution` asides where helpful. Internal links are root-relative with a trailing slash (`/guides/install/`); links to repository files use absolute GitHub URLs. Every published page has an "Edit page" link that opens the file on GitHub, so small fixes can be PRed straight from the site.

The full contributor guide is published at `/developers/contributing/`, and this website-development guide at `/developers/website/`. Keep their Markdown pages in sync with the repository copies in `CONTRIBUTING.md` and `website/README.md`; adapt navigation links to stay within the website.

The documentation follows the `pomni` branch. Mark features that only exist in source builds as **Unreleased**. Check the feature against the latest Pomni release before removing the note.

### Checking hand-written references

- **Settings** — Compare keys and types with `Sources/Pomni/Core/Config/SettingsFileModel.swift`. Check defaults in `Sources/Pomni/Core/Config/SettingsExport.swift` and its `SettingsExport+*.swift` extensions. Use the settings UI for the labels people see.
- **Keyboard shortcuts** — Start with `Sources/Pomni/Core/Input/ActionCatalog.swift` and its `ActionCatalog+*.swift` extensions.
- **CLI** — Compare the command reference with `pomnictl --help` from your build. For command arguments and layout compatibility, check `Tests/PomniTests/Fixtures/IPCCommands/capability-command-descriptors.ndjson`.

## Landing page

`src/pages/index.astro` assembles the landing page from `src/components/landing/`. The hero points to the source build. Keep the version in `src/data/site.ts` in sync with `Info.plist`.

The feature demos in `src/components/demos/` share a runner in `src/scripts/demo-timeline.js` and CSS transitions in `src/styles/demo-tokens.css`. They start when scrolled into view and show a static frame for visitors who prefer reduced motion.

Check feature descriptions, demos and examples against the current build. The landing page links to the build instructions for this fork.

## Data files

- `src/data/maintainers.ts`, `employers.ts`, `education.ts` and `contributors.ts` credit the people listed in `docs/upstream-credits.md`. An affiliation does not imply that an employer endorses Pomni.
- `src/data/reporters.ts` lists people whose bug reports led to fixes. The README has no copy, so this is the only file to update.
- `src/data/sponsors.ts` lists upstream sponsors in rank order. Their avatars live in `public/credits/sponsors/` and ship only with the website.
- Employer and education logos in `public/credits/` are self-hosted copies of the images linked in `docs/upstream-credits.md`.

## Brand assets

The website uses the same still as the app. Run `Scripts/generate-brand-assets.sh` at the repository root to regenerate the artwork.

## Deployment

Set `POMNI_SITE_URL` to the public site origin when building for deployment. The default is the local Astro development URL. The DigitalOcean example uses the provider's default domain.

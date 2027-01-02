# docs-src — the only hand-edited docs source

Everything in this directory is the source of truth for the published docs
site. `scripts/render_pages.py` (vendored from agent-dotfiles `docs-site`)
renders pages and archify diagrams at deploy time; rendered outputs
(`docs/<page>.html`, `docs/diagrams/`) are deploy-only and gitignored.

- `site.json` — site chrome (template, nav, mermaid runtime includes)
- `<page>.json` — one page's blocks (see the docs-site skill for the schema)
- `diagrams/*.json` — archify native diagram candidates; CI validates and
  renders them through the vendored shared runtime (`tools/archify/`), with
  the viewer JS shared into one `archify-runtime.js`

Permanently hand-built (NOT in this runtime, by design):

- `docs/ui.html` — the dashboard mockup itself is the artifact
- `docs/api.html` — Swagger UI wrapper around `openapi.yaml`

Design-doc mds that are not pages (AUTH history, UI_DESIGN, milestone notes)
stay in `architecture/` untouched — only page sources moved here.

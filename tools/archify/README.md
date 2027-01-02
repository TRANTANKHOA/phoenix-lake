# Vendored archify runtime (build-side, pruned)

Vendored from **agent-dotfiles `skills/archify/`** (itself vendored from public
upstream `tt-a1i/archify` v3.2.0). This copy exists so CI can render diagrams
without reaching the private dotfiles repo — the fleet's shared-runtime chain:

    tt-a1i/archify v3.2.0  →  agent-dotfiles skills/archify (canonical)
                           →  tools/archify/ per publishing repo (this dir)

Pruned to the render closure only (`bin/ renderers/ schemas/ explainer/
assets/ locales/ package.json` + licenses); authoring materials (`examples/`
`references/` `recipes/` `brand-marks/` `delta/` `migrations/` `scripts/`,
SKILL.md) stay in the upstream skill. Brand marks are JS-embedded
(`renderers/shared/generated-brand-marks.mjs`), so pruning the catalog is safe.

**Re-vendor rule (same as scripts/validate_specs.py):** agent-dotfiles bumps
first; re-copy this dir on change. `scripts/render_pages.py diagrams` pins
`EXPECTED_ARCHIFY_VERSION` and fails loudly if `package.json` here drifts.

This copy is byte-faithful upstream — do NOT patch it. The viewer-runtime
sharing (one `archify-runtime.js` per site instead of ~450KB inlined per
diagram) is implemented pipeline-side in `scripts/render_pages.py`.

#!/usr/bin/env python3
# Vendored from TRANTANKHOA/agent-dotfiles skills/docs-site/cli.py
# (upstream is canonical — re-vendor on change; EXPECTED_ARCHIFY_VERSION pins tools/archify).
"""Docs-site runtime: JSON-defined pages + archify diagram publishing.

One shared runtime for every docs page and archify diagram in a repo.
Sources live in docs-src/:

  site.json                  per-site chrome: head extras, nav, footer, the
                             __TITLE__/__CONTENT__/__MERMAID_*__ template
                             with its slots, github url
  <page>.json                {page, title, subtitle, active, blocks:[...]}
  diagrams/<name>.json       archify native diagram candidates (meta.type
                             records the diagram type)

Block types: heading, paragraph, list, code, table, quote, hr, comment,
mermaid, html (raw passthrough), diagram {src, title, mode: embed|link}.
Inline formatting: `code`, **bold**, *em*, [text](url). Unknown block types
fail loudly rather than render wrongly.

Diagram sharing (the runtime contract): upstream archify artifacts inline a
~450KB viewer JS per diagram. This pipeline splits it OUT — one
archify-runtime.js per site, every artifact referencing it — so diagrams
share the runtime instead of duplicating it. The vendored archify itself
stays byte-faithful upstream; the split lives only here.

Subcommands:
  render       render all pages -> docs/<page>.html
  validate     schema-check every docs-src JSON (site + pages + diagram refs)
  list         show pages, diagrams, and the runtime pin
  diagrams     per candidate: archify validate + render, viewer-runtime
               split, browser-check on the transformed artifact
  convert-md   markdown page -> blocks JSON (one-off migration aid)

Global: --root DIR (default cwd). Requires: python3 stdlib only; the
diagrams subcommand additionally needs node + a vendored archify at
tools/archify (pinned by EXPECTED_ARCHIFY_VERSION below) and Chrome for
browser-check.

Vendored from agent-dotfiles skills/docs-site/cli.py — upstream is
canonical; re-vendor on change.
"""
import argparse
import hashlib
import json
import pathlib
import re
import subprocess
import sys

EXPECTED_ARCHIFY_VERSION = "3.2.0"  # must match tools/archify/package.json
RUNTIME_JS_NAME = "archify-runtime.js"
ARCHIFY_RUN_MARKER = "var Archify = {};"
DIAGRAM_TYPES = ("architecture", "workflow", "sequence", "dataflow", "lifecycle",
                 "erd", "tree", "class", "timeline", "waterfall")

# ---------------------------------------------------------------------------
# Inline markdown -> HTML (code spans protected from other rules). Verbatim
# port of phoenix-lake render_docs.py:inline() so migrated pages stay
# byte-identical.

def inline(text: str) -> str:
    out = []
    codes = []

    def stash(m):
        codes.append(m.group(1))
        return f"\x00{len(codes) - 1}\x00"

    text = re.sub(r"`([^`]+)`", stash, text)
    text = (
        text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", r"<em>\1</em>", text)
    text = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", r'<a href="\2">\1</a>', text)
    for i, code in enumerate(codes):
        text = text.replace(
            f"\x00{i}\x00",
            "<code>" + code.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;") + "</code>",
        )
    return text


def _require(b, what, where):
    if not isinstance(b, dict):
        raise SystemExit(f"FAIL {where}: block is not an object")
    t = b.get("type")
    if t == "html" or t == "comment":
        return  # raw passthrough — no fields beyond text
    if t == "hr":
        return
    if t == "diagram":
        for f in ("src", "title"):
            if not str(b.get(f) or "").strip():
                raise SystemExit(f"FAIL {where}: diagram block missing `{f}`")
        if b.get("mode", "embed") not in ("embed", "link"):
            raise SystemExit(f"FAIL {where}: diagram mode must be embed|link")
        return
    if not str(b.get("text", b.get("title", "")) or "").strip() and t not in ("list", "table", "mermaid", "specs", "cards", "stats"):
        raise SystemExit(f"FAIL {where}: {t} block missing text")
    if t == "heading" and b.get("level") not in (2, 3, 4):
        raise SystemExit(f"FAIL {where}: heading level must be 2|3|4")
    if t == "list":
        if not isinstance(b.get("items"), list) or not b["items"]:
            raise SystemExit(f"FAIL {where}: list block missing items")
        for it in b["items"]:
            if not isinstance(it, dict) or not str(it.get("text", "")).strip():
                raise SystemExit(f"FAIL {where}: list item missing text")
    if t == "specs":
        if not isinstance(b.get("rows"), list) or not b["rows"]:
            raise SystemExit(f"FAIL {where}: specs block missing rows")
        for r in b["rows"]:
            if not isinstance(r, dict) or not str(r.get("label", "")).strip() or not str(r.get("value", "")).strip():
                raise SystemExit(f"FAIL {where}: specs row needs label + value")
    if t == "cards":
        if not isinstance(b.get("items"), list) or not b["items"]:
            raise SystemExit(f"FAIL {where}: cards block missing items")
        for it in b["items"]:
            if not isinstance(it, dict) or not str(it.get("title", "")).strip() or not str(it.get("text", "")).strip():
                raise SystemExit(f"FAIL {where}: card needs title + text")
    if t == "stats":
        if not isinstance(b.get("items"), list) or not b["items"]:
            raise SystemExit(f"FAIL {where}: stats block missing items")
        for it in b["items"]:
            if not isinstance(it, dict) or not str(it.get("num", "")).strip() or not str(it.get("label", "")).strip():
                raise SystemExit(f"FAIL {where}: stat needs num + label")
    if t == "callout":
        if not str(b.get("text", "")).strip():
            raise SystemExit(f"FAIL {where}: callout missing text")
        if b.get("variant", "blue") not in ("blue", "green", "red", "yellow", "invariant"):
            raise SystemExit(f"FAIL {where}: callout variant must be blue|green|red|yellow|invariant")
    if t == "table":
        if not isinstance(b.get("header"), list) or not isinstance(b.get("rows"), list):
            raise SystemExit(f"FAIL {where}: table block needs header[] and rows[]]")
    if t == "mermaid" and not str(b.get("text", "")).strip():
        raise SystemExit(f"FAIL {where}: mermaid block missing text")


def render_block(b, where):
    """One block dict -> HTML. Emission strings are verbatim ports of
    render_docs.py's emitters so migrated pages stay byte-identical."""
    t = b["type"]
    if t == "heading":
        level = b["level"]
        return f"<h{level}>{inline(b['text'])}</h{level}>"
    if t == "paragraph":
        return f"<p>{inline(b['text'])}</p>"
    if t == "list":
        # Verbatim port of render_docs.py list_block: every top-level item is
        # `<li>text\n</li>` (close emitted unconditionally after any nested
        # sub-list), nested <li> are closed, sub-list tag comes from the
        # first sub-item's ordered flag. Joined with "\n" — byte-identity
        # with the md path depends on reproducing this exactly.
        items = b["items"]
        top_tag = "ol" if b.get("ordered") else "ul"
        html = [f"<{top_tag}>"]
        for it in items:
            html.append(f"<li>{inline(it['text'])}")
            sub = it.get("items") or []
            if sub:
                sub_tag = "ol" if (sub[0].get("ordered") if isinstance(sub[0], dict) else False) else "ul"
                html.append(f"<{sub_tag}>")
                for s in sub:
                    html.append(f"<li>{inline(s['text'] if isinstance(s, dict) else s)}</li>")
                html.append(f"</{sub_tag}>")
            html.append("</li>")
        html.append(f"</{top_tag}>")
        return "\n".join(html)
    if t == "code":
        lang = b.get("lang", "")
        cls = f' class="language-{lang}"' if lang else ""
        body = b["text"].replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        return f"<pre><code{cls}>{body}</code></pre>"
    if t == "table":
        out = ["<table>",
               "<thead><tr>" + "".join(f"<th>{inline(c)}</th>" for c in b["header"]) + "</tr></thead>",
               "<tbody>"]
        for row in b["rows"]:
            out.append("<tr>" + "".join(f"<td>{inline(c)}</td>" for c in row) + "</tr>")
        out += ["</tbody>", "</table>"]
        return "\n".join(out)
    if t == "quote":
        return "<blockquote><p>" + inline(b["text"]) + "</p></blockquote>"
    if t == "hr":
        return "<hr>"
    if t == "comment":
        return b["text"]
    if t == "html":
        return b["text"]
    if t == "mermaid":
        return f'<div class="mermaid">\n{b["text"]}\n</div>'
    if t == "specs":
        # .spec-rows label/value tables (site CSS owns the styling)
        rows = "\n".join(
            f'<div class="spec-row"><div class="spec-label">{inline(r["label"])}</div>'
            f'<div class="spec-value">{inline(r["value"])}</div></div>'
            for r in b["rows"])
        return f'<div class="spec-rows">\n{rows}\n</div>'
    if t == "cards":
        # .card-grid cards; optional per-card accent colour on the left border
        items = []
        for it in b["items"]:
            style = f' style="border-left:3px solid {it["accent"]};"' if it.get("accent") else ""
            items.append(f'<div class="card"{style}>\n<p class="card-title">{inline(it["title"])}</p>\n'
                         f'<p class="card-desc">{inline(it["text"])}</p>\n</div>')
        return '<div class="card-grid">\n' + "\n".join(items) + '\n</div>'
    if t == "stats":
        items = "\n".join(
            f'<div class="stat"><span class="num">{it["num"]}</span>'
            f'<span class="label">{inline(it["label"])}</span></div>'
            for it in b["items"])
        return f'<div class="stat-grid">\n{items}\n</div>'
    if t == "callout":
        # variant: blue|green|red|yellow → .info info-<variant>;
        # "invariant" → .invariant-callout
        variant = b.get("variant", "blue")
        text = inline(b["text"])
        if variant == "invariant":
            return f'<div class="invariant-callout">\n<p>{text}</p>\n</div>'
        return f'<div class="info info-{variant}">{text}</div>'
    if t == "diagram":
        return diagram_figure(b, where)
    raise SystemExit(f"FAIL {where}: unknown block type `{t}`")


def diagram_figure(b, where):
    """archify diagram as a cohesive part of the page: a lazy iframe embed
    (runtime shared via archify-runtime.js, rendered by `diagrams`) with an
    explicit open-standalone escape, or a linked card."""
    name = b["src"]
    if name.endswith(".json"):
        name = name[: -len(".json")]
    href = f"diagrams/{name}.html"
    title = b.get("title", name)
    if b.get("mode", "embed") == "link":
        return (f'<figure class="diagram-link"><a href="{href}" target="_blank">'
                f'{title} — interactive diagram ↗</a></figure>')
    height = b.get("height", 560)
    return (f'<figure class="diagram-embed">\n'
            f'<iframe src="{href}" loading="lazy" title="{title}" '
            f'style="height:{height}px"></iframe>\n'
            f'<figcaption><a href="{href}" target="_blank">Open standalone ↗</a></figcaption>\n'
            f'</figure>')


# ---------------------------------------------------------------------------
# docs-src loading

def load_json(path):
    try:
        return json.loads(path.read_text())
    except json.JSONDecodeError as e:
        raise SystemExit(f"FAIL {path}: invalid JSON ({e})")


def site_and_pages(root):
    src = root / "docs-src"
    if not (src / "site.json").is_file():
        raise SystemExit(f"FAIL {src}/site.json not found — this repo isn't on the docs-src "
                         "runtime yet (see the docs-site skill for the site.json shape)")
    site = load_json(src / "site.json")
    pages = []
    for f in sorted(src.glob("*.json")):
        if f.name == "site.json":
            continue
        pages.append(load_json(f))
    return site, pages


def render_page(site, page, root):
    content = "\n\n".join(render_block(b, page.get("page", "?")) for b in page["blocks"])
    has_mermaid = 'class="mermaid"' in content
    subtitle = f'<p class="subtitle">{page["subtitle"]}</p>\n' if page.get("subtitle") else ""
    nav = site.get("nav", "")
    active = page.get("active")
    if active and nav:
        nav = nav.replace(f'<a href="{active}"', f'<a class="active" href="{active}"', 1)
    html = (
        site["template"]
        .replace("__MERMAID_HEAD__", site.get("mermaid_head", "") if has_mermaid else "")
        .replace("__MERMAID_TAIL__", site.get("mermaid_tail", "") if has_mermaid else "")
        .replace("__TITLE__", page["title"])
        .replace("__HEAD__", page.get("head_html", ""))
        .replace("__NAV__", nav)
        .replace("__H1__", page.get("h1", page["title"].split(" — ")[0]))
        .replace("__SUBTITLE__", subtitle)
        .replace("__CONTENT__", content)
        .replace("__SOURCE_URL__", page.get("source_url", ""))
        .replace("__SOURCE_NAME__", page.get("source_name", page.get("source_url", "")))
        .replace("__GITHUB__", site.get("github", ""))
    )
    return html


# ---------------------------------------------------------------------------
# archify diagram publishing with the shared viewer runtime

def archify_path(root, args):
    p = pathlib.Path(args.archify) if args.archify else root / "tools" / "archify" / "bin" / "archify.mjs"
    if not p.is_file():
        raise SystemExit(f"FAIL archify runtime not found at {p} (vendor tools/archify first)")
    pkg = p.parent.parent / "package.json"
    if pkg.is_file():
        v = load_json(pkg).get("version")
        if v != EXPECTED_ARCHIFY_VERSION:
            raise SystemExit(f"FAIL archify runtime {p} is v{v}, pipeline pins v{EXPECTED_ARCHIFY_VERSION} "
                             f"— re-vendor tools/archify or bump the pin together")
    return p


def run_json(cmd, what):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        tail = (r.stdout or "").strip().splitlines()[-6:]
        raise SystemExit(f"FAIL {what} (exit {r.returncode}):\n" + "\n".join(tail) + ("\n" + r.stderr.strip() if r.stderr.strip() else ""))
    return r.stdout


RUNTIME_BLOCK_RX = re.compile(
    r"<script>(\s*" + re.escape(ARCHIFY_RUN_MARKER) + r".*?)</script>", re.S)


def split_viewer_runtime(artifact: pathlib.Path, runtime_path: pathlib.Path):
    """Move the inlined viewer JS out of one artifact into the shared
    archify-runtime.js; reference it by src. Marker-anchored: fails loudly
    if upstream ever changes the block shape. Returns the runtime sha."""
    html = artifact.read_text()
    m = RUNTIME_BLOCK_RX.search(html)
    if not m:
        raise SystemExit(f"FAIL {artifact.name}: viewer runtime block (`{ARCHIFY_RUN_MARKER}`) not found — "
                         "upstream template changed; re-check the split regex")
    js = m.group(1)
    if runtime_path.exists():
        old = hashlib.sha256(runtime_path.read_text().encode()).hexdigest()[:12]
        new = hashlib.sha256(js.encode()).hexdigest()[:12]
        if old != new:
            raise SystemExit(f"FAIL runtime mismatch: {runtime_path.name} already written "
                             f"({old}) differs from {artifact.name}'s runtime ({new})")
    else:
        runtime_path.write_text(js)
    artifact.write_text(html[:m.start()] + f"<script src=\"{runtime_path.name}\"></script>" + html[m.end():])
    return hashlib.sha256(js.encode()).hexdigest()[:12]


def cmd_diagrams(args):
    root = pathlib.Path(args.root).resolve()
    dsrc = root / "docs-src" / "diagrams"
    outdir = root / "docs" / "diagrams"
    if not dsrc.is_dir():
        print("no docs-src/diagrams/ — nothing to publish")
        return 0
    arch = archify_path(root, args)
    outdir.mkdir(parents=True, exist_ok=True)
    runtime_path = outdir / RUNTIME_JS_NAME
    sha = None
    for cand in sorted(dsrc.glob("*.json")):
        doc = load_json(cand)
        dtype = doc.get("diagram_type") or (doc.get("meta") or {}).get("type")
        if dtype not in DIAGRAM_TYPES:
            raise SystemExit(f"FAIL {cand.name}: diagram_type `{dtype}` is not an archify diagram type "
                             f"({', '.join(DIAGRAM_TYPES)})")
        # revision: "HEAD" convention — evidence pinned to the commit being
        # deployed, so a shallow CI checkout always satisfies verification
        # and the committed candidate never needs per-commit churn.
        repo = doc.get("meta") or {}
        if isinstance(repo.get("repository"), dict) and repo["repository"].get("revision") == "HEAD":
            head = subprocess.run(["git", "-C", str(root), "rev-parse", "HEAD"],
                                  capture_output=True, text=True)
            if head.returncode != 0:
                raise SystemExit(f"FAIL {cand.name}: revision HEAD but {root} is not a git repo")
            repo["repository"]["revision"] = head.stdout.strip()
            staged = dsrc / (cand.stem + ".render-tmp.json")
            staged.write_text(json.dumps(doc, ensure_ascii=False))
            cand_for_gates = staged
        else:
            staged = None
            cand_for_gates = cand
        out = outdir / (cand.stem + ".html")
        # The output path OWNS its check evidence (archify sidecars): a stale
        # sidecar from a previous failed run poisons every later check at
        # this path. Purge before rendering fresh.
        for sidecar in outdir.glob(cand.stem + ".*"):
            if sidecar.suffix == ".json" and sidecar != runtime_path:
                sidecar.unlink()
        try:
            run_json(["node", str(arch), "validate", dtype, str(cand_for_gates), "--json", "--repo-root", str(root)],
                     f"archify validate {cand.name}")
            run_json(["node", str(arch), "render", dtype, str(cand_for_gates), str(out), "--repo-root", str(root)],
                     f"archify render {cand.name}")
        finally:
            if staged is not None:
                staged.unlink(missing_ok=True)
        # Upstream gates run on the SELF-CONTAINED artifact: browser-check
        # loads artifacts in isolation (no sibling files), so after the
        # runtime split its sandbox would 404 the src and fail spuriously.
        # The split itself is verified below by marker assertions.
        if not args.skip_browser_check:
            run_json(["node", str(arch), "browser-check", str(out), "--json"],
                     f"browser-check {out.name} (self-contained)")
        s = split_viewer_runtime(out, runtime_path)
        html = out.read_text()
        if html.count(f"<script src=\"{RUNTIME_JS_NAME}\">") != 1 or ARCHIFY_RUN_MARKER in html:
            raise SystemExit(f"FAIL {out.name}: post-split artifact malformed")
        if sha is None:
            sha = s
        print(f"diagram {cand.name} -> {out.relative_to(root)} (runtime sha {s})")
    if runtime_path.exists():
        print(f"shared viewer runtime: {runtime_path.relative_to(root)} (sha {sha}) — "
              "verify visually once after pipeline changes")
    return 0


# ---------------------------------------------------------------------------
# commands

def cmd_render(args):
    root = pathlib.Path(args.root).resolve()
    site, pages = site_and_pages(root)
    if not pages:
        raise SystemExit("FAIL no page JSONs in docs-src/ (bespoke pages belong in site chrome or stay hand-built)")
    for page in pages:
        name = page.get("page") or ""
        if not name:
            raise SystemExit(f"FAIL page JSON missing `page` (file for docs-src/{name}.json?)")
        for b in page.get("blocks", []):
            _require(b, "block", name)
        if page.get("active") and site.get("nav") and f'href="{page["active"]}"' not in site["nav"]:
            print(f"WARN {name}: active `{page['active']}` not found in site nav")
    for page in pages:
        name = page["page"]
        out = root / "docs" / f"{name}.html"
        ignored = subprocess.run(
            ["git", "-C", str(root), "check-ignore", "-q", f"docs/{name}.html"],
            capture_output=True,
        ).returncode == 0
        if not ignored:
            print(f"WARN docs/{name}.html is NOT gitignored — a generated page must not be "
                  "dual-maintained; add it to .gitignore (and git rm the hand page).")
        out.write_text(render_page(site, page, root))
        print(f"rendered docs-src/{name}.json -> docs/{name}.html ({len(page['blocks'])} blocks)")
    return 0


def cmd_validate(args):
    root = pathlib.Path(args.root).resolve()
    site, pages = site_and_pages(root)
    if not str(site.get("template") or "").strip():
        raise SystemExit("FAIL site.json missing `template`")
    diagram_names = {f.stem for f in (root / "docs-src" / "diagrams").glob("*.json")} \
        if (root / "docs-src" / "diagrams").is_dir() else set()
    n_blocks = 0
    for page in pages:
        name = page.get("page") or pathlib.Path(page.get("__file__", "?")).stem
        if not name:
            raise SystemExit("FAIL a page JSON is missing `page`")
        for b in page.get("blocks", []):
            _require(b, "block", name)
            if b.get("type") == "diagram":
                dn = b["src"][: -len(".json")] if b["src"].endswith(".json") else b["src"]
                if dn not in diagram_names:
                    raise SystemExit(f"FAIL {name}: diagram block points at docs-src/diagrams/{dn}.json "
                                     "which does not exist")
            n_blocks += 1
    print(f"OK site + {len(pages)} pages ({n_blocks} blocks), "
          f"{len(diagram_names)} diagram candidate(s) — all block types known, diagram refs resolve")
    return 0


def cmd_list(args):
    root = pathlib.Path(args.root).resolve()
    _, pages = site_and_pages(root)
    print(f"archify runtime pin: v{EXPECTED_ARCHIFY_VERSION} (tools/archify)")
    for page in pages:
        n_diagrams = sum(1 for b in page.get("blocks", []) if b.get("type") == "diagram")
        print(f"  docs-src/{page['page']}.json -> docs/{page['page']}.html "
              f"({len(page['blocks'])} blocks{', %d diagram(s)' % n_diagrams if n_diagrams else ''})")
    dsrc = root / "docs-src" / "diagrams"
    if dsrc.is_dir():
        for f in sorted(dsrc.glob("*.json")):
            dtype = (load_json(f).get("meta") or {}).get("type", "?")
            print(f"  docs-src/diagrams/{f.name} [{dtype}] -> docs/diagrams/{f.stem}.html")
    return 0


def cmd_browser_check(args):
    """Re-render each diagram candidate and browser-check the self-contained
    form (the published artifacts are post-split; archify's sandbox cannot
    load their sibling runtime file)."""
    root = pathlib.Path(args.root).resolve()
    dsrc = root / "docs-src" / "diagrams"
    if not dsrc.is_dir():
        print("no docs-src/diagrams/ — nothing to check")
        return 0
    arch = archify_path(root, args)
    import tempfile
    for cand in sorted(dsrc.glob("*.json")):
        doc = load_json(cand)
        dtype = doc.get("diagram_type") or (doc.get("meta") or {}).get("type")
        with tempfile.TemporaryDirectory() as td:
            tmp = pathlib.Path(td) / "check.html"
            run_json(["node", str(arch), "render", dtype, str(cand), str(tmp)],
                     f"archify render {cand.name} (for check)")
            run_json(["node", str(arch), "browser-check", str(tmp), "--json"],
                     f"browser-check {cand.name} (self-contained)")
        print(f"browser-check OK {cand.name} (self-contained form)")
    return 0


# ---------------------------------------------------------------------------
# convert-md: one-off markdown -> blocks migration (tokenizer ported verbatim
# from phoenix-lake render_docs.py so conversion is deterministic)

RAW_TAGS = ("div", "svg", "table", "details", "figure", "h1", "h2", "h3", "h4", "p", "pre")
H_RE = re.compile(r"^(#{1,4})\s+(.*)$")
BULLET_RE = re.compile(r"^(\s*)[-*]\s+(.*)$")
NUM_RE = re.compile(r"^(\s*)\d+\.\s+(.*)$")
FENCE_RE = re.compile(r"^```(\w*)\s*$")
TABLE_SEP_RE = re.compile(r"^\s*\|?[\s:|-]+\|[\s:|-]*$")


def md_to_blocks(md: str) -> list:
    """Markdown subset -> block dicts. Mirrors render_docs.py's md_to_html
    segmentation exactly; first h1 dropped (title/subtitle live in the page
    manifest). Raise on constructs the corpus never uses."""
    lines = md.splitlines()
    blocks = []
    i = 0
    dropped_h1 = False
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        if line.lstrip().startswith("<!--"):
            comment = []
            while i < len(lines):
                comment.append(lines[i])
                if "-->" in lines[i]:
                    i += 1
                    break
                i += 1
            else:
                raise SystemExit("FAIL HTML comment never closes")
            blocks.append({"type": "comment", "text": "\n".join(comment)})
            continue
        m = re.match(r"^<(\w+)", line)
        if m and m.group(1) in RAW_TAGS:
            tag = m.group(1)
            depth = 0
            out = []
            while i < len(lines):
                ln = lines[i]
                out.append(ln)
                depth += len(re.findall(rf"<{tag}[\s>]", ln))
                depth -= len(re.findall(rf"</{tag}>", ln))
                if depth <= 0:
                    i += 1
                    break
                i += 1
            else:
                raise SystemExit(f"FAIL raw HTML block <{tag}> never closes")
            blocks.append({"type": "html", "text": "\n".join(out)})
            continue
        fm = FENCE_RE.match(line)
        if fm:
            lang = fm.group(1)
            i += 1
            code = []
            while i < len(lines) and not lines[i].startswith("```"):
                code.append(lines[i])
                i += 1
            if i >= len(lines):
                raise SystemExit("FAIL code fence never closes")
            i += 1
            blocks.append({"type": "code", "lang": lang, "text": "\n".join(code)})
            continue
        hm = H_RE.match(line)
        if hm:
            level = len(hm.group(1))
            if level == 1 and not dropped_h1:
                dropped_h1 = True
                i += 1
                continue
            blocks.append({"type": "heading", "level": level, "text": hm.group(2)})
            i += 1
            continue
        if re.match(r"^-{3,}\s*$", line):
            blocks.append({"type": "hr"})
            i += 1
            continue
        if line.startswith(">"):
            quote = []
            while i < len(lines) and lines[i].startswith(">"):
                quote.append(lines[i].lstrip("> ").rstrip())
                i += 1
            blocks.append({"type": "quote", "text": " ".join(q for q in quote if q)})
            continue
        if "|" in line and i + 1 < len(lines) and TABLE_SEP_RE.match(lines[i + 1]):
            header = [c.strip() for c in lines[i].strip().strip("|").split("|")]
            i += 2
            rows = []
            while i < len(lines) and "|" in lines[i] and lines[i].strip():
                rows.append([c.strip() for c in lines[i].strip().strip("|").split("|")])
                i += 1
            blocks.append({"type": "table", "header": header, "rows": rows})
            continue
        if BULLET_RE.match(line) or NUM_RE.match(line):
            items = []  # (level, ordered, text)
            while i < len(lines):
                bm = BULLET_RE.match(lines[i])
                nm = NUM_RE.match(lines[i])
                if bm:
                    items.append((len(bm.group(1)) // 2, False, bm.group(2)))
                elif nm:
                    items.append((len(nm.group(1)) // 2, True, nm.group(2)))
                elif lines[i].startswith(("  ", "\t")) and items and lines[i].strip():
                    items[-1] = (items[-1][0], items[-1][1], items[-1][2] + " " + lines[i].strip())
                elif not lines[i].strip() and i + 1 < len(lines) and (BULLET_RE.match(lines[i + 1]) or NUM_RE.match(lines[i + 1])):
                    i += 1
                    continue
                else:
                    break
                i += 1
            out_items = []
            j = 0
            while j < len(items):
                level, ordered, text = items[j]
                if level == 0:
                    item = {"text": text}
                    j += 1
                    if j < len(items) and items[j][0] > 0:
                        sub = []
                        while j < len(items) and items[j][0] > 0:
                            sub.append({"text": items[j][2], "ordered": items[j][1]})
                            j += 1
                        item["items"] = sub
                    out_items.append(item)
                else:
                    raise SystemExit(f"FAIL list item nested too deep: {text[:40]}")
            blocks.append({"type": "list", "ordered": items[0][1], "items": out_items})
            continue
        para = [line]
        i += 1
        while i < len(lines) and lines[i].strip() and not (
            lines[i].startswith(("#", ">", "```"))
            or BULLET_RE.match(lines[i])
            or NUM_RE.match(lines[i])
            or re.match(r"^<(\w+)", lines[i]) and re.match(r"^<(\w+)", lines[i]).group(1) in RAW_TAGS
        ):
            para.append(lines[i])
            i += 1
        blocks.append({"type": "paragraph", "text": " ".join(para)})
    return blocks


def cmd_convert_md(args):
    src = pathlib.Path(args.md).resolve()
    blocks = md_to_blocks(src.read_text())
    if args.h1:
        blocks.insert(0, {"type": "heading", "level": 1, "text": args.h1})
    out = pathlib.Path(args.out)
    out.write_text(json.dumps({"blocks": blocks}, indent=2, ensure_ascii=False) + "\n")
    counts = {}
    for b in blocks:
        counts[b["type"]] = counts.get(b["type"], 0) + 1
    print(f"{src.name} -> {out} ({len(blocks)} blocks: "
          + ", ".join(f"{k}×{v}" for k, v in sorted(counts.items())) + ")")
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=".", help="repo root (default cwd)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("render", help="render all docs-src pages -> docs/*.html").set_defaults(func=cmd_render)
    sub.add_parser("validate", help="schema-check site + pages + diagram refs").set_defaults(func=cmd_validate)
    sub.add_parser("list", help="show pages, diagrams, runtime pin").set_defaults(func=cmd_list)
    d = sub.add_parser("diagrams", help="archify validate+render+runtime-split+browser-check")
    d.add_argument("--archify", default=None, help="path to archify.mjs (default tools/archify/bin/archify.mjs)")
    d.add_argument("--skip-browser-check", action="store_true", help="skip the post-split browser gate")
    d.set_defaults(func=cmd_diagrams)
    b = sub.add_parser("browser-check", help="browser-check rendered diagram artifacts")
    b.add_argument("--archify", default=None)
    b.set_defaults(func=cmd_browser_check)
    c = sub.add_parser("convert-md", help="markdown page -> blocks JSON (migration aid)")
    c.add_argument("md")
    c.add_argument("out")
    c.add_argument("--h1", default=None, help="h1 text to re-insert at the top (converted pages usually omit it)")
    c.set_defaults(func=cmd_convert_md)
    args = ap.parse_args()
    sys.exit(args.func(args))


if __name__ == "__main__":
    main()

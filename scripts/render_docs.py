#!/usr/bin/env python3
"""Generate docs/ content pages from architecture/ markdown (single-sourcing).

Policy (user decision 2026-12-19): architecture/ md is the only hand-edited
source; mirrored docs/ pages become build artifacts rendered at deploy time
(same pattern as specs/spec.html). Pages NOT in the manifest stay hand-built.

Migration rule — RECONCILE BEFORE GENERATING: hand HTML pages may carry
richer info than the md (diagrams, operational thresholds). Before a page
moves into the manifest, do a two-way merge INTO the md: unique HTML facts
and SVGs port into the md (raw-HTML blocks pass through this renderer
verbatim); md-only sections stay. Only then delete the hand page. Never
generate from an unreconciled md.

Markdown subset (bounded by the chapter corpus): h1-h4, paragraphs, bullet
and numbered lists (one nest level), code fences, pipe tables, blockquotes,
hr, inline code/bold/italic/links, and raw-HTML block passthrough. Unknown
constructs fail loudly rather than render wrongly.

Usage:
  python3 scripts/render_docs.py render   # write manifest pages into docs/
  python3 scripts/render_docs.py list     # show the manifest
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# ---------------------------------------------------------------------------
# Manifest: which docs pages are GENERATED. Everything else is hand-built.
# source: md (canonical); subtitle: the p.subtitle under the h1;
# active: nav href that carries class="active" (first match wins, matching
# the hand pages' convention of marking the top-level/dropdown-header link).
PAGES = [
    {
        "source": "architecture/ducklake-control-plane/07-scaling-boundaries.md",
        "out": "docs/scaling.html",
        "title": "Scaling — Phoenix Lake",
        "subtitle": "Reads auto-scale, writes are serialized. The honest decision rule for when this model fits.",
        "active": "scaling.html",
    },
    {
        "source": "architecture/ducklake-control-plane/01-architecture.md",
        "out": "docs/architecture.html",
        "title": "System Architecture — Phoenix Lake",
        "subtitle": "Four components, two planes, one invariant.",
        "active": "architecture.html",
    },
    {
        "source": "architecture/ducklake-control-plane/06-data-flows.md",
        "out": "docs/data-flows.html",
        "title": "Data Flows — Phoenix Lake",
        "subtitle": "Three flows exercise the whole system. Each follows the same invariant.",
        "active": "data-flows.html",
    },
    {
        "source": "architecture/ducklake-control-plane/02-phoenix-app.md",
        "out": "docs/phoenix.html",
        "title": "Phoenix — Phoenix Lake",
        "subtitle": "Phoenix does no heavy data work; it coordinates. API, LiveView, Oban, Auth — the brain of the system.",
        "active": "phoenix.html",
    },
    {
        "source": "architecture/ducklake-control-plane/09-dbt-integration.md",
        "out": "docs/dbt.html",
        "title": "dbt Integration — Phoenix Lake",
        "subtitle": "Users bring their own dbt models via Git-synced repos. The platform provides the execution environment; the user provides the SQL.",
        "active": "dbt.html",
    },
    {
        "source": "architecture/ducklake-control-plane/05-s3-storage.md",
        "out": "docs/s3.html",
        "title": "Storage — Phoenix Lake",
        "subtitle": "Pluggable Parquet storage. S3, local disk, or Azure Blob — the adapter is swappable via config. Three enforced DuckLake catalogs plus a plain staging prefix.",
        "active": "s3.html",
    },
    {
        "source": "architecture/ducklake-control-plane/04-postgres-ducklake.md",
        "out": "docs/postgres.html",
        "title": "Postgres — Phoenix Lake",
        "subtitle": "One Postgres instance serves two roles: app metadata and the DuckLake catalog. Keeping them together makes the write-then-publish invariant a single transaction.",
        "active": "postgres.html",
    },
    {
        "source": "architecture/ducklake-control-plane/03-duckdb-service.md",
        "out": "docs/duckdb-service.html",
        "title": "DuckDB Service — Phoenix Lake",
        "subtitle": "Compute engine — query execution, data ingestion, dbt transformation, Parquet management.",
        "active": "duckdb-service.html",
    },
    {
        "source": "architecture/AUTH_MODULE.md",
        "out": "docs/auth.html",
        "title": "Auth Module — Phoenix Lake",
        "subtitle": "Two authentication paths, one authorization model. All auth logic lives in the control plane — DuckDB never sees unauthenticated work.",
        "active": "auth.html",
    },
    {
        "source": "architecture/GLOSSARY.md",
        "out": "docs/glossary.html",
        "title": "Glossary — Phoenix Lake",
        "subtitle": "Core concepts and technology choices with trade-offs.",
        "active": "glossary.html",
    },
    {
        "source": "architecture/DEPLOYMENT.md",
        "out": "docs/deployment.html",
        "title": "Deployment — Phoenix Lake",
        "subtitle": "Docker Compose, Kubernetes, and AWS deployment modes with environment config.",
        "active": "deployment.html",
    },
    {
        "source": "architecture/INDEX.md",
        "out": "docs/index.html",
        "title": "Phoenix Lake",
        "subtitle": "Greenfield \"minimum viable lakehouse\" — Elixir/Phoenix control plane, DuckDB engine, one Postgres + three DuckLake catalogs, Parquet on pluggable storage.",
        "active": "index.html",
    },
]

# Shared-runtime principle (user directive 2026-12-19): EVERY docs page flows
# through this renderer eventually — no page stays a hand-maintained island.
# Pending pages migrate one at a time: two-way reconcile (port HTML-only
# facts/diagrams INTO the md, keep md-only sections), then move the entry
# into PAGES and git rm the hand page. This list is the remaining queue.
PENDING = []

# Permanently hand-built (outside the shared runtime by design):
#   docs/ui.html  — the dashboard MOCKUP itself is the artifact (bespoke
#                   HTML/CSS; UI_DESIGN.md documents the design)
#   docs/api.html — Swagger UI wrapper around openapi.yaml (external
#                   viewer; nothing to generate)

GITHUB = "https://github.com/TRANTANKHOA/phoenix-lake"

# ---------------------------------------------------------------------------
# Markdown subset renderer

RAW_TAGS = ("div", "svg", "table", "details", "figure",
            # heading/p/pre lines sit BETWEEN raw divs in whole-ported mds
            # (deployment, index, duckdb-service): pass them through
            # instead of escaping them into visible literal text
            "h1", "h2", "h3", "h4", "p", "pre")
H_RE = re.compile(r"^(#{1,4})\s+(.*)$")
BULLET_RE = re.compile(r"^(\s*)[-*]\s+(.*)$")
NUM_RE = re.compile(r"^(\s*)\d+\.\s+(.*)$")
FENCE_RE = re.compile(r"^```(\w*)\s*$")
TABLE_SEP_RE = re.compile(r"^\s*\|?[\s:|-]+\|[\s:|-]*$")


def inline(text: str) -> str:
    """Inline markdown → HTML (code spans protected from other rules)."""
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


def raw_block(lines, i):
    """Consume a raw-HTML block starting at lines[i]; returns (html, next_i).

    Depth-counts the opening tag so blank lines and nested tags inside the
    block (SVG art is full of both) survive intact.
    """
    m = re.match(r"^<(\w+)", lines[i])
    tag = m.group(1)
    depth = 0
    out = []
    while i < len(lines):
        line = lines[i]
        out.append(line)
        depth += len(re.findall(rf"<{tag}[\s>]", line))
        depth -= len(re.findall(rf"</{tag}>", line))
        if depth <= 0:
            return "\n".join(out), i + 1
        i += 1
    raise ValueError(f"raw HTML block <{tag}> never closes (started at line {i})")


def list_block(lines, i):
    """Consume a bullet/numbered list (one nesting level) → (html, next_i)."""
    items = []  # (level, ordered, text)
    while i < len(lines):
        b = BULLET_RE.match(lines[i])
        n = NUM_RE.match(lines[i])
        if b:
            items.append((len(b.group(1)) // 2, False, b.group(2)))
        elif n:
            items.append((len(n.group(1)) // 2, True, n.group(2)))
        elif lines[i].startswith(("  ", "\t")) and items and lines[i].strip():
            items[-1] = (items[-1][0], items[-1][1], items[-1][2] + " " + lines[i].strip())
        elif not lines[i].strip() and i + 1 < len(lines) and (BULLET_RE.match(lines[i + 1]) or NUM_RE.match(lines[i + 1])):
            i += 1
            continue
        else:
            break
        i += 1

    # two-level renderer: top items at level 0, one nested run each
    top_tag = "ol" if items[0][1] else "ul"
    html = [f"<{top_tag}>"]
    j = 0
    while j < len(items):
        level, ordered, text = items[j]
        if level == 0:
            html.append(f"<li>{inline(text)}")
            j += 1
            if j < len(items) and items[j][0] > 0:
                sub_tag = "ol" if items[j][1] else "ul"
                html.append(f"<{sub_tag}>")
                while j < len(items) and items[j][0] > 0:
                    html.append(f"<li>{inline(items[j][2])}</li>")
                    j += 1
                html.append(f"</{sub_tag}>")
            html.append("</li>")
        else:
            raise ValueError(f"list item nested too deep: {items[j][2][:40]}")
    html.append(f"</{top_tag}>")
    return "\n".join(html), i


def table_block(lines, i):
    header = [c.strip() for c in lines[i].strip().strip("|").split("|")]
    i += 2  # skip separator
    rows = []
    while i < len(lines) and "|" in lines[i] and lines[i].strip():
        rows.append([c.strip() for c in lines[i].strip().strip("|").split("|")])
        i += 1
    out = ["<table>", "<thead><tr>" + "".join(f"<th>{inline(c)}</th>" for c in header) + "</tr></thead>", "<tbody>"]
    for row in rows:
        out.append("<tr>" + "".join(f"<td>{inline(c)}</td>" for c in row) + "</tr>")
    out += ["</tbody>", "</table>"]
    return "\n".join(out), i


def md_to_html(md: str, drop_first_h1: bool = True) -> str:
    lines = md.splitlines()
    out = []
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
                raise ValueError("HTML comment never closes")
            out.append("\n".join(comment))  # invisible in HTML; keeps md notes
            continue

        m = re.match(r"^<(\w+)", line)
        if m and m.group(1) in RAW_TAGS:
            html, i = raw_block(lines, i)
            out.append(html)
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
                raise ValueError("code fence never closes")
            i += 1
            cls = f' class="language-{lang}"' if lang else ""
            body = "\n".join(code).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            out.append(f"<pre><code{cls}>{body}</code></pre>")
            continue

        hm = H_RE.match(line)
        if hm:
            level = len(hm.group(1))
            if level == 1:
                if drop_first_h1 and not dropped_h1:
                    dropped_h1 = True  # manifest title/subtitle replace it
                    i += 1
                    continue
                out.append(f"<h1>{inline(hm.group(2))}</h1>")
            else:
                out.append(f"<h{level}>{inline(hm.group(2))}</h{level}>")
            i += 1
            continue

        if re.match(r"^-{3,}\s*$", line):
            out.append("<hr>")
            i += 1
            continue

        if line.startswith(">"):
            quote = []
            while i < len(lines) and lines[i].startswith(">"):
                quote.append(lines[i].lstrip("> ").rstrip())
                i += 1
            out.append("<blockquote><p>" + inline(" ".join(q for q in quote if q)) + "</p></blockquote>")
            continue

        if "|" in line and i + 1 < len(lines) and TABLE_SEP_RE.match(lines[i + 1]):
            html, i = table_block(lines, i)
            out.append(html)
            continue

        if BULLET_RE.match(line) or NUM_RE.match(line):
            html, i = list_block(lines, i)
            out.append(html)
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
        out.append("<p>" + inline(" ".join(para)) + "</p>")
    return "\n\n".join(out)


# ---------------------------------------------------------------------------
# Page chrome (shared with the hand-built pages: styles.css, nav, footer)

NAV = """<nav class="site-nav">
  <a class="brand" href="index.html"><span>🦆</span> Phoenix Lake</a>
  <a href="index.html">Overview</a>
  <div class="nav-dropdown">
    <a href="architecture.html">Design</a>
    <div class="dropdown-menu">
      <a href="architecture.html"><span class="nav-icon">📐</span><span class="nav-label">Architecture<span class="nav-desc">System overview, components, boundaries</span></span></a>
      <a href="phoenix.html"><span class="nav-icon">🔮</span><span class="nav-label">Phoenix<span class="nav-desc">Control plane, API, LiveView, Oban</span></span></a>
      <a href="duckdb-service.html"><span class="nav-icon">🦆</span><span class="nav-label">DuckDB Service<span class="nav-desc">Compute engine, queries, ingestion</span></span></a>
      <a href="postgres.html"><span class="nav-icon">🐘</span><span class="nav-label">Postgres<span class="nav-desc">Catalogs, app metadata, DuckLake</span></span></a>
      <a href="s3.html"><span class="nav-icon">🪣</span><span class="nav-label">S3<span class="nav-desc">Storage, staging, partitioning</span></span></a>
      <div class="dropdown-divider"></div>
      <a href="data-flows.html"><span class="nav-icon">🔀</span><span class="nav-label">Data Flows<span class="nav-desc">Ingestion, query, transformation</span></span></a>
      <a href="auth.html"><span class="nav-icon">🔐</span><span class="nav-label">Auth<span class="nav-desc">Tokens, IdP, grants, roles</span></span></a>
      <a href="ui.html"><span class="nav-icon">🖥️</span><span class="nav-label">UI Mockup<span class="nav-desc">LiveView dashboard preview</span></span></a>
    </div>
  </div>
  <div class="nav-dropdown">
    <a href="scaling.html">Build</a>
    <div class="dropdown-menu">
      <a href="scaling.html"><span class="nav-icon">📈</span><span class="nav-label">Scaling<span class="nav-desc">Reads, writes, boundaries</span></span></a>
      <a href="dbt.html"><span class="nav-icon">🔄</span><span class="nav-label">dbt<span class="nav-desc">Git-synced transformations</span></span></a>
      <a href="deployment.html"><span class="nav-icon">🚀</span><span class="nav-label">Deployment<span class="nav-desc">Docker, K8s, AWS</span></span></a>
      <a href="api.html"><span class="nav-icon">📡</span><span class="nav-label">API Reference<span class="nav-desc">OpenAPI spec, Swagger UI</span></span></a>
      <a href="spec.html"><span class="nav-icon">✅</span><span class="nav-label">Specs<span class="nav-desc">Given/When/Then behaviors, CI-linked</span></span></a>
    </div>
  </div>
  <a href="glossary.html">Glossary</a>
<button class="dark-toggle" onclick="toggleTheme()" aria-label="Toggle dark mode">🌙</button>
</nav>"""

PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>__TITLE__</title>
<link rel="icon" href="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100'><text y='.9em' font-size='90'>🦆</text></svg>">
<link rel="stylesheet" href="styles.css">
__MERMAID_HEAD__
</head>
<body>

__NAV__

<main>
<h1>__H1__</h1>
__SUBTITLE__
__CONTENT__
</main>

<footer class="site-footer">
  <p>Design spec: <a href="__SOURCE_URL__">__SOURCE_NAME__</a> · full set: <a href="__GITHUB__/tree/main/architecture/ducklake-control-plane">architecture/ducklake-control-plane/</a> · Phoenix Lake</p>
</footer>
__MERMAID_TAIL__
<script>document.querySelectorAll("a[href^=\\"http\\"]").forEach(a=>a.target="_blank")</script>
<script>
function toggleTheme() {
  const html = document.documentElement;
  const current = html.getAttribute("data-theme");
  const next = current === "dark" ? "light" : "dark";
  html.setAttribute("data-theme", next);
  localStorage.setItem("theme", next);
  document.querySelector(".dark-toggle").textContent = next === "dark" ? "\\u2600\\uFE0F" : "\\uD83C\\uDF19";
}
(function() {
  const saved = localStorage.getItem("theme") || "light";
  document.documentElement.setAttribute("data-theme", saved);
  const btn = document.querySelector(".dark-toggle");
  if (btn) btn.textContent = saved === "dark" ? "\\u2600\\uFE0F" : "\\uD83C\\uDF19";
})();
</script>
</body>
</html>
"""


MERMAID_HEAD = ('<script src="https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.min.js"></script>'
                "<!-- loaded only for pages whose content uses mermaid blocks -->")
MERMAID_TAIL = """<script>mermaid.initialize({ startOnLoad: true, theme: 'default', themeVariables: { primaryColor: '#ede9fe', primaryTextColor: '#1e1b4b', primaryBorderColor: '#7c3aed', lineColor: '#64748b', secondaryColor: '#dbeafe', tertiaryColor: '#f0fdf4', noteBkgColor: '#fef3c7', noteTextColor: '#92400e', noteBorderColor: '#f59e0b' } });</script>"""


def render_page(page: dict) -> str:
    src = ROOT / page["source"]
    content = md_to_html(src.read_text())
    has_mermaid = 'class="mermaid"' in content
    subtitle = f'<p class="subtitle">{page["subtitle"]}</p>\n' if page.get("subtitle") else ""
    nav = NAV
    active = page.get("active")
    if active:
        nav = nav.replace(f'<a href="{active}"', f'<a class="active" href="{active}"', 1)
    name = src.name
    html = (
        PAGE.replace("__MERMAID_HEAD__", MERMAID_HEAD if has_mermaid else "")
        .replace("__MERMAID_TAIL__", MERMAID_TAIL if has_mermaid else "")
        .replace("__TITLE__", page["title"])
        .replace("__NAV__", nav)
        .replace("__H1__", page["title"].split(" — ")[0])
        .replace("__SUBTITLE__", subtitle)
        .replace("__CONTENT__", content)
        .replace("__SOURCE_URL__", f"{GITHUB}/blob/main/{page['source']}")
        .replace("__SOURCE_NAME__", name)
        .replace("__GITHUB__", GITHUB)
    )
    return html


def cmd_render(_args):
    import subprocess

    for page in PAGES:
        out = ROOT / page["out"]
        ignored = subprocess.run(
            ["git", "-C", str(ROOT), "check-ignore", "-q", page["out"]],
            capture_output=True,
        ).returncode == 0
        if not ignored:
            print(
                f"WARN {page['out']} is NOT gitignored — a generated page must not be\n"
                "     dual-maintained; add it to .gitignore (and git rm the hand page)."
            )
        out.write_text(render_page(page))
        print(f"rendered {page['source']} -> {page['out']}")
    return 0


def cmd_list(_args):
    print("generated (in the shared runtime):")
    for page in PAGES:
        print(f"  {page['source']} -> {page['out']}")
    print("pending reconcile (still hand-built):")
    for page in PENDING:
        src = page["source"] or "(bespoke content — author a source md)"
        print(f"  {page['out']} <- {src}")
    return 0


def main():
    import argparse

    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("render", help="write manifest pages into docs/").set_defaults(func=cmd_render)
    sub.add_parser("list", help="show the manifest").set_defaults(func=cmd_list)
    a = ap.parse_args()
    sys.exit(a.func(a))


if __name__ == "__main__":
    main()

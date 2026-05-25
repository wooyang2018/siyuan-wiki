# Karpathy's LLM Wiki Pattern — Original Reference

Source: https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f

## Core Insight

"The wiki is a persistent, compounding artifact. The knowledge is compiled once and then kept current, not re-derived on every query."

Human curates sources and asks questions; LLM maintains the knowledge system. Obsidian becomes the IDE, the LLM becomes the programmer, and the wiki becomes the codebase.

## Why This Beats RAG

Traditional RAG rediscovers knowledge on every query — it searches raw sources, pulls relevant chunks, and synthesizes an answer from scratch. The LLM Wiki compiles knowledge once into maintained pages, so queries hit pre-synthesized, cross-referenced content.

## Key Operations

| Operation | What it does | When to use |
|---|---|---|
| **Ingest** | Read new sources, extract key information, update 10-15 wiki pages, maintain consistency | When new documents arrive |
| **Query** | Answer questions against compiled wiki with citations | When the user asks something |
| **Lint** | Identify contradictions, orphaned pages, stale claims, missing cross-references | Periodic maintenance |

## Recommended Tools (in Karpathy's original pattern)

- **Obsidian** — IDE for browsing and exploring the wiki
- **Web Clipper** — Browser extension for converting articles to markdown
- **Marp** — Markdown-based slide decks from wiki content
- **Dataview** — Obsidian plugin for querying page metadata
- **qmd** — Local search engine with BM25/vector hybrid search

## Adaptation in this Fork (SiYuan-backed)

This fork keeps every conceptual primitive of Karpathy's pattern (compile-don't-retrieve, persistent compounding artifact, ingest/query/lint as core operations) but swaps the storage and tooling layer:

- **Obsidian → SiYuan.** SiYuan is itself the IDE, accessible at `http://localhost:6806` once the desktop client is running. Wiki documents are SiYuan documents inside one named notebook (`SIYUAN_NOTEBOOK_ID` + `SIYUAN_NOTEBOOK_NAME`).
- **Filesystem markdown → block index.** Pages still serialise as markdown bodies (so export and migration stay sane), but the canonical query path is `siyuan-sisyphus search query_sql` against SiYuan's block index, projecting `custom-*` attributes out of each document's `ial` column. Page bodies are read only when the index can't answer.
- **Dataview → `query_sql` + (optional) Database Blocks.** SQL queries against the block index handle most metadata-driven views; SiYuan 3.0+ Database Blocks give an interactive editor surface for users who want filter/sort/group inside the SiYuan client.
- **qmd → `search fulltext`.** SiYuan ships a server-maintained BM25 fulltext index that covers the same retrieval need; no separate embedding pipeline.
- **Web Clipper → `ingest-url`.** A skill in this fork fetches a URL, distils it, and writes the page through `siyuan-sisyphus fs write` rather than dropping a markdown file into a folder.
- **Backlinks (Obsidian's grep-the-vault) → `search get_backlinks`.** Server-maintained, both wikilink references and plain-text mentions, queryable in O(deg) per page.

Karpathy's principles ("compile, don't retrieve"; "the wiki is a programming artifact"; "links are the spine, not the decoration") still drive every skill here — only the substrate changed.

## Applications

- Personal tracking (goals, psychology, self-improvement)
- Research (building comprehensive understanding over weeks/months)
- Book annotation (companion wikis with characters, themes, plot connections)
- Team/business (wikis from Slack threads, meeting transcripts)
- Due diligence, competitive analysis, trip planning

## Community Extensions Worth Knowing

- **Provenance tracking** — Record which source files produced each claim, detect staleness through content hashing
- **Hierarchical inheritance** — Parent-child page relationships instead of flat indexing
- **Decision records** — Capture why the wiki evolved, not just what changed
- **Two-tier LLMs** — Local models for sensitive data, cloud for the rest
- **Graph databases** — Typed ontologies instead of markdown links

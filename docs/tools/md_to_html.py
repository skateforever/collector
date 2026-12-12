#!/usr/bin/env python3
"""
Faithful, structure-preserving Markdown -> HTML converter for collector's
own docs/*.md files, wrapping the result in the same page shell used by
docs/collector_how_works_*.html, docs/CONTRIBUTING-*.html and docs/index.html
(docs/assets/style.css — h1-h4, p, a, code/pre, table, blockquote/.warn,
nav.crosslinks, footer.back-link, .lang-switch).

Not a general-purpose Markdown engine — it only implements the constructs
actually used in those docs: headings (#, ##, ###, ####), fenced code
blocks, pipe tables, blockquotes, ordered/unordered lists with one level
of nesting, and inline bold/italic/code/links. Every non-blank source line
becomes its own block-level element (these docs never soft-wrap a
paragraph across lines without meaning it as a visible break), matching
how GitHub's own GFM renderer turns a bare newline inside a paragraph into
a <br>, not a joined sentence (verified against api.github.com/markdown).
A `\\|` escape resolves to a literal `|` outside code spans (the only
CommonMark backslash-escape this corpus actually uses).

Usage:
    python3 docs/tools/md_to_html.py docs/SOME_DOC.md docs/SOME_DOC.html \\
        --lang pt-BR \\
        --title "Título da página" \\
        --description "Descrição de uma linha para <meta name=description>." \\
        --lang-switch-href SOME_DOC-en-us.html \\
        --lang-switch-label "Read this in English" \\
        --nav index.html="Índice" \\
        --nav CONTRIBUTING-pt-br.html="Guia de colaboração" \\
        --nav sequence-diagram-pt-br.html="Diagramas de sequência" \\
        --nav TODO.md="Backlog"

--lang-switch-href/--lang-switch-label are optional (omit both to skip the
language-switch line entirely, e.g. for a doc with no bilingual pair).
--nav may be repeated; order is preserved. --nav-aria and --back-label
default to the pt-BR or en-US wording based on --lang, override either if
the page needs different phrasing (first used to make the four pairs
these were originally written for: see git log for `docs: give
collector_how_works and CONTRIBUTING real HTML renders`).
"""
import argparse
import re
import sys

# --- Markdown body -> HTML (collector_md2html.py) -------------------------

LIST_RE = re.compile(r"^(\s*)(?:(\d+)\.|-)\s+(.*)$")
TABLE_SEP_RE = re.compile(r"^\s*\|?[\s:\-]+\|[\s:\-\|]*$")


def escape_html(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def fix_href(href: str) -> str:
    if href.startswith("docs/"):
        return href[len("docs/"):]
    return href


def inline(text: str) -> str:
    text = escape_html(text)

    # Protect code spans so later regexes don't touch their contents.
    codes = []

    def stash_code(m):
        codes.append(m.group(1))
        return "\x00CODE%d\x00" % (len(codes) - 1)

    text = re.sub(r"`([^`]+?)`", stash_code, text)

    # CommonMark backslash-escapes (only `\|` shows up in this corpus,
    # used by the author even outside table cells) resolve to the literal
    # punctuation character; escapes don't apply inside code spans, which
    # are already stashed out of `text` by this point.
    text = text.replace("\\|", "|")

    # Links: [text](url)
    def repl_link(m):
        label, href = m.group(1), m.group(2)
        return '<a href="%s">%s</a>' % (fix_href(href), label)

    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", repl_link, text)

    # Bold (must run before italic so ** is consumed first). DOTALL: a
    # bold/italic span can legitimately wrap across a source line break
    # that we've preserved as an embedded "\n" (turned into <br> later).
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text, flags=re.DOTALL)

    # Italic (single asterisk).
    text = re.sub(r"\*(.+?)\*", r"<em>\1</em>", text, flags=re.DOTALL)

    # Restore code spans.
    def restore_code(m):
        idx = int(m.group(1))
        return "<code>%s</code>" % codes[idx]

    text = re.sub(r"\x00CODE(\d+)\x00", restore_code, text)

    return text


def split_table_row(line: str):
    line = line.strip()
    if line.startswith("|"):
        line = line[1:]
    if line.endswith("|"):
        line = line[:-1]
    # Split on unescaped pipes only.
    cells = re.split(r"(?<!\\)\|", line)
    return [c.strip().replace("\\|", "|") for c in cells]


def _is_other_block_start(line: str) -> bool:
    return (
        line.startswith("#")
        or line.startswith(">")
        or line.startswith("```")
        or line.lstrip().startswith("|")
    )


def parse_list(lines, i, base_indent):
    items = []
    ordered = None
    n = len(lines)
    while i < n:
        m = LIST_RE.match(lines[i])
        if not m or len(m.group(1)) != base_indent:
            break
        if ordered is None:
            ordered = m.group(2) is not None
        content_lines = [m.group(3)]
        i += 1
        nested_html = ""
        # Gather wrapped continuation lines and/or a nested sub-list that
        # belong to this item, stopping at a blank line, a sibling/dedented
        # list item, or another block type.
        while i < n:
            nxt = lines[i]
            if nxt.strip() == "" or _is_other_block_start(nxt):
                break
            m2 = LIST_RE.match(nxt)
            if m2:
                nxt_indent = len(m2.group(1))
                if nxt_indent > base_indent:
                    sub_html, i = parse_list(lines, i, nxt_indent)
                    nested_html += sub_html
                    continue
                break  # sibling item or a dedented list — not ours
            # Plain continuation line (wrapped prose, no list marker).
            content_lines.append(nxt.strip())
            i += 1
        raw = "\n".join(content_lines)
        item_html = inline(raw).replace("\n", "<br>\n") + nested_html
        items.append(item_html)
    tag = "ol" if ordered else "ul"
    html = "<%s>\n" % tag
    for it in items:
        html += "<li>%s</li>\n" % it
    html += "</%s>\n" % tag
    return html, i


def parse_body(lines):
    out = []
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        if line.strip() == "":
            i += 1
            continue

        m = re.match(r"^(#{1,4})\s+(.*)$", line)
        if m:
            level = len(m.group(1))
            out.append("<h%d>%s</h%d>" % (level, inline(m.group(2)), level))
            i += 1
            continue

        if line.startswith("```"):
            i += 1
            code_lines = []
            while i < n and not lines[i].startswith("```"):
                code_lines.append(lines[i])
                i += 1
            i += 1  # skip closing fence
            code_text = escape_html("\n".join(code_lines))
            out.append("<pre><code>%s</code></pre>" % code_text)
            continue

        if line.strip().startswith("|") and i + 1 < n and TABLE_SEP_RE.match(lines[i + 1]):
            header_cells = split_table_row(line)
            i += 2  # skip header + separator
            body_rows = []
            while i < n and lines[i].strip().startswith("|"):
                body_rows.append(split_table_row(lines[i]))
                i += 1
            html = "<table>\n<thead>\n<tr>"
            for c in header_cells:
                html += "<th>%s</th>" % inline(c)
            html += "</tr>\n</thead>\n<tbody>\n"
            for row in body_rows:
                html += "<tr>"
                for c in row:
                    html += "<td>%s</td>" % inline(c)
                html += "</tr>\n"
            html += "</tbody>\n</table>"
            out.append(html)
            continue

        if line.startswith(">"):
            bq_lines = []
            while i < n and lines[i].startswith(">"):
                bq_lines.append(lines[i][1:].strip())
                i += 1
            raw = "\n".join(bq_lines)
            html_text = inline(raw).replace("\n", "<br>\n")
            is_warn = bool(re.match(r"^\*\*(Aviso|Warning)", bq_lines[0]))
            cls = ' class="warn"' if is_warn else ""
            out.append("<blockquote%s>\n<p>%s</p>\n</blockquote>" % (cls, html_text))
            continue

        m = LIST_RE.match(line)
        if m:
            html, i = parse_list(lines, i, len(m.group(1)))
            out.append(html)
            continue

        # Paragraph: gather consecutive non-blank lines that don't start a
        # different block. GitHub's GFM renderer (verified against
        # api.github.com/markdown) turns a single newline inside a
        # paragraph into a visible <br>, not a space — so lines the source
        # author wrote back-to-back without a blank line (either a
        # genuinely wrapped sentence, or several short one-per-line
        # statements like the artifact list in collector_how_works §4)
        # must stay as separate visual lines inside one <p>, not be
        # smashed into one run-on sentence.
        para_lines = [line.strip()]
        i += 1
        while i < n:
            nxt = lines[i]
            if (
                nxt.strip() == ""
                or nxt.startswith("#")
                or nxt.startswith(">")
                or nxt.startswith("```")
                or LIST_RE.match(nxt)
                or nxt.lstrip().startswith("|")
            ):
                break
            para_lines.append(nxt.strip())
            i += 1
        raw = "\n".join(para_lines)
        html_text = inline(raw).replace("\n", "<br>\n")
        out.append("<p>%s</p>" % html_text)

    return "\n\n".join(out)


def convert_body(md_path: str):
    with open(md_path, encoding="utf-8") as f:
        raw_lines = f.read().split("\n")
    # Drop trailing empty line from split, if any.
    if raw_lines and raw_lines[-1] == "":
        raw_lines = raw_lines[:-1]
    title_line = raw_lines[0]
    m = re.match(r"^#\s+(.*)$", title_line)
    h1 = inline(m.group(1)) if m else inline(title_line)
    body_html = parse_body(raw_lines[1:])
    return h1, body_html


# --- Page assembly (assemble.py) -------------------------------------------

PAGE = """<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<meta name="description" content="{description}">
<link rel="stylesheet" href="assets/style.css">
</head>
<body>
<div class="page">

<h1>{h1}</h1>
{lang_switch}
<nav class="crosslinks" aria-label="{nav_aria}">
{nav_links}
</nav>

{body}

<footer class="back-link"><a href="index.html">{back_label}</a></footer>

</div>
</body>
</html>
"""


def default_nav_aria(lang: str) -> str:
    return "Links cruzados entre documentos" if lang == "pt-BR" else "Cross-links between documents"


def default_back_label(lang: str) -> str:
    return "← Voltar ao índice" if lang == "pt-BR" else "← Back to index"


def parse_nav_arg(raw: str) -> str:
    href, _, label = raw.partition("=")
    if not label:
        raise argparse.ArgumentTypeError('--nav must be HREF=LABEL, got: %r' % raw)
    return '<a href="%s">%s</a>' % (href, label)


def main(argv=None):
    ap = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("md_path", help="source docs/*.md file")
    ap.add_argument("html_path", help="output docs/*.html file")
    ap.add_argument("--lang", required=True, choices=["pt-BR", "en-US"],
                     help="<html lang=...> and default nav-aria/back-label wording")
    ap.add_argument("--title", required=True, help="<title> text")
    ap.add_argument("--description", required=True, help='<meta name="description"> text')
    ap.add_argument("--lang-switch-href", default=None,
                     help="href of this doc's sibling-language .html (omit together with --lang-switch-label to skip the language-switch line)")
    ap.add_argument("--lang-switch-label", default=None,
                     help='link text, e.g. "Read this in English" / "Leia isso em Português"')
    ap.add_argument("--nav", action="append", default=[], type=parse_nav_arg, metavar="HREF=LABEL",
                     help="one crosslink nav entry; repeat in the order they should appear")
    ap.add_argument("--nav-aria", default=None, help="override the nav's aria-label (default depends on --lang)")
    ap.add_argument("--back-label", default=None, help="override the footer back-link text (default depends on --lang)")
    args = ap.parse_args(argv)

    if bool(args.lang_switch_href) != bool(args.lang_switch_label):
        ap.error("--lang-switch-href and --lang-switch-label must be given together")

    h1, body = convert_body(args.md_path)

    lang_switch = ""
    if args.lang_switch_href:
        lang_switch = '\n<p class="lang-switch"><a href="%s">%s</a></p>\n' % (
            args.lang_switch_href, args.lang_switch_label,
        )

    html = PAGE.format(
        lang=args.lang,
        title=args.title,
        description=args.description,
        h1=h1,
        lang_switch=lang_switch,
        nav_aria=args.nav_aria or default_nav_aria(args.lang),
        nav_links="\n".join(args.nav),
        body=body,
        back_label=args.back_label or default_back_label(args.lang),
    )

    with open(args.html_path, "w", encoding="utf-8") as f:
        f.write(html)
    print("wrote %s (%d bytes)" % (args.html_path, len(html)), file=sys.stderr)


if __name__ == "__main__":
    main()

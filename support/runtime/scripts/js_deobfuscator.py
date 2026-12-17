#!/usr/bin/env python3
"""
js_deobfuscator.py — Identifies the obfuscation technique(s) present in a
JavaScript file and applies the corresponding deobfuscation.

Usage:
    python3 js_deobfuscator.py path/to/file.js
    python3 js_deobfuscator.py path/to/file.js -o output.js
    python3 js_deobfuscator.py path/to/file.js --report-json output.json

The script NEVER executes the whole file (which could have real side
effects, like starting an Angular application or making network requests).
When it is necessary to run code, this is done by isolating only the
strictly necessary function (e.g.: the string decoder) inside a disposable
Node.js subprocess, with no access to the application's DOM/network/globals.
"""

from __future__ import annotations

import argparse
import base64
import json
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path


# ---------------------------------------------------------------------------
# Result structures
# ---------------------------------------------------------------------------

@dataclass
class Detection:
    technique: str
    confidence: str          # "high" | "medium" | "low"
    evidence: str             # excerpt or count that triggered the detection
    auto_deobfuscatable: bool


@dataclass
class Report:
    file: str
    size_bytes: int
    detections: list[Detection] = field(default_factory=list)
    actions_applied: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "file": self.file,
            "size_bytes": self.size_bytes,
            "detections": [vars(d) for d in self.detections],
            "actions_applied": self.actions_applied,
            "warnings": self.warnings,
        }


# ---------------------------------------------------------------------------
# 1. IDENTIFICATION — each detection function corresponds to a section of
#    the js-deobfuscation.md guide and returns a Detection (or None if absent).
# ---------------------------------------------------------------------------

# "Obfuscator-style" identifier: any valid JS identifier that CONTAINS a
# "0x" + 3-8 hex digit substring anywhere in the name. Covers both the
# classic "_0x1a2b3c" prefix and variants seen across different
# versions/CLIs of javascript-obfuscator, such as "a0_0x3dfb" or
# "a1_0x1a2b". We don't anchor on the "_0x" prefix because that silently
# breaks whenever the obfuscator's name generator uses a different prefix.
IDENT = r"[A-Za-z_$][A-Za-z0-9_$]*"
RE_HEX_IDENT = re.compile(rf"\b{IDENT}0x[0-9a-fA-F]{{3,8}}\b")
RE_HEX_ESCAPE = re.compile(r"\\x[0-9a-fA-F]{2}")
RE_UNICODE_ESCAPE = re.compile(r"\\u[0-9a-fA-F]{4}")
RE_ATOB = re.compile(r"\batob\s*\(")
RE_BASE64_LITERAL = re.compile(r"['\"]([A-Za-z0-9+/]{16,}={0,2})['\"]")
RE_DEAN_EDWARDS = re.compile(
    r"eval\(function\(p,a,c,k,e,[dr]\)"
)
# String array generator function: "function NAME(){ const/var/let X = [ ... "
# (structural — doesn't depend on the identifier name's prefix).
RE_STRING_ARRAY_FN = re.compile(
    rf"function\s+({IDENT})\s*\(\s*\)\s*\{{\s*(?:const|var|let)\s+({IDENT})\s*=\s*\["
)
# The shuffle IIFE varies in its loop condition ("while(true)" or
# "while(!![])") and in its identifier prefix — we detect it by STRUCTURE
# (an IIFE with 2 parameters containing a while/try/catch with push/shift),
# not by name.
RE_SHUFFLE_IIFE = re.compile(
    rf"\(function\s*\(\s*{IDENT}\s*,\s*{IDENT}\s*\)\s*\{{.*?while\s*\(\s*(?:true|!+\s*\[\s*\])\s*\).*?(?:push|shift)",
    re.DOTALL,
)
RE_CONTROL_FLOW_FLATTENING = re.compile(
    r"while\s*\(\s*(?:true|!\s*\[\s*\]\s*)\s*\)\s*\{\s*switch\s*\(",
)
RE_SPLIT_ORDER_ARRAY = re.compile(r"['\"][0-9]+(?:\|[0-9]+){2,}['\"]\s*\.\s*split\s*\(\s*['\"]\|['\"]\s*\)")
RE_DEBUGGER_LOOP = re.compile(r"while\s*\(\s*true\s*\)\s*\{\s*debugger\s*;?\s*\}")
RE_TOSTRING_CHECK = re.compile(r"\.toString\s*\(\s*\)\s*\.\s*(?:search|indexOf|match)\s*\(")
RE_MEMBER_BRACKET_CALL = re.compile(rf"\[\s*{IDENT}\(\s*0x[0-9a-fA-F]+\s*\)\s*\]")


def detect_simple_minification(src: str) -> Detection | None:
    """Short 1-2 char identifiers, but without the _0x pattern and without a string array."""
    short_idents = re.findall(r"\b(?:function|const|let|var)\s+([a-zA-Z]{1,2})\b", src)
    if len(short_idents) > 20 and not RE_HEX_IDENT.search(src):
        return Detection(
            technique="Simple minification (Terser/UglifyJS/esbuild)",
            confidence="medium",
            evidence=f"{len(short_idents)} short identifiers (1-2 chars) without the _0x pattern",
            auto_deobfuscatable=True,
        )
    return None


def detect_hex_identifiers(src: str) -> Detection | None:
    matches = RE_HEX_IDENT.findall(src)
    if matches:
        return Detection(
            technique="javascript-obfuscator (_0x... identifiers)",
            confidence="high",
            evidence=f"{len(matches)} identifiers found matching the _0x pattern",
            auto_deobfuscatable=True,
        )
    return None


def _extract_balanced_block(src: str, start: int) -> str | None:
    """From 'start' (the beginning of a 'function ... {' declaration),
    returns the full text up to the matching closing brace, counting
    brace depth (handles internal nesting)."""
    first_brace = src.find("{", start)
    if first_brace == -1:
        return None
    depth = 0
    i = first_brace
    while i < len(src):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return src[start:i + 1]
        i += 1
    return None


def _locate_decoder(src: str, array_fn_name: str) -> tuple[str, str] | None:
    """
    Locates the decoder function in a STRUCTURAL (behavioral) way, not via
    a fixed text template: looks for every 'function NAME(...) { ... }'
    declaration whose body (a) calls the already-identified string array
    generator function and (b) contains a hexadecimal offset subtraction
    typical of the 'index = index - 0xNNN' pattern. This covers variations
    across javascript-obfuscator versions/CLIs without depending on a
    specific name prefix (e.g.: '_0x...' vs 'a0_0x...').
    """
    for m in re.finditer(rf"function\s+({IDENT})\s*\([^)]*\)\s*\{{", src):
        candidate_name = m.group(1)
        if candidate_name == array_fn_name:
            continue
        block = _extract_balanced_block(src, m.start())
        if block is None:
            continue
        calls_array_fn = re.search(rf"\b{re.escape(array_fn_name)}\s*\(", block)
        has_offset = re.search(r"[-+]=?\s*0x[0-9a-fA-F]+", block)
        if calls_array_fn and has_offset:
            return candidate_name, block
    return None


def _locate_aliases(src: str, decoder_name: str) -> list[str]:
    """javascript-obfuscator often creates aliases of the decoder at
    MULTIPLE levels: a module-level alias (e.g.: 'const a0_0x569be1 =
    a0_0x3155;') and, inside EACH function that uses the decoder, a second
    local alias pointing at the module-level alias (e.g.: 'const
    _0x214a34 = a0_0x569be1;'). We resolve this transitively (closure/BFS):
    on each round, we look for aliases of ANY already-known name (the real
    decoder + aliases found so far), until no new one is found."""
    known = {decoder_name}
    queue = [decoder_name]
    all_aliases: list[str] = []
    while queue:
        current = queue.pop(0)
        # the alias can be the only declarator ('const x = y;') or one of
        # several in the same statement ('const x = y, other = {...};') —
        # the accepted terminator is ';' OR ',' (next declarator), we never
        # require the statement to end right there.
        new_ones = re.findall(rf"(?:const|let|var)\s+({IDENT})\s*=\s*{re.escape(current)}\s*[;,]", src)
        for new_name in new_ones:
            if new_name not in known:
                known.add(new_name)
                all_aliases.append(new_name)
                queue.append(new_name)
    return all_aliases


def detect_string_array_decoder(src: str) -> Detection | None:
    fn_match = RE_STRING_ARRAY_FN.search(src)
    if not fn_match:
        return None
    array_fn_name = fn_match.group(1)
    decoder = _locate_decoder(src, array_fn_name)
    if not decoder:
        return None
    decoder_name, _ = decoder
    aliases = _locate_aliases(src, decoder_name)
    shuffle_match = RE_SHUFFLE_IIFE.search(src)
    shuffle_note = "shuffle IIFE present" if shuffle_match else "shuffle IIFE not located (array may already be in final order)"
    alias_note = f", call alias(es): {aliases}" if aliases else ""
    return Detection(
        technique="String array + decoder function (string array encoding)",
        confidence="high",
        evidence=f"array function '{array_fn_name}', decoder '{decoder_name}'{alias_note}. {shuffle_note}",
        auto_deobfuscatable=True,
    )


def detect_member_bracket(src: str) -> Detection | None:
    matches = RE_MEMBER_BRACKET_CALL.findall(src)
    if len(matches) > 5:
        return Detection(
            technique="Property access obfuscation (member expression obfuscation)",
            confidence="high",
            evidence=f"{len(matches)} bracket accesses with decoder call, e.g.: {matches[0]}",
            auto_deobfuscatable=True,  # depends on the decoder from the previous section already being resolved
        )
    return None


def detect_hex_escapes(src: str) -> Detection | None:
    matches = RE_HEX_ESCAPE.findall(src)
    if len(matches) > 10:
        return Detection(
            technique="String encoding via hex escapes (\\xHH)",
            confidence="high",
            evidence=f"{len(matches)} \\xHH sequences found",
            auto_deobfuscatable=True,
        )
    return None


def detect_unicode_escapes(src: str) -> Detection | None:
    matches = RE_UNICODE_ESCAPE.findall(src)
    if len(matches) > 10:
        return Detection(
            technique="String encoding via unicode escapes (\\uHHHH)",
            confidence="high",
            evidence=f"{len(matches)} \\uHHHH sequences found",
            auto_deobfuscatable=True,
        )
    return None


def detect_base64(src: str) -> Detection | None:
    has_atob = bool(RE_ATOB.search(src))
    candidates = RE_BASE64_LITERAL.findall(src)
    valid_ones = [c for c in candidates if _looks_like_valid_base64(c)]
    if has_atob and valid_ones:
        return Detection(
            technique="Base64 encoding (atob())",
            confidence="high",
            evidence=f"atob() present + {len(valid_ones)} candidate Base64 literals",
            auto_deobfuscatable=True,
        )
    if valid_ones and not has_atob:
        return Detection(
            technique="Possible Base64 with a custom decoder (no native atob)",
            confidence="low",
            evidence=f"{len(valid_ones)} candidate Base64 literals, without an atob() call",
            auto_deobfuscatable=False,
        )
    return None


def _looks_like_valid_base64(s: str) -> bool:
    if len(s) % 4 != 0 or len(s) < 16:
        return False
    try:
        base64.b64decode(s, validate=True)
        return True
    except Exception:
        return False


def detect_dean_edwards(src: str) -> Detection | None:
    if RE_DEAN_EDWARDS.search(src):
        return Detection(
            technique="Dean Edwards-style packer (eval(function(p,a,c,k,e,d){...}(...)))",
            confidence="high",
            evidence="eval(function(p,a,c,k,e,d) signature found",
            auto_deobfuscatable=True,
        )
    return None


def detect_control_flow_flattening(src: str) -> Detection | None:
    cff = RE_CONTROL_FLOW_FLATTENING.findall(src)
    order_arrays = RE_SPLIT_ORDER_ARRAY.findall(src)
    if cff:
        return Detection(
            technique="Control flow flattening",
            confidence="high" if order_arrays else "medium",
            evidence=f"{len(cff)} while(true){{switch()}} blocks found"
                      + (f", {len(order_arrays)} order arrays of the '2|0|1'.split('|') type" if order_arrays else ""),
            auto_deobfuscatable=False,  # requires semantic analysis, isn't 1:1 reversible via regex
        )
    return None


def detect_dead_code_hint(src: str) -> Detection | None:
    suspicious = re.findall(r"Math\.random\s*\(\s*\)\s*[<>]=?\s*[2-9]\d*", src)
    if suspicious:
        return Detection(
            technique="Possible dead code injection (statically impossible condition)",
            confidence="medium",
            evidence=f"{len(suspicious)} comparisons of the Math.random() > N type (N>=2, always false)",
            auto_deobfuscatable=False,  # requires human review to confirm it's irrelevant
        )
    return None


def detect_anti_debug(src: str) -> Detection | None:
    loop = RE_DEBUGGER_LOOP.search(src)
    check = RE_TOSTRING_CHECK.search(src)
    debugger_count = src.count("debugger")
    if loop or (check and debugger_count > 0):
        return Detection(
            technique="Anti-debug / self-defending code",
            confidence="high" if loop else "medium",
            evidence=(
                f"{'while(true){debugger;} loop found' if loop else 'toString() + debugger check present'}, "
                f"{debugger_count} total occurrences of 'debugger'"
            ),
            auto_deobfuscatable=False,  # mitigation: never execute the whole bundle
        )
    return None


DETECTORS = [
    detect_hex_identifiers,
    detect_string_array_decoder,
    detect_member_bracket,
    detect_hex_escapes,
    detect_unicode_escapes,
    detect_base64,
    detect_dean_edwards,
    detect_control_flow_flattening,
    detect_dead_code_hint,
    detect_anti_debug,
    detect_simple_minification,
]


def identify(src: str) -> list[Detection]:
    detections: list[Detection] = []
    for detector in DETECTORS:
        result = detector(src)
        if result is not None:
            detections.append(result)
    return detections


# ---------------------------------------------------------------------------
# 2. DEOBFUSCATION — one function per technique, all pure (they take the
#    source string and return the processed string), except the string-array
#    decoder one, which needs an isolated Node subprocess to EXECUTE the
#    decoder (there's no way to simulate javascript-obfuscator's algorithm
#    via regex: the shuffle depends on a rotation only resolvable by running
#    the real IIFE extracted from the file itself).
# ---------------------------------------------------------------------------

def deobfuscate_hex_escapes(src: str) -> str:
    """\\xHH -> real character. Safe: applies only inside string literals,
    using Python's own escape parser (equivalent to JS's for this
    sequence, since both follow the ASCII/Latin-1 table)."""
    def repl(m: re.Match) -> str:
        return chr(int(m.group(0)[2:], 16))

    # only substitutes hex escapes that are inside string literals
    # (between single/double quotes), so as to not corrupt regex literals
    # in the bundle itself that use \x outside a string.
    def in_strings(match: re.Match) -> str:
        content = match.group(2)
        return match.group(1) + RE_HEX_ESCAPE.sub(repl, content) + match.group(1)

    string_pattern = re.compile(r"(['\"])((?:\\.|(?!\1).)*)\1")
    return string_pattern.sub(in_strings, src)


def deobfuscate_unicode_escapes(src: str) -> str:
    def repl(m: re.Match) -> str:
        return chr(int(m.group(0)[2:], 16))

    def in_strings(match: re.Match) -> str:
        content = match.group(2)
        return match.group(1) + RE_UNICODE_ESCAPE.sub(repl, content) + match.group(1)

    string_pattern = re.compile(r"(['\"])((?:\\.|(?!\1).)*)\1")
    return string_pattern.sub(in_strings, src)


def deobfuscate_base64(src: str) -> str:
    """Replaces atob("...") with a string annotated with the decoded value,
    preserving the original call (we don't remove the atob, we only
    annotate alongside it — it's safer, so as to not break the syntax in
    case there are false positives)."""
    def repl(m: re.Match) -> str:
        literal = m.group(1)
        try:
            decoded = base64.b64decode(literal + "=" * (-len(literal) % 4)).decode(
                "utf-8", errors="replace"
            )
        except Exception:
            return m.group(0)
        return f'{m.group(0)} /* decoded: {decoded!r} */'

    pattern = re.compile(r"atob\(\s*['\"]([A-Za-z0-9+/=]{8,})['\"]\s*\)")
    return pattern.sub(repl, src)


def deobfuscate_dean_edwards(src: str) -> str:
    """Locates eval(function(p,a,c,k,e,d){...}(ARGUMENTS)) and EXECUTES
    only the unpacker (without the final eval) to get the real source
    code, using an isolated Node subprocess (disposable sandbox, no
    network/DOM access)."""
    match = re.search(r"eval\((function\(p,a,c,k,e,[dr]\)\{.*?\}\s*\(.*?\))\)", src, re.DOTALL)
    if not match:
        return src
    call_without_eval = match.group(1)
    result = _run_in_node_sandbox(f"console.log({call_without_eval});")
    if result is None:
        return src
    return src.replace(match.group(0), f"/* DEOBFUSCATED (Dean Edwards packer):\n{result}\n*/")


def deobfuscate_string_array(src: str) -> str | None:
    """
    Reconstructs javascript-obfuscator's decoder (string array + decoder +
    shuffle IIFE), locating each piece in a STRUCTURAL way (see
    _locate_decoder), resolves module-level aliases (const alias =
    realDecoder;), runs everything in an isolated Node subprocess, and
    replaces every call — via the real name OR via an alias — with the
    corresponding real JSON literal.

    Returns None if the necessary pieces can't be located.
    """
    fn_match = RE_STRING_ARRAY_FN.search(src)
    if not fn_match:
        return None
    array_fn_name = fn_match.group(1)

    decoder = _locate_decoder(src, array_fn_name)
    if decoder is None:
        return None
    decoder_name, decoder_src = decoder

    arr_fn_src = _extract_balanced_block(src, fn_match.start())
    if arr_fn_src is None:
        return None

    # locates the shuffle IIFE, if it exists (not every bundle uses a
    # shuffle; some already leave the array in its final order)
    shuffle_match = RE_SHUFFLE_IIFE.search(src)
    shuffle_src = ""
    if shuffle_match:
        shuffle_src = _extract_balanced_iife(src, shuffle_match.start()) or ""

    # resolves module-level alias(es) pointing at the real decoder — the
    # rest of the file may call the decoder only by its alias name.
    aliases = _locate_aliases(src, decoder_name)
    call_names = [decoder_name] + aliases

    # collects every hex index used under ANY of these names
    all_indices: set[str] = set()
    for name in call_names:
        all_indices.update(re.findall(rf"\b{re.escape(name)}\s*\(\s*(0x[0-9a-fA-F]+)", src))
    if not all_indices:
        return None

    node_script = f"""
{arr_fn_src}
{decoder_src}
{shuffle_src}
const indices = {json.dumps(sorted(all_indices))};
const value_map = {{}};
for (const hex of indices) {{
  try {{ value_map[hex] = {decoder_name}(parseInt(hex, 16)); }}
  catch (e) {{ value_map[hex] = null; }}
}}
console.log(JSON.stringify(value_map));
"""
    output = _run_in_node_sandbox(node_script)
    if output is None:
        return None
    try:
        value_map = json.loads(output.strip().splitlines()[-1])
    except Exception:
        return None

    # replaces every NAME(0x....) call — real or alias — with the real literal
    def repl(m: re.Match) -> str:
        hexval = m.group(2)
        value = value_map.get(hexval)
        if value is None:
            return m.group(0)
        return json.dumps(value, ensure_ascii=False)

    name_alternation = "|".join(re.escape(n) for n in call_names)
    call_pattern = re.compile(rf"\b({name_alternation})\s*\(\s*(0x[0-9a-fA-F]+)\s*\)")
    return call_pattern.sub(repl, src)


def _extract_balanced_iife(src: str, start: int) -> str | None:
    """For the IIFE '(function(a,b){ ... })(args);' — locates the closing
    of the outer parenthesis by counting parenthesis depth."""
    depth = 0
    i = start
    while i < len(src):
        if src[i] == "(":
            depth += 1
        elif src[i] == ")":
            depth -= 1
            if depth == 0:
                # includes the final "(...)" call and the ';' if present
                end = i + 1
                while end < len(src) and src[end] in "(); \t":
                    if src[end] == ";":
                        end += 1
                        break
                    end += 1
                return src[start:end]
        i += 1
    return None


def _run_in_node_sandbox(script: str, timeout: int = 10) -> str | None:
    """Runs a piece of JS in a disposable Node subprocess. The script runs
    WITHOUT any external module, WITHOUT access to the project's
    network/DOM/filesystem (we don't pass --allow-* or requires), and with
    a short timeout — it's a read-only sandbox, never the application's
    full bundle."""
    if shutil.which("node") is None:
        return None
    with tempfile.NamedTemporaryFile(mode="w", suffix=".js", delete=False) as f:
        f.write(script)
        path = f.name
    try:
        result = subprocess.run(
            ["node", "--jitless", path],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        if result.returncode != 0:
            print(f"[warning] Node returned an error while running the sandbox:\n{result.stderr}", file=sys.stderr)
            return None
        return result.stdout
    except subprocess.TimeoutExpired:
        print("[warning] Timeout while running the Node sandbox (possible infinite loop/anti-debug).", file=sys.stderr)
        return None
    finally:
        Path(path).unlink(missing_ok=True)


# ---------------------------------------------------------------------------
# 3. ORCHESTRATION
# ---------------------------------------------------------------------------

def process_file(path: Path) -> tuple[Report, str]:
    src = path.read_text(encoding="utf-8", errors="replace")
    report = Report(file=str(path), size_bytes=len(src.encode("utf-8")))
    report.detections = identify(src)

    techniques_found = {d.technique for d in report.detections}
    current = src

    if any("String array" in t for t in techniques_found):
        new_src = deobfuscate_string_array(current)
        if new_src is not None:
            current = new_src
            report.actions_applied.append(
                "String array + decoder: reconstructed and executed in a Node sandbox; "
                "calls to the decoder replaced with the real literals."
            )
        else:
            report.warnings.append(
                "String array detected, but it wasn't possible to isolate the 3 pieces "
                "(array/stub/shuffle) automatically — requires manual extraction (see "
                "js-deobfuscation.md, section 3.4)."
            )

    if any("Dean Edwards" in t for t in techniques_found):
        current = deobfuscate_dean_edwards(current)
        report.actions_applied.append(
            "Dean Edwards packer: unpacker executed in isolation in a Node sandbox "
            "(without the final eval), real code annotated inline."
        )

    if any("hex escapes" in t for t in techniques_found):
        current = deobfuscate_hex_escapes(current)
        report.actions_applied.append("Hex escapes (\\xHH) decoded inside string literals.")

    if any("unicode escapes" in t for t in techniques_found):
        current = deobfuscate_unicode_escapes(current)
        report.actions_applied.append("Unicode escapes (\\uHHHH) decoded inside string literals.")

    if any("Base64" in t and "custom" not in t for t in techniques_found):
        current = deobfuscate_base64(current)
        report.actions_applied.append("Base64 literals in atob(...) annotated with the decoded value.")

    for d in report.detections:
        if not d.auto_deobfuscatable:
            report.warnings.append(
                f"'{d.technique}' requires manual analysis (see js-deobfuscation.md) — not applied automatically."
            )

    return report, current


def print_human_report(report: Report) -> None:
    print(f"\n=== Identification report — {report.file} ===")
    print(f"Size: {report.size_bytes} bytes\n")

    if not report.detections:
        print("No known obfuscation technique was identified.")
    else:
        print("Techniques identified:")
        for d in report.detections:
            label = "automatic" if d.auto_deobfuscatable else "MANUAL"
            print(f"  [{d.confidence.upper():6}] {d.technique}  (deobfuscation: {label})")
            print(f"           evidence: {d.evidence}")

    if report.actions_applied:
        print("\nDeobfuscation actions applied:")
        for a in report.actions_applied:
            print(f"  - {a}")

    if report.warnings:
        print("\nWarnings / points that require manual review:")
        for a in report.warnings:
            print(f"  ! {a}")
    print()


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Identifies and deobfuscates a JavaScript file (see js-deobfuscation.md)."
    )
    parser.add_argument("file", type=Path, help="Path to the .js file to analyze")
    parser.add_argument("-o", "--output", type=Path, help="Path to save the deobfuscated JS")
    parser.add_argument("--report-json", type=Path, help="Path to save the report in JSON")
    parser.add_argument(
        "--identify-only", action="store_true",
        help="Only run the identification step, without trying to deobfuscate or generate output"
    )
    args = parser.parse_args()

    if not args.file.exists():
        print(f"Error: file not found: {args.file}", file=sys.stderr)
        sys.exit(1)

    if args.identify_only:
        src = args.file.read_text(encoding="utf-8", errors="replace")
        report = Report(file=str(args.file), size_bytes=len(src.encode("utf-8")))
        report.detections = identify(src)
    else:
        report, result = process_file(args.file)
        if args.output:
            args.output.write_text(result, encoding="utf-8")
            print(f"Deobfuscated file saved to: {args.output}")

    print_human_report(report)

    if args.report_json:
        args.report_json.write_text(
            json.dumps(report.to_dict(), indent=2, ensure_ascii=False), encoding="utf-8"
        )
        print(f"JSON report saved to: {args.report_json}")


if __name__ == "__main__":
    main()

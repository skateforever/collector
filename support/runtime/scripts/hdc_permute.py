#!/usr/bin/env python3
"""hdc_permute.py — candidate generator for sources/hdc.sh (horizontal
domain correlation).

Builds brand-guided candidates across TLDs, in priority order (so the
--max cap never truncates the high-value candidates):
  1. brand + suffixes / prefixes, with every TLD
  2. extra name tokens (tenant / owner words) + suffixes, with every TLD
  3. typos of the brand (swap/omit/double), with every TLD
  4. typos of extra tokens (long ones only), with every TLD

Inputs are plain text files (one entry per line, '#' comments and blank
lines ignored). Prints candidates on stdout in priority order without
duplicates, capped at --max. Stdlib only.
"""
import argparse
import sys


def read_list(path):
    out = []
    if not path:
        return out
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip().lower()
                if not line or line.startswith("#"):
                    continue
                out.append(line)
    except OSError:
        pass
    return out


def typos(label):
    """Small deterministic typo set for a label (adjacent swap,
    single-char omission, doubled char)."""
    out = []
    seen = set()
    n = len(label)
    if n < 4:
        return out
    for i in range(n - 1):
        if label[i] != label[i + 1]:
            t = label[:i] + label[i + 1] + label[i] + label[i + 2:]
            if t not in seen:
                seen.add(t)
                out.append(t)
    for i in range(n):
        t = label[:i] + label[i + 1:]
        if t not in seen:
            seen.add(t)
            out.append(t)
    for i in range(n):
        t = label[:i] + label[i] + label[i:]
        if t not in seen:
            seen.add(t)
            out.append(t)
    return out


def base_combos(tok, suffixes, prefixes):
    """Exact combinations of one token: token, token+suf, pre+token, pre+token+suf."""
    out = []
    seen = set()

    def add(v):
        if v and v not in seen:
            seen.add(v)
            out.append(v)

    add(tok)
    for suf in suffixes:
        add(tok + suf)
    for pre in prefixes:
        add(pre + tok)
        for suf in suffixes:
            add(pre + tok + suf)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--domain", required=True)
    ap.add_argument("--names-file", default="")
    ap.add_argument("--suffixes-file", default="")
    ap.add_argument("--prefixes-file", default="")
    ap.add_argument("--tlds-file", default="")
    ap.add_argument("--typos", default="no")
    ap.add_argument("--max", type=int, default=1500)
    ap.add_argument("--brand-file", default="")
    ap.add_argument("--family-file", default="")
    ap.add_argument("--exact-file", default="")
    args = ap.parse_args()

    domain = args.domain.strip().lower().strip(".")
    brand = domain.split(".")[0] if domain else ""
    tokens = []
    for extra in read_list(args.names_file):
        tok = extra.strip().lower().strip(".")
        if tok and "." not in tok and tok != brand and tok not in tokens:
            tokens.append(tok)
    suffixes = read_list(args.suffixes_file)
    prefixes = read_list(args.prefixes_file)
    tlds = read_list(args.tlds_file) or ["com", "com.br"]
    want_typos = args.typos.lower() in ("yes", "1", "true")

    # Ordered base labels by priority tier (budgets keep every tier alive):
    #   T0 exact tokens (brand + family/product labels + short root + tenant)
    #   T1 brand root + suffix x TLDs (c6pay, c6seg, c6consignado, c6auto...)
    #   T2 brand typos x TLDs (6cbank, cbank...)
    #   T3 brand + suffix x TLDs (c6bankpay...)
    #   T4 prefixes + remaining combos (fill the rest)
    tiers = []
    seen_bases = set()

    def _add(base_list, b):
        if b and b not in seen_bases:
            seen_bases.add(b)
            base_list.append(b)

    family_tokens = []
    for t in read_list(args.family_file):
        t = t.strip().lower().strip(".")
        if t and "." not in t and t != brand and t not in family_tokens:
            family_tokens.append(t)
    all_tokens = []
    for t in [brand] + family_tokens + tokens:
        if t and t not in all_tokens:
            all_tokens.append(t)

    root_tok = brand
    for t in all_tokens:
        if t and t != brand and brand.startswith(t) and len(t) < len(root_tok):
            root_tok = t

    exact_bases = []
    for tok in all_tokens:
        _add(exact_bases, tok)
    tiers.append(exact_bases)

    root_suffix = []
    if root_tok:
        for suf in suffixes:
            _add(root_suffix, root_tok + suf)
    tiers.append(root_suffix)

    brand_typos = []
    if want_typos and brand:
        for b in typos(brand):
            _add(brand_typos, b)
    tiers.append(brand_typos)

    brand_suffix = []
    if brand:
        for suf in suffixes:
            _add(brand_suffix, brand + suf)
    tiers.append(brand_suffix)

    tail = []
    if brand:
        for pre in prefixes:
            _add(tail, pre + brand)
            for suf in suffixes:
                _add(tail, pre + brand + suf)
    if root_tok and root_tok != brand:
        for pre in prefixes:
            _add(tail, pre + root_tok)
    for tok in family_tokens:
        for suf in suffixes:
            _add(tail, tok + suf)
    for tok in tokens:
        if tok not in family_tokens:
            for suf in suffixes:
                _add(tail, tok + suf)
    if want_typos:
        for tok in tokens[:2]:
            if len(tok) >= 5:
                for b in typos(tok):
                    _add(tail, b)
    tiers.append(tail)

    # brand_variant labelling set: brand + family tokens (not tenant tokens)
    brand_labels = set()
    for tok in [brand] + family_tokens:
        if not tok:
            continue
        for b in base_combos(tok, suffixes, prefixes):
            brand_labels.add(b)
    if brand and want_typos:
        for b in typos(brand):
            brand_labels.add(b)

    chars_ok = set("abcdefghijklmnopqrstuvwxyz0123456789-")
    seen = set()

    def gen(bases):
        for b in bases:
            for t in tlds:
                cand = "%s.%s" % (b, t)
                if cand in seen:
                    continue
                label = cand.rsplit(".", 1)[0].split(".")[-1] if cand.count(".") >= 2 else cand.split(".")[0]
                if not label or any(ch not in chars_ok for ch in cand.replace(".", "")):
                    continue
                if label.startswith("-") or label.endswith("-"):
                    continue
                if cand == domain or cand.endswith("." + domain):
                    continue
                seen.add(cand)
                yield cand

    brand_out = []
    exact_out = []
    out = []
    # Allocate the remaining budget across tiers so typos/root-products are
    # never starved by the brand suffix x TLD explosion.
    tier_caps = [args.max, int(args.max * 0.50), int(args.max * 0.20), int(args.max * 0.20), args.max]
    for ti, (tier, cap) in enumerate(zip(tiers, tier_caps)):
        before = len(out)
        for cand in gen(tier):
            out.append(cand)
            if ti == 0:
                exact_out.append(cand)
            if cand.split(".")[0] in brand_labels:
                brand_out.append(cand)
            if len(out) >= args.max or (len(out) - before) >= cap:
                break
        if len(out) >= args.max:
            break
    if args.exact_file:
        with open(args.exact_file, "w", encoding="utf-8") as fh:
            fh.write("\n".join(exact_out) + ("\n" if exact_out else ""))
    if args.brand_file:
        with open(args.brand_file, "w", encoding="utf-8") as fh:
            fh.write("\n".join(brand_out) + ("\n" if brand_out else ""))
    sys.stdout.write("\n".join(out[:args.max]) + ("\n" if out else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""hdc_helper.py — parsing helpers for sources/hdc.sh (stdlib only).

Subcommands:
  viewdns-rows <html>          print domain candidates from a ViewDNS
                               reverse-whois result page (first table cell
                               of each <tr> that looks like a domain)
  html-tags <html>             print "ga:<id>", "gtm:<id>", "adsense:<id>",
                               "aw:<id>", "pixel:<id>", "verify:<k>=<v>"
                               lines found in an HTML document
  links <html>                 print unique hostnames referenced by links,
                               scripts, images, actions and URLs in the page
  rdap-extract <json>          print "owner<TAB>..", "email<TAB>..",
                               "cnpj<TAB>..", "ns<TAB>..", "registrar<TAB>..",
                               "created<TAB>..", "changed<TAB>.." lines from
                               an RDAP JSON document
  clusters <cands.tsv> <deep.tsv> <meta.tsv> <weights.tsv> <seed_meta.tsv>
                               compute cluster signals (brand_variant +
                               shared NS pair / registrar / registration
                               batch / MX tenant) and print domain<TAB>signal
                               <TAB>evidence lines for sources/hdc.sh
"""
import html
import json
import re
import sys

DOMAIN_RE = re.compile(r"^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$")


def viewdns_rows(path):
    s = open(path, "r", encoding="utf-8", errors="replace").read()
    for row in re.findall(r"<tr[^>]*>(.*?)</tr>", s, re.S | re.I):
        cells = re.findall(r"<td[^>]*>(.*?)</td>", row, re.S | re.I)
        if not cells:
            continue
        raw = re.sub(r"<[^>]+>", "", cells[0])
        d = re.sub(r"\s+", "", html.unescape(raw)).lower().strip(".")
        if DOMAIN_RE.match(d):
            print(d)


def _flat(text):
    return re.sub(r"\s+", " ", html.unescape(text)).strip()


def html_tags(path):
    s = open(path, "r", encoding="utf-8", errors="replace").read()
    ids = []
    for m in re.finditer(r"\b(UA-\d{4,}-\d+)\b", s):
        ids.append("ga:" + m.group(1))
    for m in re.finditer(r"\b(G-[A-Z0-9]{6,12})\b", s):
        ids.append("ga:" + m.group(1))
    for m in re.finditer(r"\b(GTM-[A-Z0-9]{4,10})\b", s):
        ids.append("gtm:" + m.group(1))
    for m in re.finditer(r"\b(pub-\d{10,20})\b", s):
        ids.append("adsense:" + m.group(1))
    for m in re.finditer(r"\b(AW-\d{6,12})\b", s):
        ids.append("aw:" + m.group(1))
    for m in re.finditer(r"\b(\d{15,16})\b", s):
        if m.start() >= 0:
            # Facebook Pixel ids are 15-16 digits; only kept when the page
            # also mentions fbq/facebook (avoids random numeric noise).
            if re.search(r"fbq\s*\(|connect\.facebook\.net", s):
                ids.append("pixel:" + m.group(1))
            break
    for name in ("google-site-verification", "msvalidate.01",
                 "facebook-domain-verification", "yandex-verification",
                 "atlassian-domain-verification"):
        pat = re.compile(
            r'<meta[^>]+name=["\']' + re.escape(name) + r'["\'][^>]+content=["\']([^"\']+)["\']',
            re.I,
        )
        for m in pat.finditer(s):
            ids.append("verify:%s=%s" % (name, m.group(1)))
    seen = set()
    for i in ids:
        # collapse repeated FB pixel numeric matches into one
        if i.startswith("pixel:") and i in seen:
            continue
        seen.add(i)
        print(i)


def _name_of(vlabel):
    if isinstance(vlabel, dict):
        vlabel = vlabel.get("value") or vlabel.get("label") or ""
    return _flat(str(vlabel or ""))


# RDAP entity roles whose vcard never describes the domain owner: registrar,
# abuse contact, reseller, billing. (gTLD RDAP puts "GoDaddy.com, LLC" as
# role=registrar with fn="GoDaddy.com, LLC"; treating it as an owner made
# every GoDaddy-registered candidate match the seed.)
SKIP_ROLES = {"registrar", "abuse", "reseller", "billing", "technical"}
# Redacted/privacy registrant placeholders that must never count as identity.
PRIVACY_RE = re.compile(
    r"redact|privacy|whoisguard|domains by proxy|proxy protection|"
    r"identity protect|withheld for privacy|data protected|not disclosed|"
    r"gdpr mask|contact privacy|namecheap|registro\.br|godaddy\.com|"
    r"perfect privacy|proxy service",
    re.I,
)


def rdap_extract(path):
    try:
        doc = json.load(open(path, "r", encoding="utf-8", errors="replace"))
    except Exception:
        return
    owners, emails, cnps, ns_list, events = set(), set(), set(), set(), set()
    registrars = set()

    def walk(node, skip=False):
        if isinstance(node, dict):
            roles = node.get("roles")
            rl = set()
            if isinstance(roles, list):
                rl = {str(r).lower() for r in roles}
                if "registrar" in rl:
                    vc = node.get("vcardArray")
                    if isinstance(vc, list) and len(vc) == 2 and isinstance(vc[1], list):
                        for item in vc[1]:
                            if isinstance(item, list) and len(item) >= 4 and item[0] in ("fn", "org"):
                                reg = _name_of(item[3])
                                if reg:
                                    registrars.add(reg)
                if rl & (SKIP_ROLES - {"technical"}) or (rl == {"technical"} and node.get("vcardArray") is None):
                    skip = True
            if node.get("handle") and not skip:
                h = str(node["handle"])
                digits = re.sub(r"\D", "", h)
                if len(digits) == 14:
                    cnps.add(digits)
            if "ldhName" in node and isinstance(node["ldhName"], str):
                ns_list.add(node["ldhName"].lower().rstrip("."))
            vc = node.get("vcardArray")
            if isinstance(vc, list) and len(vc) == 2 and isinstance(vc[1], list) and not skip:
                for item in vc[1]:
                    if not isinstance(item, list) or len(item) < 4:
                        continue
                    tag = item[0]
                    val = _name_of(item[3])
                    if tag in ("fn", "org") and val and not PRIVACY_RE.search(val):
                        owners.add(val)
                    elif tag == "email" and val and not PRIVACY_RE.search(val):
                        emails.add(val.lower())
            for k, v in node.items():
                if k == "entities" and skip:
                    continue
                walk(v, skip)
        elif isinstance(node, list):
            for v in node:
                walk(v, skip)

    walk(doc)
    for ev_item in (doc.get("events") or []):
        if isinstance(ev_item, dict) and ev_item.get("eventAction") and ev_item.get("eventDate"):
            events.add("%s=%s" % (str(ev_item["eventAction"]), str(ev_item["eventDate"])[:10]))
    for r in sorted(registrars):
        print("registrar\t" + r.replace("\t", " "))
    for o in sorted(owners):
        print("owner\t" + o.replace("\t", " "))
    for e in sorted(emails):
        print("email\t" + e)
    for c in sorted(cnps):
        print("cnpj\t" + c)
    for n in sorted(ns_list):
        print("ns\t" + n)
    ev = {}
    for e in sorted(events):
        k, _, v = e.partition("=")
        ev[k] = v
    if "registration" in ev:
        print("created\t" + ev["registration"])
    if "last changed" in ev:
        print("changed\t" + ev["last changed"])
    for e in sorted(events):
        print("event\t" + e)


def links(path):
    s = open(path, "r", encoding="utf-8", errors="replace").read()
    from urllib.parse import urlparse
    hosts = set()
    urls = set()
    for m in re.finditer(r"""(?:href|src|action|data-src|content)\s*=\s*["']([^"']+)["']""", s, re.I):
        urls.add(m.group(1))
    for m in re.finditer(r"""https?://[^\s"'<>\\)]+""", s, re.I):
        urls.add(m.group(0))
    for u in urls:
        try:
            h = urlparse(u if "://" in u else "//" + u.lstrip("/")).hostname or ""
        except Exception:
            continue
        h = h.lower().strip(".")
        if h and re.match(r"^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$", h) and not re.match(r"^\d+\.\d+\.\d+\.\d+$", h):
            hosts.add(h)
    for h in sorted(hosts):
        print(h)


GENERIC_NS_SUFFIXES = (
    "domaincontrol.com", "googledomains.com", "ultradns.net", "ultradns.com",
    "dnsmadeeasy.com", "nsone.net", "dnsimple.com",
    # domain marketplaces / parking nameservers (shared by unrelated domains)
    "afternic.com", "dan.com", "sedo.com", "sedoparking.com", "uniregistry.com",
    "hugedomains.com", "buydomains.com", "bodis.com", "parkingcrew.net",
    "above.com", "namefind.com", "domainmarket.com", "squadhelp.com",
    "brandbucket.com", "perfectdomain.com", "parklogic.com", "rookmedia.net",
)


def _generic_ns_pair(pair):
    if not pair:
        return True
    parts = [p for p in pair.split(",") if p]
    if not parts:
        return True
    for p in parts:
        if p.endswith(GENERIC_NS_SUFFIXES) or ".awsdns-" in p:
            return True
    return False


def _is_account_pair(pair):
    """Only account-bound nameserver pairs count as ownership clusters.
    Cloudflare assigns a per-account pair; shared hosting/marketplace NS
    (domaincontrol, afternic, spaceship, dns-parking, registrar-servers...)
    are shared by unrelated domains and must never cluster."""
    parts = [p for p in (pair or "").split(",") if p]
    if not parts:
        return False
    return all(p.endswith(".ns.cloudflare.com") for p in parts)


def _norm_registrar(v):
    return re.sub(r"\s+", " ", (v or "").strip().lower())


def _parse_date(v):
    from datetime import date
    try:
        return date.fromisoformat((v or "")[:10])
    except Exception:
        return None


def clusters(cands_path, deep_path, meta_path, weights_path, seed_meta_path):
    # weights: signal<TAB>weight
    weights = {}
    for line in open(weights_path, encoding="utf-8", errors="replace"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 2:
            try:
                weights[parts[0]] = int(parts[1])
            except ValueError:
                pass
    # seed meta: key<TAB>value (ns_pair, registrar, created, own, accept, create_days)
    seed = {}
    own = []
    for line in open(seed_meta_path, encoding="utf-8", errors="replace"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 2:
            continue
        k, v = parts[0], parts[1]
        if k == "own":
            own.append(v.lower().strip("."))
        else:
            seed[k] = v
    accept_score = int(seed.get("accept") or 80)
    create_days = int(seed.get("create_days") or 180)
    min_cluster = int(seed.get("min_cluster") or 2)

    def read_signals(path):
        out = {}
        try:
            fh = open(path, encoding="utf-8", errors="replace")
        except OSError:
            return out
        with fh:
            for line in fh:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 2 and parts[0] and parts[1]:
                    out.setdefault(parts[0], set()).add(parts[1])
        return out

    cand_sigs = read_signals(cands_path)
    deep_sigs = read_signals(deep_path)
    meta = {}
    try:
        mfh = open(meta_path, encoding="utf-8", errors="replace")
    except OSError:
        mfh = None
    if mfh:
        with mfh:
            for line in mfh:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 3:
                    meta.setdefault(parts[0], {})[parts[1]] = parts[2]

    domains = sorted(set(cand_sigs) | set(deep_sigs) | set(meta))
    prelim = {}
    for d in domains:
        sigs = set(cand_sigs.get(d, set())) | set(deep_sigs.get(d, set()))
        prelim[d] = sum(weights.get(s, 0) for s in sigs)
    accepted = {d for d in domains if prelim.get(d, 0) >= accept_score}

    known_pairs = set()
    sp = seed.get("ns_pair", "")
    if _is_account_pair(sp):
        known_pairs.add(sp)
    known_reg = set()
    sr = _norm_registrar(seed.get("registrar", ""))
    if sr:
        known_reg.add(sr)
    known_created = set()
    sc = _parse_date(seed.get("created", ""))
    if sc:
        known_created.add(sc)
    known_bases = set(own)
    for d in accepted:
        md = meta.get(d, {})
        p = md.get("meta_ns_pair", "")
        if _is_account_pair(p):
            known_pairs.add(p)
        r = _norm_registrar(md.get("meta_registrar", ""))
        if r:
            known_reg.add(r)
        cd = _parse_date(md.get("meta_created", ""))
        if cd:
            known_created.add(cd)
        known_bases.add(d.lower().strip("."))

    # creation-date batches among brand-variant candidates with the same registrar
    batch_counts = {}
    for d in domains:
        if "brand_variant" not in cand_sigs.get(d, set()):
            continue
        md = meta.get(d, {})
        created = (md.get("meta_created") or "")[:10]
        reg = _norm_registrar(md.get("meta_registrar", ""))
        if created and reg:
            batch_counts[(reg, created)] = batch_counts.get((reg, created), 0) + 1

    ns_groups = {}
    for d in domains:
        if d in accepted:
            continue
        if "brand_variant" not in cand_sigs.get(d, set()):
            continue
        p = meta.get(d, {}).get("meta_ns_pair", "")
        if _is_account_pair(p) and p not in known_pairs:
            ns_groups.setdefault(p, []).append(d)

    out = []
    for d in domains:
        if d in accepted:
            continue
        md = meta.get(d, {})
        brand = "brand_variant" in cand_sigs.get(d, set())
        added = set()
        p = md.get("meta_ns_pair", "")
        if _is_account_pair(p) and p in known_pairs:
            out.append((d, "ns_pair_own", "ns_pair=" + p))
            added.add("ns_pair_own")
        reg_raw = md.get("meta_registrar", "")
        reg = _norm_registrar(reg_raw)
        reg_shared = bool(reg and reg in known_reg)
        if not reg_shared and brand and p and p.endswith(("domaincontrol.com", ",domaincontrol.com")):
            # RDAP sometimes rate-limits / is unavailable; GoDaddy's DNS
            # nameservers (domaincontrol.com) + a known GoDaddy registrar
            # still tie the candidate to the same registrar.
            if any("godaddy" in r for r in known_reg):
                reg_shared = True
                reg_raw = "GoDaddy.com, LLC (via domaincontrol.com NS)"
                reg = "godaddy.com, llc"
        if reg_shared:
            out.append((d, "registrar_shared", "registrar=" + reg_raw))
        created = _parse_date(md.get("meta_created", ""))
        if brand and reg_shared and created:
            near = None
            for kc in sorted(known_created):
                diff = abs((created - kc).days)
                if diff <= create_days:
                    near = (kc.isoformat(), diff)
                    break
            batch = batch_counts.get((reg, created.isoformat()), 0)
            if near:
                out.append((d, "created_cluster", "created=%s;near=%s(%dd)" % (created.isoformat(), near[0], near[1])))
            elif batch >= 3:
                out.append((d, "created_cluster", "created=%s;batch=%d" % (created.isoformat(), batch)))
        if brand and md.get("meta_mx"):
            for host in [h for h in md["meta_mx"].split(",") if h]:
                for base in sorted(known_bases):
                    if base == d:
                        continue
                    dash = base.replace(".", "-")
                    if dash and dash in host:
                        out.append((d, "mx_tenant", "mx=%s;base=%s" % (host, base)))
                        break
        # shared NS pair cluster among brand variants (pair not linked to the seed)
        if brand and p and p in ns_groups and "ns_pair_own" not in added:
            members = ns_groups[p]
            if len(members) >= min_cluster:
                out.append((d, "ns_cluster", "ns_pair=%s;members=%d" % (p, len(members))))
    for d, sig, ev in out:
        print("%s\t%s\t%s" % (d, sig, ev))


def main():
    if len(sys.argv) < 3:
        sys.stderr.write("usage: hdc_helper.py <viewdns-rows|html-tags|rdap-extract|clusters> ...\n")
        return 2
    cmd, path = sys.argv[1], sys.argv[2]
    if cmd == "viewdns-rows":
        viewdns_rows(path)
    elif cmd == "html-tags":
        html_tags(path)
    elif cmd == "rdap-extract":
        rdap_extract(path)
    elif cmd == "links":
        links(path)
    elif cmd == "clusters":
        if len(sys.argv) < 7:
            sys.stderr.write("usage: hdc_helper.py clusters <cands> <deep> <meta> <weights> <seed_meta>\n")
            return 2
        clusters(path, sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6])
    else:
        sys.stderr.write("unknown subcommand: %s\n" % cmd)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())

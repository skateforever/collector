#!/usr/bin/env python3
"""
whois_bulk_asn.py — bulk IP-to-ASN lookup against whois.cymru.com, for
infra_data() (functions/infra.sh). Reads one IP per line from stdin,
prints one pipe-delimited AS record per line to stdout, same 7-field
shape (AS|IP|BGP Prefix|CC|Registry|Allocated|AS Name) infra_data()'s own
single-IP "-v" query already produced — downstream readers
(infra_cloud_provider_label() in functions/infra.sh,
_llm_infra_summary() in functions/llm_prompt.sh) don't need to change.

whois.cymru.com's single "-v IP1 IP2 ..." whois query does NOT batch —
extra IPs after the first just get echoed back into the reply's own
"Info" field instead of being queried (verified live). The documented
bulk protocol
(https://team-cymru.com/community-services/ip-asn-mapping/) is a
separate raw-socket text exchange instead: send "begin", "verbose", one
IP per line, then "end" over a plain TCP connection to port 43; the
server answers with one "Bulk mode; whois.cymru.com [...]" banner line
followed by one result line per IP. Cymru's own docs warn that
non-GNU `nc` "buffers against our server and will not always return
full output on larger lists" — rather than depend on which `nc` variant
happens to be on $PATH, this opens the socket directly with Python's
stdlib (python3 is already a required binary — functions/check_binaries.sh).

Usage:
    printf '1.1.1.1\n8.8.8.8\n' | python3 whois_bulk_asn.py
"""
import socket
import sys

HOST = "whois.cymru.com"
PORT = 43
TIMEOUT = 20


def main():
    ips = [line.strip() for line in sys.stdin if line.strip()]
    if not ips:
        return 0

    query = "begin\nverbose\n" + "\n".join(ips) + "\nend\n"

    sock = socket.create_connection((HOST, PORT), timeout=TIMEOUT)
    try:
        sock.sendall(query.encode())
        sock.shutdown(socket.SHUT_WR)
        chunks = []
        while True:
            data = sock.recv(65536)
            if not data:
                break
            chunks.append(data)
    finally:
        sock.close()

    lines = b"".join(chunks).decode(errors="replace").splitlines()
    if not lines:
        return 1

    # First line is the "Bulk mode; whois.cymru.com [...]" banner, not data.
    for line in lines[1:]:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())

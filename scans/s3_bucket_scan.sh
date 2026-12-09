#!/bin/bash
#############################################################
# S3 bucket enumeration + public-access check                #
#                                                             #
# This file is an essential part of collector's execution!    #
# And is responsible to get the functions:                    #
#                                                             #
#   * s3_bucket_scan                                          #
#                                                             #
# Input : ${domain} (base app name derived from it)           #
# Output: ${report_dir}/s3_buckets_found.txt                  #
#         Format (TAB-separated):                             #
#           bucket  status                                    #
#         status is public-read or exists-private; a 404      #
#         (bucket doesn't exist) is not recorded — it's the    #
#         normal, overwhelmingly common outcome.               #
#                                                             #
# Item 2.4. Real gap, no equivalent elsewhere in collector      #
# today. Deliberately kept to a small, fixed suffix list (see  #
# s3_bucket_suffixes, conf.d/functions.conf) — generating too   #
# many permutations costs time and can read as aggressive       #
# enumeration against AWS's own infrastructure, not just the    #
# target's.                                                     #
#############################################################

s3_bucket_scan(){
    local target="$1"
    local base="${target%%.*}"
    local suffix bucket status
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Probing S3 bucket name permutations for ${base}... "

    if [[ -z "${base}" ]]; then
        log_source_error "s3_bucket_scan" "could not derive a base name from target: ${target}"
        return 0
    fi

    : > "${report_dir}/s3_buckets_found.txt"
    for suffix in "${s3_bucket_suffixes[@]}"; do
        bucket="${base}${suffix}"
        echo "curl ${curl_options_fast[*]} -o /dev/null -w '%{http_code}' \"https://${bucket}.s3.amazonaws.com\"" >> "${log_execution_file}"
        status="$(curl "${curl_options_fast[@]}" -o /dev/null -w '%{http_code}' "https://${bucket}.s3.amazonaws.com" 2>>"${log_execution_file}")"
        case "${status}" in
            200) echo -e "${bucket}\tpublic-read" >> "${report_dir}/s3_buckets_found.txt" ;;
            403) echo -e "${bucket}\texists-private" >> "${report_dir}/s3_buckets_found.txt" ;;
            404) : ;;  # doesn't exist — the common case, not recorded
            000|"") log_source_error "s3_bucket_scan" "connection failed probing ${bucket}.s3.amazonaws.com" ;;
        esac
    done

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} S3 bucket scan done → ${report_dir}/s3_buckets_found.txt"
}

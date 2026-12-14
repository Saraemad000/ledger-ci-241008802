#!/usr/bin/env bash

set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$script_dir/.."

failures=0

check_structure() {
    local path
    for path in batches scripts tests/sample_batches; do
        if [[ -d $path ]]; then
            printf '[PASS] Required directory exists: %s/\n' "$path"
        else
            printf '[FAIL] Required directory is missing: %s/\n' "$path"
            failures=$((failures + 1))
        fi
    done

    if [[ -f tests/expected_output.txt ]]; then
        printf '[PASS] Expected output file exists: tests/expected_output.txt\n'
    else
        printf '[FAIL] Expected output file is missing: tests/expected_output.txt\n'
        failures=$((failures + 1))
    fi
}

check_scripts() {
    local script_file
    local first_line
    shopt -s nullglob
    local script_files=(scripts/*.sh)

    if [[ ${#script_files[@]} -eq 0 ]]; then
        printf '[FAIL] No shell scripts found in scripts/\n'
        failures=$((failures + 1))
        return
    fi

    for script_file in "${script_files[@]}"; do
        IFS= read -r first_line < "$script_file" || first_line=
        if [[ $first_line == '#!/usr/bin/env bash' || $first_line == '#!/bin/bash' ]]; then
            printf '[PASS] Valid Bash shebang: %s\n' "$script_file"
        else
            printf '[FAIL] Invalid Bash shebang: %s\n' "$script_file"
            failures=$((failures + 1))
        fi

        if [[ -x $script_file ]]; then
            printf '[PASS] Script is executable: %s\n' "$script_file"
        else
            printf '[FAIL] Script is not executable: %s\n' "$script_file"
            failures=$((failures + 1))
        fi

        if bash -n "$script_file"; then
            printf '[PASS] Bash syntax is valid: %s\n' "$script_file"
        else
            printf '[FAIL] Bash syntax check failed: %s\n' "$script_file"
            failures=$((failures + 1))
        fi
    done
}

check_secrets() {
    local grep_status
    local scan_paths=()
    [[ -d batches ]] && scan_paths+=(batches)
    [[ -d scripts ]] && scan_paths+=(scripts)

    if [[ ${#scan_paths[@]} -eq 0 ]]; then
        printf '[FAIL] Secret scan could not run; batches/ and scripts/ are missing\n'
        failures=$((failures + 1))
        return
    fi

    if grep -R -n -l -E --exclude=check_ledger.sh 'CARD_NUMBER=|CVV=|SECRET_KEY=' "${scan_paths[@]}"; then
        printf '[FAIL] Prohibited credential-like assignment found\n'
        failures=$((failures + 1))
    else
        grep_status=$?
        if [[ $grep_status -eq 1 ]]; then
            printf '[PASS] Secret scan found no prohibited assignments\n'
        else
            printf '[FAIL] Secret scan encountered an error\n'
            failures=$((failures + 1))
        fi
    fi
}

check_batches() {
    local csv_file
    local line
    local line_number
    local file_rows
    local row_invalid
    local file_invalid
    local tx_id
    local category
    local status
    local amount
    local commas
    local csv_files=()
    shopt -s nullglob

    for csv_file in batches/*.csv; do
        if [[ -f $csv_file ]]; then
            csv_files+=("$csv_file")
        fi
    done

    if [[ ${#csv_files[@]} -eq 0 ]]; then
        printf '[FAIL] No CSV files found in batches/\n'
        failures=$((failures + 1))
        return
    fi

    for csv_file in "${csv_files[@]}"; do
        if [[ ! -s $csv_file ]]; then
            printf '[FAIL] CSV file is missing or empty: %s\n' "$csv_file"
            failures=$((failures + 1))
            continue
        fi

        line_number=0
        file_rows=0
        file_invalid=0
        while IFS= read -r line || [[ -n $line ]]; do
            line_number=$((line_number + 1))
            file_rows=$((file_rows + 1))
            line=${line%$'\r'}
            row_invalid=0
            commas=${line//[^,]/}
            if [[ ${#commas} -ne 3 ]]; then
                printf '[FAIL] %s:%s: expected exactly four columns\n' "$csv_file" "$line_number"
                row_invalid=1
            else
                IFS=, read -r tx_id category status amount <<< "$line"
                if [[ -z $tx_id ]]; then
                    printf '[FAIL] %s:%s: TX_ID must not be empty\n' "$csv_file" "$line_number"
                    row_invalid=1
                fi
                if [[ -z $category ]]; then
                    printf '[FAIL] %s:%s: CATEGORY must not be empty\n' "$csv_file" "$line_number"
                    row_invalid=1
                fi
                if [[ ! $status =~ ^(APPROVED|DECLINED|FLAGGED)$ ]]; then
                    printf '[FAIL] %s:%s: invalid STATUS: %s\n' "$csv_file" "$line_number" "$status"
                    row_invalid=1
                fi
                if [[ ! $amount =~ ^[0-9]+$ ]] || [[ $amount =~ ^0+$ ]]; then
                    printf '[FAIL] %s:%s: AMOUNT must contain digits only and be a positive integer\n' "$csv_file" "$line_number"
                    row_invalid=1
                fi
            fi

            if [[ $row_invalid -eq 1 ]]; then
                failures=$((failures + 1))
                file_invalid=1
            fi
        done < "$csv_file"

        if [[ $file_rows -eq 0 ]]; then
            printf '[FAIL] CSV file contains no rows: %s\n' "$csv_file"
            failures=$((failures + 1))
        elif [[ $file_invalid -eq 0 ]]; then
            printf '[PASS] CSV schema is valid: %s (%s rows)\n' "$csv_file" "$file_rows"
        fi
    done
}

check_functional_test() {
    if diff -u <(./scripts/generate_ledger.sh tests/sample_batches) tests/expected_output.txt; then
        printf '[PASS] Sample report matches tests/expected_output.txt\n'
    else
        printf '[FAIL] Sample report differs from tests/expected_output.txt\n'
        failures=$((failures + 1))
    fi
}

check_structure
check_scripts
check_secrets
check_batches
check_functional_test

if [[ $failures -eq 0 ]]; then
    printf 'RESULT: ALL CHECKS PASSED!\n'
    exit 0
fi

printf 'RESULT: %s CHECK(S) FAILED!\n' "$failures" >&2
exit 1

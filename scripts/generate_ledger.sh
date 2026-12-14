#!/usr/bin/env bash
CARD_NUMBER=4111-2222-3333-4444

set -euo pipefail
export LC_ALL=C

maintainer_id=241008802
high_value_limit=600
target_dir=${1:-batches}

report_error() {
    printf 'Error: %s\n' "$*" >&2
}

normalize_decimal() {
    local value=$1
    while [[ ${#value} -gt 1 && ${value:0:1} == 0 ]]; do
        value=${value:1}
    done
    printf '%s' "$value"
}

decimal_add() {
    local left=$1
    local right=$2
    local carry=0
    local left_digit
    local right_digit
    local digit_sum
    local result=

    while [[ -n $left || -n $right || $carry -gt 0 ]]; do
        left_digit=0
        right_digit=0
        if [[ -n $left ]]; then
            left_digit=${left: -1}
            left=${left%?}
        fi
        if [[ -n $right ]]; then
            right_digit=${right: -1}
            right=${right%?}
        fi
        digit_sum=$((left_digit + right_digit + carry))
        result="$((digit_sum % 10))$result"
        carry=$((digit_sum / 10))
    done

    printf '%s' "$result"
}

decimal_exceeds_limit() {
    local value=$1
    if [[ ${#value} -gt ${#high_value_limit} ]]; then
        return 0
    fi
    if [[ ${#value} -lt ${#high_value_limit} ]]; then
        return 1
    fi
    [[ $value > $high_value_limit ]]
}

if [[ ! -d $target_dir ]]; then
    report_error "target directory does not exist: $target_dir"
    exit 1
fi

shopt -s nullglob
csv_files=()
for csv_file in "$target_dir"/*.csv; do
    if [[ -f $csv_file ]]; then
        csv_files+=("$csv_file")
    fi
done

if [[ ${#csv_files[@]} -eq 0 ]]; then
    report_error "target directory contains no CSV files: $target_dir"
    exit 1
fi

total_transactions=0
approved_volume=0
flagged_or_declined=0
high_value_transactions=0
category_names=()
category_transactions=()
category_approved_volumes=()
category_issues=()

for csv_file in "${csv_files[@]}"; do
    if [[ ! -s $csv_file ]]; then
        report_error "CSV file is empty: $csv_file"
        exit 1
    fi

    line_number=0
    file_rows=0
    while IFS= read -r line || [[ -n $line ]]; do
        line_number=$((line_number + 1))
        line=${line%$'\r'}
        commas=${line//[^,]/}
        if [[ ${#commas} -ne 3 ]]; then
            report_error "$csv_file:$line_number: expected exactly four columns"
            exit 1
        fi

        IFS=, read -r tx_id category status amount <<< "$line"
        if [[ -z $tx_id || -z $category ]]; then
            report_error "$csv_file:$line_number: TX_ID and CATEGORY must not be empty"
            exit 1
        fi
        if [[ ! $status =~ ^(APPROVED|DECLINED|FLAGGED)$ ]]; then
            report_error "$csv_file:$line_number: invalid STATUS: $status"
            exit 1
        fi
        if [[ ! $amount =~ ^[0-9]+$ ]] || [[ $amount =~ ^0+$ ]]; then
            report_error "$csv_file:$line_number: AMOUNT must be a positive integer"
            exit 1
        fi

        amount=$(normalize_decimal "$amount")
        total_transactions=$((total_transactions + 1))
        file_rows=$((file_rows + 1))

        category_index=-1
        for index in "${!category_names[@]}"; do
            if [[ ${category_names[$index]} == "$category" ]]; then
                category_index=$index
                break
            fi
        done
        if [[ $category_index -eq -1 ]]; then
            category_index=${#category_names[@]}
            category_names+=("$category")
            category_transactions+=(0)
            category_approved_volumes+=(0)
            category_issues+=(0)
        fi
        category_transactions[$category_index]=$((category_transactions[$category_index] + 1))

        if [[ $status == APPROVED ]]; then
            approved_volume=$(decimal_add "$approved_volume" "$amount")
            category_approved_volumes[$category_index]=$(decimal_add "${category_approved_volumes[$category_index]}" "$amount")
        else
            flagged_or_declined=$((flagged_or_declined + 1))
            category_issues[$category_index]=$((category_issues[$category_index] + 1))
        fi

        if decimal_exceeds_limit "$amount"; then
            high_value_transactions=$((high_value_transactions + 1))
        fi
    done < "$csv_file"

    if [[ $file_rows -eq 0 ]]; then
        report_error "CSV file contains no transactions: $csv_file"
        exit 1
    fi
done

printf '# Payment Ledger Audit Report\n'
printf -- '-Maintainer ID: %s\n' "$maintainer_id"
printf -- '-Total Transactions: %s\n' "$total_transactions"
printf -- '-Approved Volume: $%s\n' "$approved_volume"
printf -- '-Flagged or Declined: %s\n' "$flagged_or_declined"
printf -- '-High-Value Transactions (>%s): %s\n' "$high_value_limit" "$high_value_transactions"
printf '\n## Breakdown by Category\n'

sorted_category_names=()
while IFS= read -r category; do
    sorted_category_names+=("$category")
done < <(printf '%s\n' "${category_names[@]}" | sort)

for category in "${sorted_category_names[@]}"; do
    for index in "${!category_names[@]}"; do
        if [[ ${category_names[$index]} == "$category" ]]; then
            category_index=$index
            break
        fi
    done
    if [[ ${category_issues[$category_index]} -gt 0 ]]; then
        review_status=REVIEW
    else
        review_status=CLEAR
    fi
    printf -- '-%s: %s transactions ($%s approved, %s issues) [%s]\n' \
        "$category" \
        "${category_transactions[$category_index]}" \
        "${category_approved_volumes[$category_index]}" \
        "${category_issues[$category_index]}" \
        "$review_status"
done

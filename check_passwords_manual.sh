#!/bin/bash

# Manual SSH Password Checker with Batch Tracking
# For interactive SSH-only sites
#
# Usage: bash check_passwords_manual.sh [host] [port]
#
# How to use:
# 1. Create passwords.txt (format: username password, one per line)
# 2. Run: bash check_passwords_manual.sh 127.0.0.1 22
# 3. Follow the prompts - check each credential manually
# 4. Press Enter to continue to the next batch
# 5. Results saved to password_check_results.txt

HOST="${1:-127.0.0.1}"
PORT="${2:-22}"  # Default SSH port
BATCH_SIZE=5
WAIT_MINUTES=15

# Results file
RESULTS_FILE="password_check_results.txt"

echo "=========================================="
echo "Manual SSH Password Checker"
echo "Host: $HOST"
echo "Port: $PORT"
echo "Batch Size: $BATCH_SIZE"
echo "Wait Between Batches: $WAIT_MINUTES minutes"
echo "=========================================="
echo ""

# Check passwords.txt exists
if [ ! -f "passwords.txt" ]; then
    echo "Error: passwords.txt not found!"
    echo ""
    echo "Please create passwords.txt with format:"
    echo "  username password"
    echo "  (one per line, space separated, no comments)"
    echo ""
    exit 1
fi

# Parse credentials
declare -a USER_NAMES
declare -a PASSWD
i=0
while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    [[ "$line" == \#* ]] && continue
    username=$(echo "$line" | awk '{print $1}')
    password=$(echo "$line" | cut -d' ' -f2- | tr -d '\r\n')
    if [ -n "$username" ] && [ -n "$password" ]; then
        USER_NAMES[$i]="$username"
        PASSWD[$i]="$password"
        ((i++))
    fi
done < passwords.txt

TOTAL=${#USER_NAMES[@]}

if [ $TOTAL -eq 0 ]; then
    echo "Error: No valid credentials found in passwords.txt"
    exit 1
fi

echo "Found $TOTAL credential(s) to check"
echo ""

# Results arrays
declare -a RESULTS_STATUS
declare -a RESULTS_OUTPUT
for ((i=0; i<TOTAL; i++)); do
    RESULTS_STATUS[$i]="PENDING"
    RESULTS_OUTPUT[$i]=""
done

echo "=========================================="
echo "Instructions:"
echo "=========================================="
echo ""
echo "For each credential, the script will prompt you:"
echo ""
echo "  Testing: username / password"
echo ""
echo "Please run the test and type:"
echo "  'FOUND' if the credential works"
echo "  'NOT FOUND' if it doesn't work"
echo ""
echo "The script will wait $WAIT_MINUTES minutes between batches."
echo ""
echo "=========================================="
echo ""

batch_num=0
checked_count=0
found_count=0
unknown_count=0
error_count=0

while [ $checked_count -lt $TOTAL ]; do
    batch_start=$checked_count
    batch_end=$((batch_start + BATCH_SIZE))
    if [ $batch_end -gt $TOTAL ]; then
        batch_end=$TOTAL
    fi
    
    echo ""
    echo "=========================================="
    echo "Batch $((batch_num + 1)): $((batch_start + 1)) - $batch_end"
    echo "=========================================="
    echo ""
    
    success_count=0
    for ((j=batch_start; j<batch_end; j++)); do
        username="${USER_NAMES[$j]}"
        password="${PASSWD[$j]}"
        idx=$j
        
        if [ "${RESULTS_STATUS[$idx]}" != "PENDING" ]; then
            echo "  $username: ${RESULTS_STATUS[$idx]} (skipped)"
            continue
        fi
        
        echo "  $((j + 1)). Testing: $username / $password"
        echo ""
        
        # Show the test command for this credential with the specified port
        echo "  Run this test:"
        echo "    ssh -p $PORT $username@$HOST echo 'TEST'"
        echo ""
        echo "  Result: [type FOUND or NOT FOUND]"
        
        # Prompt user
        read -p "Enter result: " test_result
        
        # Validate input
        case "$test_result" in
            FOUND|found|Yes|yes|YES)
                RESULTS_STATUS[$idx]="FOUND"
                RESULTS_OUTPUT[$idx]="Test successful"
                ((success_count++))
                ((found_count++))
                echo "  ✓ Result: ${RESULTS_STATUS[$idx]}"
                ;;
            NOTFOUND|notfound|No|no|NO|NEVER)
                RESULTS_STATUS[$idx]="NOT FOUND"
                RESULTS_OUTPUT[$idx]="Test failed or timed out"
                ((unknown_count++))
                echo "  ! Result: ${RESULTS_STATUS[$idx]}"
                ;;
            *)
                RESULTS_STATUS[$idx]="UNKNOWN"
                RESULTS_OUTPUT[$idx]="Invalid response"
                ((error_count++))
                echo "  ? Result: UNKNOWN (invalid response)"
                ;;
        esac
    done
    
    # Save batch results
    {
        echo "=========================================="
        echo "Batch $((batch_num + 1)) Results:"
        echo "=========================================="
        for ((j=batch_start; j<batch_end; j++)); do
            echo "  ${USER_NAMES[$j]:-${PASSWD[$j]}}: ${RESULTS_STATUS[$j]}"
        done
        echo "  Summary: $success_count found, $((batch_end - batch_start - success_count)) not found"
        echo ""
    } >> "$RESULTS_FILE"
    
    ((batch_num++))
    ((checked_count=batch_end))
    
    # Check if done
    if [ $checked_count -eq $TOTAL ]; then
        echo ""
        echo "=========================================="
        echo "All credentials checked!"
        echo "=========================================="
        break
    fi
    
    # Wait 15 minutes
    echo ""
    echo "=========================================="
    echo "Progress: $checked_count / $TOTAL checked"
    echo "Found: $found_count | Not Found: $unknown_count | Errors: $error_count"
    echo ""
    
    if [ $((unknown_count + error_count)) -gt $((checked_count * 4 / 5)) ]; then
        echo "⚠ Warning: Most tests failed. Continue or check credentials?"
    fi
    
    echo ""
    echo "Waiting $WAIT_MINUTES minutes before next batch..."
    
    # Wait for specified time
    start_wait=$(date +%s)
    while [ $(($(date +%s) - start_wait)) -lt $((WAIT_MINUTES * 60)) ]; do
        echo -n "."
        sleep 10
    done
    echo ""
    echo ""
done

# Final results
{
    echo ""
    echo "=========================================="
    echo "FINAL RESULTS"
    echo "=========================================="
    echo "Host: $HOST"
    echo "Port: $PORT"
    echo "Batch: $batch_num"
    echo "Timestamp: $(date)"
    echo ""
    echo "Summary:"
    echo "  Total: $TOTAL"
    echo "  Found: $found_count"
    echo "  Not Found: $unknown_count"
    echo "  Errors: $error_count"
    echo ""
    echo "=========================================="
    echo "Full Results:"
    echo "=========================================="
    for ((i=0; i<TOTAL; i++)); do
        printf "  %-25s: %s\n" "${USER_NAMES[$i]}" "${RESULTS_STATUS[$i]}"
    done
    echo ""
} >> "$RESULTS_FILE"

echo ""
echo "=========================================="
echo "COMPLETE"
echo "=========================================="
echo ""
echo "Summary:"
echo "  Total: $TOTAL"
echo "  Found: $found_count"
echo "  Not Found: $unknown_count"
echo "  Errors: $error_count"
echo ""
echo "Found credentials:"
echo ""
for ((i=0; i<TOTAL; i++)); do
    if [ "${RESULTS_STATUS[$i]}" = "FOUND" ]; then
        echo "  ✓ ${USER_NAMES[$i]}: ${PASSWD[$i]}"
    fi
done
echo ""

echo "=========================================="
echo "Results saved to: $RESULTS_FILE"
echo "=========================================="
echo ""
echo "Done!"
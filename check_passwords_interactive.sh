#!/bin/bash

# Interactive SSH Password Checker
# For sites that only support interactive SSH
# Checks credentials against $HOST:$PORT
# Process 5 at a time, wait 15 minutes between batches

HOST="${1:-127.0.0.1}"
PORT="${2:-22}"  # Default SSH port
BATCH_SIZE=5
WAIT_MINUTES=15

# Results tracking file
RESULTS_FILE="password_check_results.txt"
> "$RESULTS_FILE"

echo "=========================================="
echo "Interactive SSH Password Checker"
echo "Host: $HOST"
echo "Port: $PORT"
echo "Batch Size: $BATCH_SIZE"
echo "=========================================="
echo ""
echo "Instructions:"
echo "  1. First, create passwords.txt with format:"
echo "       username password"
echo "       (one per line, space separated)"
echo ""
echo "  2. Run this script:"
echo "       bash check_passwords_interactive.sh $HOST $PORT"
echo ""
echo "  3. The script will check each credential and prompt you"
echo "     to press Enter to continue to the next batch"
echo ""
echo "=========================================="
echo ""

# Check if passwords.txt exists
if [ ! -f "passwords.txt" ]; then
    echo "Error: passwords.txt not found!"
    echo ""
    echo "Please create passwords.txt first with format:"
    echo "  username password"
    echo ""
    exit 1
fi

# Parse credentials
declare -a USER_NAMES
declare -a PASSWD
i=0
while IFS= read -r line || [[ -n "$line" ]]; do
    # Skip empty lines
    [[ -z "$line" ]] && continue
    # Skip comment lines
    [[ "$line" == \#* ]] && continue
    # Parse "username password"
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
    echo ""
    echo "Please check your passwords.txt format:"
    echo "  - Each line should be: username password"
    echo "  - Fields separated by space"
    echo "  - No empty lines or comment lines (#)"
    exit 1
fi

echo "Found $TOTAL credential(s) to check"
echo ""

# Tracking arrays
declare -a RESULTS_STATUS
declare -a RESULTS_OUTPUT
for ((i=0; i<TOTAL; i++)); do
    RESULTS_STATUS[$i]="PENDING"
    RESULTS_OUTPUT[$i]=""
done

echo "Starting credential checks..."
echo ""

# Process in batches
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
    
    echo "=========================================="
    echo "Batch $((batch_num + 1)): $((batch_start + 1)) - $batch_end"
    echo "=========================================="
    echo ""
    
    success_count=0
    
    for ((j=batch_start; j<batch_end; j++)); do
        username="${USER_NAMES[$j]}"
        password="${PASSWD[$j]}"
        idx=$j
        
        echo "Test $((j + 1)): $username / $password"
        echo "----------------------------------------"
        
        # Skip if already tested
        if [ "${RESULTS_STATUS[$idx]}" != "PENDING" ]; then
            echo "  Already checked: ${RESULTS_STATUS[$idx]}"
            continue
        fi
        
        # Test the credential - show the exact command to run
        echo ""
        echo "To test this credential, run:"
        echo "  ssh -p $PORT $username@$HOST echo 'TEST'"
        echo ""
        
        # Create a temporary file to store result
        RESULT_FILE="/tmp/ssh_test_${TIMESTAMP}_${idx}.txt"
        
        # Run the test (user runs this manually)
        echo "Execute this command:"
        echo "  $HOST:$PORT $username:$password"
        echo ""
        echo "Press Ctrl+C to cancel if needed"
        echo ""
        
        # For now, we'll record that user needs to run this
        # In a real automated version, we'd use expect or sshpass here
        echo "Port: $PORT"
        echo ""
        echo "Type 'FOUND' when the test succeeds, or 'NOT FOUND' if it fails:"
        
        # Wait for user input and update results
        read test_result
        
        if [ "$test_result" = "FOUND" ] || [ "$test_result" = "found" ]; then
            RESULTS_STATUS[$idx]="FOUND"
            RESULTS_OUTPUT[$idx]="Port $PORT: Test successful"
            ((success_count++))
            ((found_count++))
            echo "  ✓ Result: ${RESULTS_STATUS[$idx]}"
        else
            RESULTS_STATUS[$idx]="NOT FOUND"
            RESULTS_OUTPUT[$idx]="Port $PORT: Test failed or timed out"
            ((unknown_count++))
            echo "  ! Result: ${RESULTS_STATUS[$idx]}"
        fi
        
        echo ""
    done
    
    # Save this batch
    {
        echo "Batch $((batch_num + 1)):"
        for ((j=batch_start; j<batch_end; j++)); do
            echo "  ${USER_NAMES[$j]}: ${RESULTS_STATUS[$j]}"
        done
        echo "  Status: $success_count found, $((batch_end - batch_start - success_count)) not found"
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
    
    # Not yet done - wait
    remaining=$((TOTAL - checked_count))
    
    echo ""
    echo "=========================================="
    echo "Progress: $checked_count / $TOTAL checked"
    echo "Found: $found_count | Not Found: $unknown_count | Errors: $error_count"
    echo ""
    
    if [ $((unknown_count + error_count)) -gt $((checked_count * 4 / 5)) ]; then
        echo "WARNING: Most tests failed. Continue or check credentials?"
    fi
    
    echo ""
    echo "Waiting $WAIT_MINUTES minutes before next batch..."
    
    # Wait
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
    echo "Timestamp: $TIMESTAMP"
    echo ""
    echo "Summary:"
    echo "  Total: $TOTAL"
    echo "  Found: $found_count"
    echo "  Not Found: $unknown_count"
    echo "  Errors: $error_count"
    echo ""
    echo "Detailed Results:"
    for ((i=0; i<TOTAL; i++)); do
        printf "  %-20s: %s\n" "${USER_NAMES[$i]}" "${RESULTS_STATUS[$i]}"
    done
    echo ""
} >> "$RESULTS_FILE"

echo ""
echo "=========================================="
echo "RESULTS SUMMARY"
echo "=========================================="
echo ""
echo "Total: $TOTAL"
echo "Found: $found_count"
echo "Not Found: $unknown_count"
echo ""
echo "=========================================="
echo "FOUND CREDENTIALS"
echo "=========================================="
echo ""
for ((i=0; i<TOTAL; i++)); do
    if [ "${RESULTS_STATUS[$i]}" = "FOUND" ]; then
        echo "  ✓ ${USER_NAMES[$i]}: ${PASSWD[$i]}"
    fi
done
echo ""
echo "=========================================="
echo ""
echo "Full results saved to: $RESULTS_FILE"
echo ""
echo "Done! Press Ctrl+C to exit if needed or continue manually."
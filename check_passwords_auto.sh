#!/bin/bash

set -e

# =============================================================================
# Auto SSH Password Checker with Command Execution (IPv6 Supported)
# =============================================================================
# Tries SSH credentials against a host, running a command.
# Tries 5 credentials at a time, waits 5 minutes between batches.
# Stops early when a credential works.
#
# Usage: bash check_passwords_auto.sh <host> <port> <command>
#
# Example:
#   bash check_passwords_auto.sh 127.0.0.1 22 "whoami"
#   bash check_passwords_auto.sh [::1] 22 "whoami"
#   bash check_passwords_auto.sh fe80::1 22 "whoami"
#   bash check_passwords_auto.sh fe80::1%eth0 22 "whoami"
# =============================================================================

HOST="${1:-}"
PORT="${2:-22}"
COMMAND="${3:-echo 'TEST'}"

BATCH_SIZE=5
WAIT_MINUTES=5
MAX_RETRIES_PER_CRED=3

# Results file
RESULTS_FILE="password_check_results.txt"
> "$RESULTS_FILE"

echo "=========================================="
echo "Auto SSH Password Checker (IPv6 Supported)"
echo "Host: $HOST"
echo "Port: $PORT"
echo "Command: $COMMAND"
echo "Batch Size: $BATCH_SIZE"
echo "Wait Between Batches: $WAIT_MINUTES minutes"
echo "=========================================="
echo ""

# Validate host
if [ -z "$HOST" ] || [ "$HOST" = "*" ]; then
    echo "Usage: bash check_passwords_auto.sh <host> <port> <command>"
    echo ""
    echo "Example:"
    echo "  bash check_passwords_auto.sh 127.0.0.1 22 \"whoami\""
    echo "  bash check_passwords_auto.sh [::1] 22 \"whoami\""
    echo ""
    exit 1
fi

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
    echo ""
    echo "Please check your passwords.txt format:"
    echo "  - Each line should be: username password"
    echo "  - Fields separated by space"
    echo ""
    exit 1
fi

echo "Found $TOTAL credential(s) to check"
echo "Running command: $COMMAND"
echo ""

# Results arrays
declare -a RESULTS_STATUS
declare -a RESULTS_OUTPUT
declare -a RESULTS_COMMAND
declare -a RESULTS_HOST
for ((i=0; i<TOTAL; i++)); do
    RESULTS_STATUS[$i]="PENDING"
    RESULTS_OUTPUT[$i]=""
    RESULTS_COMMAND[$i]=""
    RESULTS_HOST[$i]=""
done

# Helper function to run SSH test with expect
# Handles both IPv4 (192.168.1.1) and IPv6 ([::1], [2001:db8::1])
ssh_test() {
    local username="$1"
    local password="$2"
    local host="$3"
    local port="$4"
    local cmd="$5"
    local max_retries="${6:-3}"
    local timeout="${7:-10}"
    
    # Format host for SSH:
    # - IPv4: 192.168.1.1 (no brackets)
    # - IPv6: [::1] or [2001:db8::1] (always in brackets)
    local ssh_host="$host"
    if echo "$ssh_host" | grep -q ':'; then
        # IPv6 detected, wrap in brackets
        ssh_host="[$ssh_host]"
    fi
    
    local attempt=0
    local success=false
    
    while [ $attempt -lt $max_retries ]; do
        # Create expect script
        local expect_script=$(mktemp /tmp/ssh_expect_XXXXXX)
        
        cat > "$expect_script" << EOF
set timeout $timeout
spawn ssh -o Port=$port -o StrictHostKeyChecking=no $ssh_host bash -c "echo 'SSH_TEST'; $cmd; echo 'DONE'"
    
    expect {
        -re ".*password.*" {
            send "$password\r"
            exp_continue
        }
        -re ".*correct.*" {
            send "password\r"
        }
        -re ".*\(authorized\).*" {
            # Success - got output
            expect eof
            exit 0
        }
        -re ".*Permission denied.*" {
            # Failed
            puts "FAILED: Permission denied"
            exit 1
        }
        -re ".*No such user.*" {
            # User doesn't exist
            puts "FAILED: No such user"
            exit 1
        }
        -re ".*Connection refused.*" {
            puts "FAILED: Connection refused"
            exit 1
        }
        -re ".*Connection timed out.*" {
            puts "FAILED: Connection timed out"
            exit 1
        }
        timeout {
            puts "FAILED: Connection timeout"
            exit 1
        }
    }
    
    # Check output for success indicators
    if {[ string first "SSH_TEST" [string trim [gets stdin]] ] >= 0 }; then
        puts "SUCCESS"
    else
        puts "FAILED: Could not verify session"
    }
EOF

        # Run the expect script
        if expect "$expect_script" 2>/dev/null; then
            success=true
            break
        fi
        ((attempt++))
    done
    
    rm -f "$expect_script"
    
    if [ "$success" = true ]; then
        local output
        output=$(expect "$expect_script" 2>/dev/null)
        echo "$output"
        return 0
    else
        echo "FAILED"
        return 1
    fi
}

# Fallback sshpass version if expect isn't available
# Handles both IPv4 and IPv6
ssh_test_fallback() {
    local username="$1"
    local password="$2"
    local host="$3"
    local port="$4"
    local cmd="$5"
    
    # Format host for SSH
    local ssh_host="$host"
    if echo "$ssh_host" | grep -q ':'; then
        ssh_host="[$ssh_host]"
    fi
    
    timeout 10 sshpass -p "$password" ssh -o Port=$port -o StrictHostKeyChecking=no $ssh_host bash -c "echo 'SSH_TEST'; $cmd; echo 'DONE'" 2>/dev/null
    
    if [ "${PIPESTATUS[0]}" -eq 0 ]; then
        echo "SUCCESS: $?"
    else
        echo "FAILED: ${PIPESTATUS[0]}"
    fi
}

# Helper to check if expect is available
EXPECT_AVAILABLE=$(which expect 2>/dev/null | head -1)

if [ -n "$EXPECT_AVAILABLE" ]; then
    RUN_SSH_TEST="ssh_test"
else
    RUN_SSH_TEST="ssh_test_fallback"
fi

echo "Using: $RUN_SSH_TEST"
echo ""

# Process in batches
batch_num=0
checked_count=0
found_count=0
unknown_count=0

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
    all_failed=false
    
    for ((j=batch_start; j<batch_end; j++)); do
        username="${USER_NAMES[$j]}"
        password="${PASSWD[$j]}"
        idx=$j
        
        if [ "${RESULTS_STATUS[$idx]}" != "PENDING" ]; then
            echo "  $username: ${RESULTS_STATUS[$idx]} (skipped, already checked)"
            continue
        fi
        
        echo "  $((j + 1)). Testing: $username / $password"
        
        # Run the test
        test_output=$($RUN_SSH_TEST "$username" "$password" "$HOST" "$PORT" "$COMMAND")
        
        if [[ "$test_output" == *"SUCCESS"* ]]; then
            RESULTS_STATUS[$idx]="FOUND"
            RESULTS_OUTPUT[$idx]="$test_output"
            RESULTS_COMMAND[$idx]="$COMMAND"
            # Show the formatted host in results (with brackets for IPv6)
            RESULTS_HOST[$idx]="${HOST}${PORT:+:$PORT}"
            ((success_count++))
            ((found_count++))
            echo "    ✓ Result: SUCCESS"
            echo "    Output: $(echo "$test_output" | head -3)"
            
            # Stop early if this batch found a credential
            ((checked_count=batch_end))
        else
            RESULTS_STATUS[$idx]="NOT FOUND"
            RESULTS_OUTPUT[$idx]="$test_output"
            ((unknown_count++))
            echo "    ! Result: FAILED (${test_output:0:50}...)"
        fi
    done
    
    # Save batch results
    {
        echo ""
        echo "Batch $((batch_num + 1)) Results:"
        echo "  Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "  Host: ${HOST}${PORT:+:$PORT}"
        echo "  Command: $COMMAND"
        echo ""
        for ((j=batch_start; j<batch_end; j++)); do
            if [ "${RESULTS_STATUS[$j]}" != "PENDING" ]; then
                printf "  %-25s: %s (%s - %s)\n" "${USER_NAMES[$j]}" "${RESULTS_STATUS[$j]}" "${RESULTS_HOST[$j]}" "${COMMAND}"
            else
                printf "  %-25s: %s\n" "${USER_NAMES[$j]}" "PENDING"
            fi
        done
        echo ""
        echo "  Summary: $success_count found / $((batch_end - batch_start)) total in batch"
        echo ""
    } >> "$RESULTS_FILE"
    
    ((batch_num++))
    ((checked_count=batch_end))
    
    # Check if we found all
    if [ $checked_count -eq $TOTAL ]; then
        break
    fi
    
    # Check if batch failed (no credentials worked)
    if [ $success_count -eq 0 ] && [ $((batch_end - batch_start)) -gt 0 ]; then
        all_failed=true
    fi
    
    ((batch_num++))
    
    if [ "$all_failed" = true ]; then
        echo "⚠ Batch $batch_num: All credentials failed. You may want to:"
        echo "  1. Check the passwords.txt file for errors"
        echo "  2. Verify the host:port is correct"
        echo ""
        echo "Continue to next batch? (y/n): "
        read continue_flag
        if [ "$continue_flag" != "y" ] && [ "$continue_flag" != "Y" ]; then
            echo ""
            echo "Stopping at $checked_count / $TOTAL credentials checked."
            break
        fi
        ((checked_count=batch_start + $BATCH_SIZE))
    fi
    
    # Wait
    if [ $checked_count -lt $TOTAL ]; then
        echo ""
        echo "Waiting $WAIT_MINUTES minutes before next batch..."
        
        start_wait=$(date +%s)
        sleep $((WAIT_MINUTES * 60))
        end_wait=$(date +%s)
        
        actual_wait=$((end_wait - start_wait))
        remaining=$(((WAIT_MINUTES * 60) - actual_wait))
        
        if [ $remaining -gt 0 ]; then
            echo "  Sleeping for $((remaining / 60))m $((remaining % 60))s..."
            sleep $remaining
        fi
    fi
    
    # Progress report
    echo ""
    echo "Progress: $checked_count / $TOTAL checked"
    echo "Found: $found_count | Not Found: $unknown_count | Pending: $((TOTAL - checked_count - found_count - unknown_count))"
    echo ""
done

# Final results
{
    echo ""
    echo "=========================================="
    echo "FINAL RESULTS"
    echo "=========================================="
    echo "Host: ${HOST}${PORT:+:$PORT}"
    echo "Command: $COMMAND"
    echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"
    echo ""
    echo "Summary:"
    echo "  Total: $TOTAL"
    echo "  Found: $found_count"
    echo "  Not Found: $unknown_count"
    echo ""
    echo "Results:"
    for ((i=0; i<TOTAL; i++)); do
        printf "  %-25s: %s (%s - %s)\n" "${USER_NAMES[$i]}" "${RESULTS_STATUS[$i]}" "${RESULTS_HOST[$i]}" "${RESULTS_COMMAND[$i]}"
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
echo ""
echo "Found credentials:"
echo ""
for ((i=0; i<TOTAL; i++)); do
    if [ "${RESULTS_STATUS[$i]}" = "FOUND" ]; then
        echo "  ✓ ${USER_NAMES[$i]}: ${PASSWD[$i]} (${RESULTS_HOST[$i]})"
    fi
done
echo ""

echo "=========================================="
echo "Results saved to: $RESULTS_FILE"
echo "=========================================="
echo ""
echo "Done!"
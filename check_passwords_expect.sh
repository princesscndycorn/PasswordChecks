#!/bin/bash

# Interactive SSH Password Checker using expect
# Reads credentials from passwords.txt
# Checks 5 at a time, waits 15 minutes between batches

HOST="127.0.0.1"
BATCH_SIZE=5
WAIT_MINUTES=15
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

# Results file
RESULTS_FILE="password_check_results_${TIMESTAMP}.txt"
> "$RESULTS_FILE"

# Parse credentials
declare -a USER_NAMES
declare -a PASSWD
i=0
while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    parts=$(echo "$line" | tr '\r' ' ')
    username=$(echo "$parts" | awk '{print $1}')
    password=$(echo "$parts" | cut -d' ' -f2- | tr -d ' \r')
    [[ -n "$username" && -n "$password" ]] && {
        USER_NAMES[$i]="$username"
        PASSWD[$i]="$password"
        ((i++))
    }
done < passwords.txt

TOTAL=${#USER_NAMES[@]}

if [ $TOTAL -eq 0 ]; then
    echo "Error: No credentials found in passwords.txt"
    echo "Format: username password (one per line)"
    exit 1
fi

echo "=========================================="
echo "SSH Password Checker (Batch: $TOTAL)"
echo "Host: $HOST"
echo "=========================================="
echo ""

# Create expect script template
EXPECT_SCRIPT="/tmp/ssh_test_${TIMESTAMP}_${USER_NAMES[0]}.exp"

create_expect_script() {
    local idx=$1
    local username="${USER_NAMES[$((idx - 1))]}"
    local password="${PASSWD[$((idx - 1))]}"
    
    cat > "$EXPECT_SCRIPT" << EOF
#!/usr/bin/expect -f
set timeout 10

# Read the password from stdin
set pwd [gets stdin]

# Connect to SSH
spawn ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o BatchMode=yes "$username@$HOST"
 
# Wait a bit for SSH to prompt for password
sleep 1

# Send the password (with newline)
send "$pwd\r"
 
# Wait for prompt or response
set response [expect {
    -timeout 5 {
        # SSH prompt or welcome message
        -re {.*}
    }
    eof
}]

# Check if authentication succeeded
if [ \$? == 0 ]; then
    # Try to run a simple command
    send "echo SUCCESS\r"
    expect {
        -timeout 3 {
            -re {SUCCESS.*}
            -re {.*}
        }
        timeout
    }
    set result [lindex \$argv 0]
    if [ \$result == "SUCCESS" ] || [ \$result == "" ]; then
        puts "FOUND: $username"
        exit 0
    } else {
        puts "NOT FOUND: $username"
        exit 1
    }
} else {
    puts "NOT FOUND: $username"
    exit 1
}
EOF
    chmod +x "$EXPECT_SCRIPT"
}

check_batch() {
    local start=$1
    local end=$2
    
    for ((j=start; j<end; j++)); do
        create_expect_script $((j + 1))
        
        # Run expect script
        output=$(timeout 15 ./ssh_test_${TIMESTAMP}_${USER_NAMES[$j]}.exp <<< "$((j + 1))" 2>&1)
        rm -f "$EXPECT_SCRIPT"
        
        if echo "$output" | grep -q "FOUND"; then
            RESULTS_STATUS[$j]="FOUND"
        else
            RESULTS_STATUS[$j]="NOT FOUND"
        fi
        
        RESULTS_OUTPUT[$j]="$output"
    done
    
    # Save batch results
    {
        echo "Batch $((start + 1))-$((end)):"
        for ((j=start; j<end; j++)); do
            echo "  ${USER_NAMES[$j]}: ${RESULTS_STATUS[$j]}"
        done
        echo ""
    } >> "$RESULTS_FILE"
}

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
    
    echo ""
    echo "=== Batch $((batch_num + 1)) ($((batch_start + 1))-$batch_end) ==="
    
    # Check each credential
    success_count=0
    for ((j=batch_start; j<batch_end; j++)); do
        username="${USER_NAMES[$j]}"
        password="${PASSWD[$j]}"
        
        echo "Testing: $username / $password"
        
        # Create and run expect script
        expect_script="/tmp/ssh_check_${username}_${TIMESTAMP}.exp"
        
        cat > "$expect_script" << EOF
#!/usr/bin/expect -f
set timeout 10

# Read password from environment
set pwd [lindex \$argv 0]
puts \$pwd > \$pwd_file

spawn ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o BatchMode=yes $username@$HOST
sleep 2

# Send password
send "$password\r"
 
# Wait for response
set resp [expect {
    -timeout 5 {
        -re {Last logout}
        -re {.*}
    }
    eof
}]

# Send command
send "echo TEST\r"
expect {
    -timeout 5 {
        -re {Last logout}
        -re {.*}
    }
    timeout
}

# Capture output
sleep 1

# Check if we got here (auth worked)
puts "AUTH: $username"
exit 0
EOF

        # Feed password via stdin
        result=$(expect "$expect_script" "$password" 2>&1)
        rm -f "$expect_script"
        
        if echo "$result" | grep -q "AUTH"; then
            RESULTS_STATUS[$j]="FOUND"
            ((success_count++))
        else
            RESULTS_STATUS[$j]="NOT FOUND"
        fi
        
        echo "  Result: ${RESULTS_STATUS[$j]}"
    done
    
    ((batch_num++))
    ((checked_count=batch_end))
    ((found_count += RESULTS_STATUS[batch_start] == "FOUND"))
    
    # Wait 15 minutes between batches
    if [ $batch_end -lt $TOTAL ]; then
        echo ""
        echo "Waiting $WAIT_MINUTES minutes..."
        sleep $((WAIT_MINUTES * 60))
    fi
done

# Final results
{
    echo ""
    echo "=========================================="
    echo "FINAL RESULTS"
    echo "=========================================="
    echo "Total: $TOTAL"
    echo "Found: $found_count"
    echo "Not Found: $((TOTAL - found_count))"
    echo "Timestamp: $TIMESTAMP"
    echo ""
    echo "Detailed Results:"
    for ((j=0; j<TOTAL; j++)); do
        echo "  ${USER_NAMES[$j]}: ${RESULTS_STATUS[$j]}"
    done
} >> "$RESULTS_FILE"

echo ""
echo "=========================================="
echo "COMPLETE"
echo "=========================================="
echo ""
echo "Results saved to: $RESULTS_FILE"
echo ""
echo "Found credentials:"
for ((j=0; j<TOTAL; j++)); do
    if [ "${RESULTS_STATUS[$j]}" = "FOUND" ]; then
        echo "  ✓ ${USER_NAMES[$j]}: ${PASSWD[$j]}"
    fi
done
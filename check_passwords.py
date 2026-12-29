import subprocess
import time
import json
import sys
from datetime import datetime

HOST = "127.0.0.1"
BATCH_SIZE = 5
WAIT_MINUTES = 15
TIMESTAMP = datetime.now().strftime("%Y%m%d_%H%M%S")

def parse_password_file():
    """Read passwords from file, each line should be 'username password'."""
    entries = []
    try:
        with open('passwords.txt', 'r') as f:
            for line in f:
                parts = line.strip().split()
                if len(parts) >= 2:
                    entries.append({"username": parts[0], "password": " ".join(parts[1:])})
                elif len(parts) == 1:
                    entries.append({"username": parts[0], "password": parts[0]})  # Assume username==password
    except FileNotFoundError:
        print("Error: passwords.txt not found. Please create the file first.")
        print("Format: Each line should be 'username password' (space-separated)")
        sys.exit(1)
    
    return entries

def check_credentials_ssh(username, password):
    """Try SSH login with username and password."""
    cmd = f"ssh -o PasswordAuthentication=yes -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o BatchMode=yes {username}@{HOST} echo SUCCESS"
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
    return {"username": username, "password": password, "status": "FOUND", "output": proc.stdout.strip()} if proc.returncode == 0 else {"username": username, "password": password, "status": "NOT FOUND", "output": proc.stderr.strip()}

def check_credentials_winrm(username, password):
    """Try WinRM authentication (Windows hosts)."""
    cmd = f'powershell -NonInteractive -Username "{username}" -Credential "{password}" -Command "Test-NetConnection -ComputerName {HOST} -Port 5985" 2>/dev/null'
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
    return {"username": username, "password": password, "status": "FOUND", "output": proc.stdout.strip()} if proc.returncode == 0 else {"username": username, "password": password, "status": "NOT FOUND", "output": proc.stderr.strip()}

def try_login_credentials(credentials, method='ssh'):
    """Try to authenticate with username/password using specified method."""
    if method == 'ssh':
        return check_credentials_ssh(credentials["username"], credentials["password"])
    elif method == 'winrm':
        return check_credentials_winrm(credentials["username"], credentials["password"])
    
    return {"username": credentials["username"], "password": credentials["password"], "status": "UNKNOWN", "output": f"Unable to test with method: {method}"}

def main():
    all_credentials = parse_password_file()
    method = sys.argv[1] if len(sys.argv) > 1 else 'ssh'
    
    if not all_credentials:
        print("No credentials to check.")
        return
    
    print(f"Total credential entries: {len(all_credentials)}")
    print(f"Checking against host: {HOST}")
    print(f"Authentication method: {method}")
    print(f"Batch size: {BATCH_SIZE}, Wait time: {WAIT_MINUTES} minutes")
    print("-" * 50)
    print("Format: username password (space-separated, one entry per line)")
    print("-" * 50)
    
    results = []
    start_time = time.time()
    batch_num = 0
    checked_count = 0
    found_count = 0
    errors_count = 0
    
    while checked_count < len(all_credentials):
        batch_start = checked_count
        batch_end = min(batch_start + BATCH_SIZE, len(all_credentials))
        batch = all_credentials[batch_start:batch_end]
        
        print(f"\n=== Batch {batch_num + 1} ({batch_start+1}-{batch_end}) ===")
        
        batch_results = []
        for cred in batch:
            print(f"\n  Testing: {cred['username']} / {cred['password']}")
            result = try_login_credentials(cred, method)
            batch_results.append(result)
            results.append(result)
            
            status = result["status"].upper()
            symbol = "✓" if status == "FOUND" else ("! " if status == "NOT FOUND" else "✗ ")
            print(f"  {symbol} {result['username']}: {status}")
            
            checked_count += 1
            if status == "FOUND":
                found_count += 1
            else:
                errors_count += 1
        
        print(f"  Batch results: {len(batch_results)} checked, {batch_results.count({'status': 'FOUND'})} found")
        
        # Check if we should stop early
        remaining = len(all_credentials) - checked_count
        if remaining <= found_count + errors_count * 2:  # Rough estimate
            print(f"\n⚠ All remaining entries may have been checked already. Stopping.")
            break
        
        if batch_end < len(all_credentials) and found_count >= len(all_credentials):
            print("\n✓ All passwords already found! Stopping early.")
            break
        
        if batch_end == len(all_credentials):
            print(f"\n✓ All entries checked! Finishing.")
            break
        
        print(f"\n⏳ Waiting {WAIT_MINUTES} minutes before next batch...")
        time.sleep(WAIT_MINUTES * 60)
        batch_num += 1
    
    end_time = time.time()
    duration = (end_time - start_time) / 60
    
    print("\n" + "=" * 50)
    print("FINAL SUMMARY:")
    print(f"  Total credential entries: {len(all_credentials)}")
    print(f"  Found: {found_count}")
    print(f"  Not Found/Errors: {errors_count}")
    print(f"  Total duration: {duration:.1f} minutes")
    print(f"  Batches processed: {batch_num + 1}")
    
    # Save results
    output = {
        "timestamp": TIMESTAMP,
        "host": HOST,
        "method": method,
        "total": len(all_credentials),
        "found": found_count,
        "not_found": errors_count,
        "results": results
    }
    
    with open('password_check_results.json', 'w') as f:
        json.dump(output, f, indent=2, default=str)
    
    print(f"\nResults saved to: password_check_results.json")
    print("\n--- Found Credentials ---")
    for r in results:
        if r["status"] == "FOUND":
            print(f"  ✓ {r['username']}: {r['password']}")

if __name__ == "__main__":
    main()
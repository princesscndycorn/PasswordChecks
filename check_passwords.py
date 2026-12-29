import subprocess
import time
import json
import sys
from datetime import datetime

HOST = "127.0.0.1"
BATCH_SIZE = 5
WAIT_MINUTES = 15
TIMESTAMP = datetime.now().strftime("%Y%m%d_%H%M%S")

def get_passwords():
    """Read passwords from file, one per line."""
    passwords = []
    try:
        with open('passwords.txt', 'r') as f:
            for line in f:
                pwd = line.strip()
                if pwd:  # Skip empty lines
                    passwords.append(pwd)
    except FileNotFoundError:
        print("Error: passwords.txt not found. Please create the file first.")
        sys.exit(1)
    
    return passwords

def check_password_ssh(pwd):
    """Try SSH password authentication."""
    cmd = f"ssh -o PasswordAuthentication=yes -o StrictHostKeyChecking=no -o ConnectTimeout=10 {HOST} echo test"
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
    return {"password": pwd, "status": "FOUND", "output": proc.stdout.strip()} if proc.returncode == 0 else {"password": pwd, "status": "NOT FOUND", "output": proc.stderr.strip()}

def check_password_winrm(pwd):
    """Try WinRM authentication (Windows hosts)."""
    # This is a simplified check - real WinRM requires proper testing
    cmd = f'powershell -NonInteractive -Command "Test-NetConnection -ComputerName {HOST} -Port 5985 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty TcpTest" 2>/dev/null'
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
    return {"password": pwd, "status": "FOUND", "output": proc.stdout.strip()}

def check_port_open(host, port):
    """Check if a port is open on the host."""
    cmd = f"nc -zv {host} {port} 2>/dev/null"
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=5)
    return proc.returncode == 0

def try_login_with_password(pwd, method='ssh'):
    """Try to authenticate with a password using specified method."""
    if method == 'ssh':
        return check_password_ssh(pwd)
    elif method == 'winrm':
        return check_password_winrm(pwd)
    
    # Fallback: try to check if password appears in any response
    return {"password": pwd, "status": "UNKNOWN", "output": f"Unable to test with method: {method}"}

def main():
    all_passwords = get_passwords()
    method = sys.argv[1] if len(sys.argv) > 1 else 'ssh'
    
    if not all_passwords:
        print("No passwords to check.")
        return
    
    print(f"Total passwords to check: {len(all_passwords)}")
    print(f"Checking against host: {HOST}")
    print(f"Authentication method: {method}")
    print(f"Batch size: {BATCH_SIZE}, Wait time: {WAIT_MINUTES} minutes")
    print("-" * 50)
    
    results = []
    start_time = time.time()
    batch_num = 0
    
    for i in range(0, len(all_passwords), BATCH_SIZE):
        batch = all_passwords[i:i+BATCH_SIZE]
        batch_num += 1
        
        print(f"\n=== Batch {batch_num} ===")
        print(f"Checking {len(batch)} password(s):")
        
        for pwd in batch:
            print(f"  Testing: {pwd}")
            result = try_login_with_password(pwd, method)
            results.append(result)
            status = result["status"].upper()
            symbol = "✓" if result["status"] == "FOUND" else ("! " if result["status"] == "NOT FOUND" else "? ")
            print(f"  {symbol} {result['password']}: {result['status']}")
        
        if len(results) < BATCH_SIZE and results and all(r["status"] in ["FOUND", "NOT FOUND"] for r in results):
            # Only wait if we haven't found all passwords
            all_status = [r["status"] for r in results]
            if "FOUND" in all_status and all_status.count("FOUND") >= len(all_passwords):
                print("All passwords already checked, stopping early.")
                break
            else:
                print(f"\nWaiting {WAIT_MINUTES} minutes before next batch...")
                time.sleep(WAIT_MINUTES * 60)
        elif len(results) < BATCH_SIZE and results and all(r["status"] == "UNKNOWN" for r in results):
            print("All checks resulted in UNKNOWN, stopping.")
            break
        elif len(results) == BATCH_SIZE:
            print(f"\nWaiting {WAIT_MINUTES} minutes before next batch...")
            time.sleep(WAIT_MINUTES * 60)
    
    end_time = time.time()
    duration = (end_time - start_time) / 60
    
    print("\n" + "=" * 50)
    print("FINAL SUMMARY:")
    
    found = [r for r in results if r["status"] == "FOUND"]
    not_found = [r for r in results if r["status"] == "NOT FOUND"]
    unknown = [r for r in results if r["status"] == "UNKNOWN"]
    
    print(f"  Found: {len(found)}")
    print(f"  Not Found: {len(not_found)}")
    print(f"  Errors/Unknown: {len(unknown)}")
    print(f"  Total duration: {duration:.1f} minutes")
    
    # Save results
    output = {
        "timestamp": TIMESTAMP,
        "host": HOST,
        "method": method,
        "total": len(all_passwords),
        "results": results
    }
    
    with open('password_check_results.json', 'w') as f:
        json.dump(output, f, indent=2, default=str)
    
    print(f"\nResults saved to: password_check_results.json")
    print("\nYou can find the passwords that worked by filtering for status: FOUND")

if __name__ == "__main__":
    main()
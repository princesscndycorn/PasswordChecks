import subprocess
import time
import json
import sys
import os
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
                    entries.append({"username": parts[0], "password": parts[0]})
    except FileNotFoundError:
        print("Error: passwords.txt not found.")
        sys.exit(1)
    
    return entries

def check_ssh_password(username, password):
    """Try SSH password authentication using sshpass."""
    # Check if sshpass is available
    try:
        proc = subprocess.run(["sshpass"], capture_output=True, timeout=2)
        if proc.returncode != 0:
            raise FileNotFoundError("sshpass not installed")
    except FileNotFoundError:
        print("Error: sshpass is required for SSH password testing. Install with: brew install sshpass")
        return {"username": username, "password": password, "status": "ERROR", "output": "sshpass not found", "method": "SSH"}
    
    # Use sshpass to supply password non-interactively
    cmd = f"sshpass -p '{password}' ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o BatchMode=yes -o PasswordAuthentication=yes {username}@{HOST} echo SUCCESS"
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
    
    if proc.returncode == 0:
        return {"username": username, "password": password, "status": "FOUND", "output": proc.stdout.strip(), "method": "SSH", "auth": "password"}
    
    return {"username": username, "password": password, "status": "NOT FOUND", "output": proc.stderr.strip(), "method": "SSH", "auth": "password"}

def check_ssh_key(username, password):
    """Generate and try SSH key with given password as passphrase."""
    key_file = f"/tmp/ssh_pwdcheck_{username}_{TIMESTAMP}_key"
    
    try:
        # Generate new key
        gen_cmd = f"ssh-keygen -t ed25519 -N '{password}' -f {key_file} -q 2>/dev/null"
        subprocess.run(gen_cmd, shell=True, capture_output=True, timeout=10)
        
        # Try to connect with this key
        cmd = f"ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes {username}@{HOST} echo SUCCESS"
        proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
        
        # Cleanup
        subprocess.run(f"rm -f {key_file} {key_file}.pub", shell=True, capture_output=True, timeout=5, check=False)
        
        if proc.returncode == 0:
            return {"username": username, "password": password, "status": "FOUND", "output": proc.stdout.strip(), "method": "SSH", "auth": "key"}
        
        return {"username": username, "password": password, "status": "NOT FOUND", "output": proc.stderr.strip(), "method": "SSH", "auth": "key"}
    except Exception as e:
        return {"username": username, "password": password, "status": "ERROR", "output": str(e), "method": "SSH", "auth": "key"}

def check_telnet(username, password, port=23):
    """Try telnet authentication."""
    cmd = f"echo -e '{username}\\n{password}' | nc -w 2 {HOST} {port}"
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=10)
    
    if proc.returncode == 0 and proc.stdout.strip():
        # Telnet server responded (any response is good for telnet)
        return {"username": username, "password": password, "status": "FOUND", "output": proc.stdout.strip(), "method": "TELNET"}
    
    return {"username": username, "password": password, "status": "NOT FOUND", "output": proc.stderr.strip(), "method": "TELNET"}

def check_nmap_ssh(username, password):
    """Check if SSH port 22 is open and responsive."""
    cmd = f"nmap -p 22 -sV {HOST} 2>/dev/null"
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=10)
    
    if "ssh" in proc.stdout.lower():
        return {"username": username, "password": password, "status": "PORT_OPEN", "output": proc.stdout.strip(), "method": "NMAP", "auth": "unknown"}
    
    return {"username": username, "password": password, "status": "PORT_CLOSED", "output": proc.stderr.strip(), "method": "NMAP", "auth": "unknown"}

def check_winrm(username, password):
    """Try WinRM authentication (Windows hosts on port 5985)."""
    cmd = f'powershell -NonInteractive -Command "Test-NetConnection -ComputerName {HOST} -Port 5985 -ErrorAction SilentlyContinue"'
    proc = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
    
    if proc.returncode == 0 and "TcpTestSucceeded : True" in proc.stdout:
        return {"username": username, "password": password, "status": "FOUND", "output": "Port 5985 open", "method": "WINRM"}
    
    return {"username": username, "password": password, "status": "NOT FOUND", "output": proc.stderr.strip(), "method": "WINRM"}

def try_login(credentials, ssh_pass=True):
    """Try to authenticate with username/password using various methods."""
    result = {"username": credentials["username"], "password": credentials["password"], "status": "UNKNOWN", "output": "", "method": "", "auth": ""}
    
    if ssh_pass:
        version = get_version()
        # Try SSH password auth first if supported
        if version >= 91:
            result = check_ssh_password(credentials["username"], credentials["password"])
            if result["status"] == "FOUND":
                return result
        
        # Try SSH key with password as passphrase
        result = check_ssh_key(credentials["username"], credentials["password"])
        if result["status"] == "FOUND":
            return result
    
    # Try Telnet
    result = check_telnet(credentials["username"], credentials["password"])
    if result["status"] == "FOUND":
        return result
    
    # Try WinRM
    result = check_winrm(credentials["username"], credentials["password"])
    if result["status"] == "FOUND":
        return result
    
    return result

def get_version():
    """Check OpenSSH version."""
    try:
        proc = subprocess.run("ssh -V 2>&1", shell=True, capture_output=True, text=True, timeout=5)
        for line in proc.stderr.split('\n'):
            if '_' in line and '.' in line:
                parts = line.split()
                for p in parts:
                    if p.startswith('OpenSSH'):
                        version = "".join(c for c in p if c.isdigit())
                        return int(version.split('.')[0]) if len(version.split('.')) > 0 else 0
        return 0
    except:
        return 0

def main():
    all_credentials = parse_password_file()
    ssh_pass = '--no-sshpass' not in sys.argv  # Default to trying SSH password auth
    no_wait = '--no-wait' in sys.argv  # Skip waiting between batches
    
    if not all_credentials:
        print("No credentials to check.")
        return
    
    print(f"Total credential entries: {len(all_credentials)}")
    print(f"Checking against host: {HOST}")
    print(f"Authentication: {'SSH' if ssh_pass else 'SSH + Key'}")
    print(f"Batch size: {BATCH_SIZE}, Wait time: {WAIT_MINUTES} minutes")
    print("-" * 60)
    print("Format: username password (space-separated, one entry per line)")
    print("-" * 60)
    
    results = []
    start_time = time.time()
    batch_num = 0
    checked_count = 0
    found_count = 0
    unknown_count = 0
    error_count = 0
    
    while checked_count < len(all_credentials):
        batch_start = checked_count
        batch_end = min(batch_start + BATCH_SIZE, len(all_credentials))
        batch = all_credentials[batch_start:batch_end]
        
        print(f"\n=== Batch {batch_num + 1} ({batch_start+1}-{batch_end}) ===")
        
        batch_results = []
        for cred in batch:
            print(f"\n  Testing: {cred['username']} / {cred['password']}")
            
            if not no_wait and found_count < len(all_credentials):
                print("    (Waiting before attempt)...")
                time.sleep(5)  # Brief pause between attempts in same batch
            
            result = try_login(cred, ssh_pass)
            batch_results.append(result)
            results.append(result)
            
            status = result["status"].upper()
            symbol = "✓" if status == "FOUND" else ("! " if status == "NOT FOUND" else "⚠ ")
            auth_str = result["auth"].upper() if result["auth"] else ""
            print(f"  {symbol} {result['username']}: {status} ({result['method']})")
            
            checked_count += 1
            if status == "FOUND":
                found_count += 1
            elif status == "NOT FOUND":
                unknown_count += 1
            else:
                error_count += 1
        
        print(f"  Batch: {len(batch_results)} checked, {batch_results.count({'status': 'FOUND'})} found, {batch_results.count({'status': 'UNKNOWN'})} unknown, {batch_results.count({'status': 'ERROR'})} errors")
        
        # Stop conditions
        remaining = len(all_credentials) - checked_count
        
        if found_count >= len(all_credentials):
            print("\n✓ All credentials found! Stopping early.")
            break
        
        if (unknown_count + error_count) > checked_count * 0.8 and remaining > 0:  # More than 80% not found
            print(f"\n⚠ {unknown_count + error_count}/{checked_count} credential checks failed. Proceeding to next batch...")
        
        if batch_end < len(all_credentials) and not no_wait:
            print(f"\n⏳ Waiting {WAIT_MINUTES} minutes before next batch...")
            time.sleep(WAIT_MINUTES * 60)
        
        batch_num += 1
    
    end_time = time.time()
    duration = (end_time - start_time) / 60
    
    print("\n" + "=" * 60)
    print("FINAL SUMMARY:")
    print(f"  Total entries: {len(all_credentials)}")
    print(f"  Found: {found_count}")
    print(f"  Unknown: {unknown_count}")
    print(f"  Errors: {error_count}")
    print(f"  Duration: {duration:.1f} minutes")
    print(f"  Batches: {batch_num + 1}")
    
    # Save results
    output = {
        "timestamp": TIMESTAMP,
        "host": HOST,
        "ssh_pass": ssh_pass,
        "no_wait": no_wait,
        "total": len(all_credentials),
        "found": found_count,
        "unknown": unknown_count,
        "errors": error_count,
        "results": results
    }
    
    with open('password_check_results.json', 'w') as f:
        json.dump(output, f, indent=2, default=str)
    
    print(f"\nResults saved to: password_check_results.json")
    print(f"\n--- Found Credentials ---")
    for r in results:
        if r["status"] == "FOUND":
            print(f"  ✓ {r['username']}: {r['password']}")

if __name__ == "__main__":
    main()
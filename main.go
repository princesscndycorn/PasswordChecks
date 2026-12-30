// ssh_cred_finder: find which of a set of known username/password pairs is
// currently active on an SSH node, trying them in small batches with a pause
// between batches to avoid tripping login throttling / lockout on the target.
//
// Credentials come from a flat file (default: passwords.txt), one pair per line:
//
//	username password
//
// The password may itself contain spaces -- only the FIRST whitespace run
// separates the username from the password, so:
//
//	admin     Sup3r Secret Pass   ->  password is "Sup3r Secret Pass"
//
// Blank lines and lines beginning with '#' are ignored.
//
// Behaviour:
//   - Tries credentials in batches (default 5), sequentially within a batch.
//   - After each full batch (if not finished) waits N seconds (default 300 = 5 min).
//   - Stops at the FIRST successful login and reports which username/password worked.
//   - Optionally runs a command on the node after a successful login.
//   - Supports IPv4, IPv6, and hostnames, a custom SSH port, and password auth.
//
// Build:  go build -o ssh_cred_finder
// Usage:
//
//	./ssh_cred_finder 192.0.2.10
//	./ssh_cred_finder 2001:db8::10 -p 2222 -c "show running-config | i hostname"
//	./ssh_cred_finder router1.example.net -f creds.txt -b 5 -w 300
package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/crypto/ssh"
)

type credential struct {
	username string
	password string
}

// loadCredentials parses the flat file into (username, password) pairs.
// Splits on the first whitespace run so passwords may contain spaces.
func loadCredentials(path string) ([]credential, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	var creds []credential
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 64*1024), 1024*1024) // allow long lines
	lineno := 0
	for sc.Scan() {
		lineno++
		line := strings.TrimRight(sc.Text(), "\r")
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		// Split into username + password on the first whitespace run
		// (space or tab), so passwords may contain spaces.
		idx := strings.IndexFunc(trimmed, func(r rune) bool {
			return r == ' ' || r == '\t'
		})
		if idx <= 0 {
			fmt.Fprintf(os.Stderr, "[%s] WARNING: skipping malformed line %d: %q (need 'username password')\n",
				ts(), lineno, line)
			continue
		}
		user := trimmed[:idx]
		pass := strings.TrimLeft(trimmed[idx:], " \t")
		if user == "" || pass == "" {
			fmt.Fprintf(os.Stderr, "[%s] WARNING: skipping malformed line %d: %q (need 'username password')\n",
				ts(), lineno, line)
			continue
		}
		creds = append(creds, credential{username: user, password: pass})
	}
	if err := sc.Err(); err != nil {
		return nil, err
	}
	return creds, nil
}

func ts() string {
	return time.Now().Format("2006-01-02 15:04:05")
}

type loginResult int

const (
	resultSuccess loginResult = iota
	resultAuthFail
	resultError
)

// tryLogin attempts one SSH login. It forces password authentication only.
// Returns (result, commandOutput-or-errorMessage).
func tryLogin(host string, port int, c credential, command string, timeout time.Duration) (loginResult, string) {
	config := &ssh.ClientConfig{
		User: c.username,
		Auth: []ssh.AuthMethod{
			ssh.Password(c.password),
			// Some devices present password auth as keyboard-interactive.
			ssh.KeyboardInteractive(func(name, instruction string, questions []string, echos []bool) ([]string, error) {
				answers := make([]string, len(questions))
				for i := range questions {
					answers[i] = c.password
				}
				return answers, nil
			}),
		},
		HostKeyCallback: ssh.InsecureIgnoreHostKey(), // credential discovery; not verifying host identity
		Timeout:         timeout,
	}

	// net.JoinHostPort handles IPv6 bracketing automatically.
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	client, err := ssh.Dial("tcp", addr, config)
	if err != nil {
		// Distinguish auth failure from everything else (unreachable, timeout...).
		msg := err.Error()
		low := strings.ToLower(msg)
		if strings.Contains(low, "unable to authenticate") ||
			strings.Contains(low, "no supported methods remain") ||
			strings.Contains(low, "permission denied") {
			return resultAuthFail, "authentication failed"
		}
		var netErr net.Error
		if errors.As(err, &netErr) && netErr.Timeout() {
			return resultError, "connection timeout"
		}
		return resultError, "connection error: " + msg
	}
	defer client.Close()

	// Authenticated OK.
	if command == "" {
		return resultSuccess, ""
	}
	session, err := client.NewSession()
	if err != nil {
		return resultSuccess, fmt.Sprintf("(login OK, but opening a session failed: %v)", err)
	}
	defer session.Close()
	out, err := session.CombinedOutput(command)
	if err != nil {
		// Login worked; the command itself may have failed (non-zero exit, etc.).
		return resultSuccess, fmt.Sprintf("%s\n(command returned: %v)", string(out), err)
	}
	return resultSuccess, string(out)
}

func main() {
	var (
		port    = flag.Int("p", 22, "SSH port")
		file    = flag.String("f", "passwords.txt", "credentials file, 'username password' per line")
		command = flag.String("c", "", "command to run on the node after a successful login")
		batch   = flag.Int("b", 5, "attempts per batch before pausing")
		wait    = flag.Int("w", 300, "seconds to wait between batches (default 300 = 5 minutes)")
		timeout = flag.Int("timeout", 15, "per-connection timeout in seconds")
	)
	flag.Usage = func() {
		fmt.Fprintf(os.Stderr, "Usage: %s [options] HOST\n\n"+
			"  HOST   target node: IPv4, IPv6, or hostname\n\nOptions:\n", os.Args[0])
		flag.PrintDefaults()
	}
	flag.Parse()

	// Accept HOST in any position (Go's flag package otherwise stops parsing
	// at the first positional, ignoring flags that follow it). We repeatedly
	// pull the leading positional and re-parse the remaining flags.
	var host string
	leftovers := flag.Args()
	for len(leftovers) > 0 {
		if host != "" {
			fmt.Fprintf(os.Stderr, "unexpected extra argument: %q\n", leftovers[0])
			flag.Usage()
			os.Exit(2)
		}
		host = leftovers[0]
		flag.CommandLine.Parse(leftovers[1:])
		leftovers = flag.Args()
	}
	if host == "" {
		flag.Usage()
		os.Exit(2)
	}

	creds, err := loadCredentials(*file)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error reading %s: %v\n", *file, err)
		os.Exit(2)
	}
	if len(creds) == 0 {
		fmt.Fprintf(os.Stderr, "Error: no usable 'username password' lines in %s\n", *file)
		os.Exit(2)
	}
	if *batch < 1 {
		*batch = 1
	}

	// Handle Ctrl-C cleanly, including during the wait.
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigCh
		fmt.Printf("\n[%s] Interrupted. Stopping.\n", ts())
		os.Exit(130)
	}()

	total := len(creds)
	fmt.Printf("[%s] Target %s | %d credential(s) | batch of %d, %ds between batches\n",
		ts(), net.JoinHostPort(host, strconv.Itoa(*port)), total, *batch, *wait)
	if *command != "" {
		fmt.Printf("[%s] On success will run: %s\n", ts(), *command)
	}

	to := time.Duration(*timeout) * time.Second

	for i, c := range creds {
		attempt := i + 1
		fmt.Printf("[%s] Attempt %d/%d: user=%q\n", ts(), attempt, total, c.username)

		res, detail := tryLogin(host, *port, c, *command, to)
		switch res {
		case resultSuccess:
			fmt.Println("\n" + strings.Repeat("=", 60))
			fmt.Printf("[%s] SUCCESS on %s\n", ts(), net.JoinHostPort(host, strconv.Itoa(*port)))
			fmt.Printf("  username: %s\n", c.username)
			fmt.Printf("  password: %s\n", c.password)
			fmt.Println(strings.Repeat("=", 60))
			if *command != "" {
				fmt.Printf("\n--- output of: %s ---\n", *command)
				if strings.TrimSpace(detail) == "" {
					fmt.Println("(no output)")
				} else {
					fmt.Println(detail)
				}
			}
			os.Exit(0)
		case resultAuthFail:
			fmt.Printf("[%s]   -> wrong credential\n", ts())
		case resultError:
			fmt.Printf("[%s]   -> %s\n", ts(), detail)
		}

		// Pause after every full batch, unless this was the last credential.
		isLast := i == total-1
		if !isLast && attempt%*batch == 0 {
			resume := time.Now().Add(time.Duration(*wait) * time.Second)
			fmt.Printf("[%s] Batch of %d done. Waiting %ds (resume ~%s)...\n",
				ts(), *batch, *wait, resume.Format("15:04:05"))
			time.Sleep(time.Duration(*wait) * time.Second)
		}
	}

	fmt.Printf("\n[%s] Done. No credential in %s logged in successfully.\n", ts(), *file)
	os.Exit(1)
}

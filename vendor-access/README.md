# vendor-access: a vendor fixes a customer's machine, on the customer's terms

Your product runs on a machine at your customer's site, and something on
it needs your engineer. This example runs that visit from start to end,
on one computer, with the released `nfltr`:

1. Two organisations, each with its own root key: the customer's and the
   vendor's. Neither holds a key of the other.
2. The customer's machine `site-1` shares one service, `site-1/console`,
   a maintenance console that listens on `127.0.0.1` only. Every machine
   dials out to the relay.
3. The vendor's engineer asks for 30 minutes on that one service. The
   customer sees who asks, for what, for how long and why, and approves.
4. The engineer's session reaches the console and nothing else.
5. The customer revokes while a session is open: the session ends.
6. A second grant is left alone: it ends at its time, and the open
   session with it.
7. The customer's own machines keep the record of every session.

## Run it

```bash
curl -fsSL https://nfltr.xyz/install.sh | sh -s -- --with relay   # nfltr and nfltr-relay, v2.1.105 or newer
./demo.sh
```

It takes about a minute and needs bash, python3, perl and `script(1)`.
The relay is your own: `nfltr-relay serve` on this computer's loopback
address, started and stopped by the script. Each of the four machines
(`customer-root`, `site-1`, `vendor-root`, `eng-1`) is a directory with
its own `HOME` and nfltr config inside one temp directory, which the
script deletes when it ends; your own nfltr config is never read. Codes
go from one process to the next through a pipe and are never printed. The
root passphrases are random, typed by the script at the prompts and never
printed.

[`transcript.txt`](transcript.txt) is one run, and
[`demo.cast`](demo.cast) the same run as a recording
(`asciinema play demo.cast`).

### On nfltr.xyz

The same script runs against the hosted relay. In the dashboard of one
nfltr.xyz account, take four codes with Fleet > Add machine, save
each in its own file in a directory only you can read, named
`customer-root.code`, `site-1.code`, `vendor-root.code` and `eng-1.code`,
then:

```bash
VENDOR_ACCESS_RELAY=hosted VENDOR_ACCESS_CODES=<that directory> ./demo.sh
```

The four machines stay in the account afterwards: remove them in the
dashboard. The test below runs the own-relay mode only.

## What each line marked ok checks

The script exits 1 unless every check holds. The rows are those of nfltr's
ten-minute demo (`docs/guides/access-demo.md` in github.com/nfltr/nfltr),
which nfltr's own test runs against real `nfltr` and `nfltr-relay`
processes.

| the script checks | rows |
|---|---|
| With no grant, the engineer's session is refused | 4, 21 |
| The customer sees the request: the vendor's organisation, the service, the duration, the reason | 5, 21 |
| On the customer's grant, the engineer's session reaches the service | 21 |
| The customer's record names the time, the service, the machine, the grant, its approver, the vendor's organisation and how the session ended | 9, 21 |
| The customer's revoke ends the open session within 30 s; a new one is refused | 6, 21 |
| A grant's end ends the open session within 30 s of it; a new one is refused | 21b |

## The commands, by who types them

The customer's root, once per service: who may approve requests for it.
A grant signed by anyone else is refused by `site-1` itself.

```bash
nfltr access approvers site-1/console owner@<customer's organisation id>.internal
```

The customer gives the vendor its organisation id (`nfltr org status --json`).
The vendor's engineer asks:

```bash
nfltr access request site-1/console --org <customer's organisation id> --for 30m --reason TICKET-4821
```

The customer's approver looks, approves, and can end it at any time:

```bash
nfltr access grants
nfltr access approve <request>
nfltr access revoke <grant>
nfltr access log
```

The engineer uses the service while the grant lasts:

```bash
nfltr pipe site-1/console
nfltr forward site-1/console --listen 127.0.0.1:7000
```

`site-1` serves it with [`nfltr up`](https://nfltr.xyz/docs/cli#nfltr-up):

```yaml
agent: site-1
services:
  console: { tcp: 7001, e2ee: true }
```

## An agent on the customer's machine

A service can also be a program that `nfltr up` starts for each session
(`exec:`), for example a shell or a coding agent the engineer drives.
Such a program runs as the user of `nfltr up` and can read that user's
files, the machine's nfltr key among them (row 28). Run it as a separate
user instead: that user cannot read the key, and the session is admitted
and recorded as before (row 28b, on Linux).

```yaml
services:
  agent: { exec: [sudo, -n, -u, nfltr-agent, --, /usr/local/bin/nfltr, exec-guard, /usr/local/bin/your-agent], e2ee: true }
```

The user and its one sudoers line need root on `site-1`, so `demo.sh`
does not run this part. The separate user still has whatever the
operating system gives any local user.

## What this example does not show

- **One computer, one relay account.** Here both organisations' machines
  enrol in one account of one relay. The relay keeps one organisation per
  account, so the vendor's `nfltr org init` prints that its organisation
  is not bound to the account: the vendor's own removals do not end relay
  credentials there. The customer's side is the bound one.
- **The record is of sessions.** It names who, when, which service, the
  grant, its approver, the bytes each way and how the session ended. It
  does not hold what was typed or done inside a session.
  A machine sends it to the root at most every 30 s, so a session
  shows in `nfltr access log` up to 30 s after it opens or ends.
- **A revoke takes the time the serving machine needs to learn of it.**
  The script measures it and fails above 30 s. A relay that withholds the
  revocation delays it; the
  [organisations guide](https://nfltr.xyz/docs/guides/organisations)
  gives those bounds.
- **No service is installed.** `nfltr org init` normally keeps the
  organisation's issuer running as the machine's service. So that nothing
  is installed on your computer, the script gives its four machines a
  stand-in service manager that runs the same command as a background
  process.

## Test

`make vendor-access` (`scripts/test-vendor-access.sh`) installs the
latest release, runs `demo.sh`, and fails if the demo fails, prints a
code or a key, leaves a process or a file behind, or makes other checks
than `transcript.txt` shows. To record both files again:

```bash
asciinema rec --overwrite -c './demo.sh | tee transcript.txt' demo.cast
```

More: [Your software in your customers' networks](https://nfltr.xyz/docs/guides/your-software-in-customer-networks),
[your own relay](https://nfltr.xyz/docs/guides/own-relay).

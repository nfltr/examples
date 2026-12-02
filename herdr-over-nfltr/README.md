# herdr-over-nfltr: reach herdr and herdr-core on another machine through nfltr

[herdr](https://github.com/herdrdev/herdr) is an independent open-source
terminal workspace that keeps terminals and coding agents alive in named
panes; herdr-core (`hc`) runs programs in terminals that stay alive, here
or on machines it reaches over SSH. Neither is part of nfltr. This example
uses both unmodified (tested with herdr v0.9.5 and hc 0.1.23, with the
released nfltr v2.1.102), and their authors have not reviewed it.

nfltr decides which machine reaches what, end to end encrypted, and takes
it back while a session is open. Every service below has `e2ee: true`, so
the machine serving it admits only a machine named by a rule the
organisation's root signed.

- **(a) hc across machines.** `desk` serves its SSH server, listening on
  its loopback only, as `desk/ssh`. The laptop's `nfltr forward` gives ssh a
  local port, and `hc machine add --via` uses that ssh. One rule:
  `laptop` may use `desk/ssh`.
- **(b) one herdr pane as its own service.** For each admitted session,
  `nfltr up` runs `herdr terminal session control <pane>`. One rule per
  pane: `teammate` may use `desk/pane1`, and nothing else.

```
 laptop                                              desk
 hc ─ ssh ─> 127.0.0.1:2200 (nfltr forward) ═══╗     nfltr up ─> sshd on 127.0.0.1:2222 ─> herdr-core
                                               ╠═ relay (end to end encrypted) ═╣
 teammate: nfltr pipe desk/pane1 ══════════════╝     nfltr up ─> herdr terminal session control w1:p1
```

## Run it

Each machine is enrolled at your relay and joined to your organisation
(see the [organisations guide](https://nfltr.xyz/docs/guides/organisations)).

**On desk**, run herdr (`herdr`, or `herdr server` with no screen) with two
panes, `w1:p1` and `w1:p2`, and an SSH server on its loopback only.
[sshd_config](sshd_config) is the test's: keys only, no forwarding, no
tty; `@PORT@`, `@S@` and `@USER@` are yours to fill in (2222, its
directory, your user). Then serve both with [desk.yaml](desk.yaml):

```yaml
agent: desk
services:
  ssh:   { tcp: 2222, e2ee: true }
  pane1: { exec: [herdr, terminal, session, control, "w1:p1"], e2ee: true }
  pane2: { exec: [herdr, terminal, session, control, "w1:p2"], e2ee: true }
  watch1: { exec: [herdr, terminal, session, observe, "w1:p1"], e2ee: true }
```

`watch1` serves pane1 with herdr's `observe`: it draws the pane and does
not act on input, for someone who should follow without steering.

```console
desk$ /usr/sbin/sshd -f sshd_config
desk$ nfltr up -c desk.yaml
```

**On the organisation root's machine**, one rule per machine and service:

```console
root$ nfltr access allow laptop desk/ssh
root$ nfltr access allow teammate desk/pane1
root$ nfltr access allow teammate desk/watch1
```

**On the laptop**, a local port for ssh, a `Host desk` entry
([ssh_config](ssh_config): 127.0.0.1, port 2200, desk's host key pinned),
and hc:

```console
laptop$ nfltr forward desk/ssh --listen 127.0.0.1:2200
laptop$ hc machine add --via "ssh -F ssh_config desk" --name desk
laptop$ hc run --on desk "echo hello from desk"
laptop$ hc run --on desk --name ticker --bg "while :; do date; sleep 1; done"
laptop$ hc ls
laptop$ hc attach desk/ticker
```

hc keeps one ssh connection to desk open, through the forward.

**On the teammate's machine**, watch or type into pane1 with
[pane-view](../pane-view/):

```console
teammate$ nfltr pipe desk/pane1 | ./pane-view
teammate$ nfltr pipe desk/watch1 | ./pane-view   # follow only: typing does not reach the pane
teammate$ nfltr pipe desk/pane2          # refused: exit 10, no rule names it
```

**Taking it back**, on the root's machine:

```console
root$ nfltr access remove laptop desk/ssh   # hc's open ssh connection ends
root$ nfltr machines revoke teammate        # the teammate's open pane session ends
```

A revoke ends the session, not the pane: herdr, its panes and their
programs keep running on desk. It also takes nothing back that the session
already did.

## What the test measured

`make herdr-over-nfltr` runs [scripts/test-herdr-over-nfltr.sh](../scripts/test-herdr-over-nfltr.sh)
on one host, without containers: a relay on loopback and four machines
(root, desk, laptop, teammate), each a directory with its own HOME and nfltr
key. It downloads the released nfltr and nfltr-relay, herdr v0.9.5
(sha256 pinned) and hc 0.1.23, and judges every check by exit code:

- before any rule, the laptop's ssh and the teammate's `nfltr pipe desk/pane1`
  are refused (exit 10);
- with the rule, `hc machine add`, `hc run --on desk`, `hc ls` and
  `hc attach` work through the forward;
- `nfltr access remove laptop desk/ssh` ends hc's open ssh connection, and
  new ssh and `hc run --on desk` fail;
- the teammate's input runs in pane1 and its output comes back; pane2
  refuses it (exit 10); through `watch1` the teammate sees pane1, and what
  it types does not reach the pane;
- `nfltr machines revoke teammate` ends the open pane session (`nfltr pipe`
  exits 6, reset), a new one is refused, and the pane is still there;
- every listener the test started is on loopback.

It writes the times to `timings.json`. In runs on a Mac (Apple silicon)
and on a Linux VM, relay on loopback: removing the rule ended hc's ssh
connection within 0.6 s of the command starting and no later than 0.12 s
after it returned; revoking the teammate ended the pane session within
0.3 s of the command starting and no later than 0.03 s after it returned
(on the Linux VM both ended before the command returned). These show the
order of events on one machine, not an internet path: rule changes reach machines within seconds to about
30 s, and both depend on the relay delivering them.

## Safety

- **A pane grant is a shell grant.** Whoever can type into a pane steers its
  program with the rights of the user who runs `nfltr up` and herdr.
- **One rule per pane, not per machine.** `desk/ssh` gives the whole
  account, every pane included; `desk/pane1` gives one pane's control.
- Serve panes as a dedicated low-privilege user, keep rules short-lived, and
  never serve them from the machine that holds the organisation's root key.

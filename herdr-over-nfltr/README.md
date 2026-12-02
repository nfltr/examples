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
(root, desk, laptop, teammate; eight more for the topologies below), each a directory with its own HOME and nfltr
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

### The guide's other topologies

The same run also checks the topologies of nfltr's
[herdr guide](https://nfltr.xyz/docs/guides/herdr#topologies) that the
steps above do not (eight more machines: desk1..3, coord, out, and the
vendor's vroot and eng, and the person ana):

- **3, a fleet with one coordinator:** desk1..3 each run herdr and serve
  `ssh` and panes; the root signs one rule per desk for coord; hc on coord
  adds all three through `nfltr forward`, `hc run` works on each and
  `hc ls` lists a job on each. `nfltr machines revoke coord` ends all three
  hc connections and `hc run` fails on each.
- **4, agents to agents:** a stub program ([test/stub_agent.sh](test/stub_agent.sh),
  no real agent CLI) runs in desk2's pane1; with `nfltr access allow desk1
  desk2/pane1`, desk1 types into it and the stub answers; desk2 has no rule
  for desk1/pane1 and is refused (exit 10).
- **6, outside the organisation:** desk runs
  `nfltr serve watch1 --agent desk-share --exec --address ...` (its own
  agent name: desk's `nfltr up` holds the agent `desk`), with
  `--max-sessions 1` and `--session-timeout 8s`. A machine with no nfltr
  config at all reaches it by the address and sees pane1; a second session
  while the first is open sees nothing; the first ends at the timeout. The
  teammate's machine, revoked above, still gets in with a copy of the
  address: a revoke does not cover an address. Served again with
  `--new-address`, the old address is refused and the new one works.
- **7, a vendor in a customer's network:** a second organisation (the
  vendor's, root on vroot) with its engineer eng. The customer's root names
  ana (a person, signed in at a test IdP, [test/idp](test/idp)) approver of
  desk/pane1; eng, refused before, asks with
  `nfltr access request desk/pane1 --org <customer's id>`; ana sees the
  request naming the vendor's organisation and approves it; eng types into
  pane1; the customer's `nfltr access log` names the grant, ana and the
  vendor's organisation; `nfltr access revoke <grant>` ends eng's open
  session (`nfltr pipe` exits 6) and a new one is refused.

Times, Mac and Linux VM: revoking coord ended each of the three hc
connections within 0.43 s of the command starting and no later than
0.16 s after it returned (Mac; on the VM within 0.2 s, before the command
returned); ana's revoke ended the vendor's pane session within 0.31 s
(VM: 0.06 s); the `--session-timeout 8s` session ended 7.5 to 8.2 s after
it first showed the pane.

## Safety

- **A pane grant is a shell grant.** Whoever can type into a pane steers its
  program with the rights of the user who runs `nfltr up` and herdr.
- **One rule per pane, not per machine.** `desk/ssh` gives the whole
  account, every pane included; `desk/pane1` gives one pane's control.
- Serve panes as a dedicated low-privilege user, keep rules short-lived, and
  never serve them from the machine that holds the organisation's root key.

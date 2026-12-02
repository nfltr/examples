# pane-view: watch a herdr pane served by nfltr

[herdr](https://github.com/herdrdev/herdr) is an independent open-source
terminal workspace that keeps programs running in named panes. It is not
part of nfltr; this example uses it unmodified (tested with herdr v0.9.5)
and its authors have not reviewed it. The commands below ran as shown with
the released nfltr v2.1.99.

`herdr terminal session control <pane>` speaks one JSON message per line on
stdin and stdout. Served as an `nfltr up` `exec:` service, each admitted
session runs that command, so a pane can be opened to one machine of your
organisation and kept closed to every other one. `pane-view` is one file
(Python 3, standard library only) that draws the pane's
`terminal.frame` messages in your terminal.

## Run it

On the machine running herdr, an `up.yaml` that serves one pane end to end
encrypted:

```yaml
agent: desk
services:
  agent1: { exec: [herdr, terminal, session, control, "w1:p1"], e2ee: true }
```

```console
desk$ nfltr up -c up.yaml
root$ nfltr access allow teammate desk/agent1
teammate$ nfltr pipe desk/agent1 | ./pane-view
```

**Watch only is the default:** pane-view reads the stream on stdin, draws
it and sends nothing. `nfltr pipe` still forwards what you type in that
terminal to the pane's control program, so watching this way is a habit,
not a guarantee. Do not close its input instead (`</dev/null`): herdr's
`control` ends when its input ends, and the session closes at once. For a
pane nobody can steer, serve `herdr terminal session observe <pane>`
instead of `control`: it draws the same frames and does not act on input.

```yaml
  watch1: { exec: [herdr, terminal, session, observe, "w1:p1"], e2ee: true }
```

**Typing into the pane** is a flag: pane-view runs the command, draws its
output and sends your keys as herdr `terminal.input` messages. Ctrl-] ends
the session.

```console
teammate$ ./pane-view --type -- nfltr pipe desk/agent1
```

Anyone who can type into a pane can do what the program in it can do.
Agent CLIs often offer a shell from their prompt, so treat a typist as
having the rights of the user that runs the pane.

## Test

`make pane-view` runs `test_pane_view.py`: frames drawn, other lines
ignored, nothing sent in watch mode, keys sent as `terminal.input` with
`--type`, and the viewer exits when the session ends.

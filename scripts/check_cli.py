"""Every nfltr and nfltr-relay command line the examples name, checked
against the release's own help: the command (and an org, access, machines,
people or daemon subcommand) must exist and each --flag must appear in its
--help. Command lines are read from the scripts' and compose files' lines,
code blocks of the READMEs and every `backtick span`.

usage: python3 -I scripts/check_cli.py BINDIR   (nfltr, nfltr-relay in BINDIR)
"""
import os
import re
import subprocess
import sys
import tempfile

BIN = sys.argv[1]
GROUPS = {"nfltr": {"org", "access", "machines", "people", "daemon"}, "nfltr-relay": {"machines"}}
# prose that follows the word nfltr in a sentence, not a command
PROSE = {"and", "is", "in", "on", "to", "the", "runs", "knows", "agent", "stack", "itself", "connect", "or", "with", "it", "a", "binary", "binaries", "release", "for"}
STOP = re.compile(r"[|;&<>()#`]|^--$|\\$")
FLAG = re.compile(r"^--?([a-z][a-z0-9-]*)(=.*)?$")
CALL = re.compile(r"(?:^|[\s/\"'\[,`(])(nfltr-relay|nfltr)[,\]]?\s+(.*)")

home = tempfile.mkdtemp()
env = {"PATH": os.environ.get("PATH", ""), "HOME": home, "NFLTR_CONFIG": os.path.join(home, "nfltr.json")}
helps = {}


def help_of(argv):
    key = tuple(argv)
    if key not in helps:
        p = subprocess.run([os.path.join(BIN, argv[0])] + argv[1:] + ["--help"], env=env,
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
        out = p.stdout + p.stderr
        helps[key] = None if re.search(r"unknown (command|subcommand)|flag provided but not defined", out) else out
    return helps[key]


def check(binary, rest, where, errs, strict):
    toks = []
    for t in rest.replace(",", " ").replace("]", " ").split():
        t = t.strip("\"'")
        if STOP.search(t):
            break
        toks.append(t)
    if not toks or not re.fullmatch(r"[a-z][a-z-]*", toks[0]) or toks[0].startswith("nfltr"):
        return
    if toks[0] == "relay" and binary == "nfltr":
        binary, toks = "nfltr-relay", toks[1:]
        if not toks or not re.fullmatch(r"[a-z][a-z-]*", toks[0]):
            return
    cmd = [binary, toks[0]]
    if toks[0] in PROSE and help_of(cmd) is None:
        if not strict:
            return
    if help_of(cmd) is None:
        errs.append(f"{where}: {binary} {toks[0]}: no such command in the release")
        return
    text = help_of(cmd)
    args = toks[1:]
    if toks[0] in GROUPS.get(binary, ()) and args and re.fullmatch(r"[a-z][a-z-]*", args[0]):
        sub = cmd + [args[0]]
        if help_of(sub) is None:
            errs.append(f"{where}: {' '.join(sub)}: no such command in the release")
            return
        text += help_of(sub)
        args = args[1:]
    for a in args:
        m = FLAG.match(a)
        if m and m.group(1) != "help" and not re.search(r"(?<![\w-])--?" + re.escape(m.group(1)) + r"(?![\w-])", text):
            errs.append(f"{where}: {' '.join(cmd)} has no flag --{m.group(1)}")


def candidates(path):
    """(line number, text, strict): text that may hold a command line."""
    with open(path, errors="replace") as f:
        lines = f.read().split("\n")
    code = path.endswith(".sh") or os.path.basename(path) in ("compose.yaml", "Dockerfile")
    fenced = False
    joined, start = "", 0
    for n, line in enumerate(lines, 1):
        for span in re.findall(r"`([^`]+)`", line):
            yield n, span, True
        if line.lstrip().startswith("```"):
            fenced = not fenced
            continue
        if not (code or fenced) or line.lstrip().startswith(("#", "//")):
            continue
        if not joined:
            start = n
        joined += " " + line
        if line.endswith("\\"):
            joined = joined[:-1]
            continue
        yield start, joined, False
        joined = ""


def main():
    files = subprocess.run(["git", "ls-files"], capture_output=True, text=True, check=True).stdout.split()
    errs = []
    for path in files:
        if not os.path.isfile(path) or path.endswith((".png", ".jpg", ".sum", ".mod")):
            continue
        for n, text, strict in candidates(path):
            s = text
            while True:
                m = CALL.search(s)
                if not m:
                    break
                check(m.group(1), m.group(2), f"{path}:{n}", errs, strict)
                s = m.group(2)
    for e in sorted(set(errs)):
        print("FAIL: " + e)
    if errs:
        sys.exit(1)
    print(f"PASS: every nfltr command line the examples name exists in the release ({len(helps)} help pages read)")


main()

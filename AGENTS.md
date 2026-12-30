# AGENTS.md

Rules for working on Facebook Plus. Follow them as written.

Only rules belong here. What the project is, how it is built and where things
live are in README.md.

## Before you call anything done

- `python3 scripts/doctor.py` must pass all checks. A change that does not pass
  is not finished.
- A new `.xm` file must be added to the `Makefile` and to git before the doctor
  can see it.
- Read the binary before writing a hook, and never guess a selector. A quick
  `strings` grep that finds nothing proves nothing: an imported name lives in
  the bind table, not the string table.

## Comments: at most 20 percent

- **No file may be more than 20 percent comments**, counted against its
  non-blank lines. `scripts/doctor.py` enforces this and fails the build when a
  file goes over.
- Explain why, not what. The code already says what.
- Keep them short. If a comment needs more than about eight lines, the reason is
  a design note that belongs in an issue or a commit message instead.
- Do not narrate the investigation: no earlier attempts, no measurements from a
  debugging session, no "this used to be", no log excerpts.
- Record a constraint that is not obvious from the code, such as a selector that
  does not exist on an OS version, or an API that cannot be called at a given
  time.

## Never name another tweak

- **No other tweak, product or developer may be named anywhere in the
  repository**: not in code, comments, commit messages, documentation,
  localization or release notes.
- This holds even when their work was studied. Describe the technique, never the
  source.
- `scripts/doctor.py` checks for known names and fails when one appears.
- **Verify before every push.** Run the doctor, and check the commit messages
  you are about to publish as well as the tree.

## Commits

- One logical change per commit.
- Never add a `Co-Authored-By` trailer or any generated-with attribution.
- Subject in the imperative, lowercase after the scope: `fix(oled): ...`.
- The body says what changed and why. Keep it factual and short. The same rules
  as comments apply: no narration of attempts, no competitor names.
- Do not commit unless asked.

## Merging

- **Never merge with `--ff-only`, and never let a merge fast-forward.** Always
  `--no-ff`. A fast-forward throws the branch away: its commits land in a
  straight line and the graph shows no branch at all, so nothing says which
  commits were one piece of work or where it began and ended. A merged pull
  request is drawn as a side line joining back, and work merged by hand should
  match.
- `git merge --no-ff <branch> -F <message-file>`. `git merge` has no `-` for
  standard input the way `git commit -F -` does, so the message goes in a file.

## Devices

- **Verify on a device before claiming a fix works**, and say plainly when
  something was not verified.
- Install with `python3 build.py --rootless --debug`, naming the phone with
  `-u <udid>`. Use `--both` instead, and without `-u`, where `.env` sets up both
  kinds of device, a jailbroken one on `SSH_HOST` and a sideloaded one on
  `SIDELOAD_UUID`: it installs to both at once and takes its devices from there.
- Never name a scratch file after a standard library module. A file such as
  `inspect.py` next to a script is imported in place of the real module, and
  what breaks is whatever imports it next, with nothing pointing back here.
- Keep device automation to a minimum. Repeated launching, killing and attaching
  has triggered a Facebook account security checkpoint before. Prefer reading
  the in-app log over driving the app.
- Put the phone back as you found it. A setting changed to test something is
  changed back before you report.

## GitHub

- Replies on issues and pull requests are professional: no emoji, no em dash,
  no en dash.
- State only what was actually checked. Run the check before claiming it.
- Do not push, merge, release or comment unless asked.

## Reporting

- Say what was verified and what was not. An honest "not verified" is worth more
  than a confident guess.
- Correct a wrong claim plainly and move on.
- Nothing is written from guesswork. A selector, class, ivar or offset goes into
  the code or into a report only after it was read out of the binary, and a
  claim about how the app behaves names where it was checked.

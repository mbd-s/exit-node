# CLAUDE.md

README.md has the overview and the setup steps in order, and RUNBOOK.md covers operation.

When you make or change a design decision, write the reason where that part is documented: the README's Design section, the doc for that part, or a comment in the code. Keep the repo free of anything specific to one deployment: no real hostnames, locations, people, accounts, or purchase details. Examples use `exit-node` and `exit-node-spare`, and nothing should assume they're the only exit node.

## Working in this repo

- Keep `provision.sh` idempotent: each step checks the current state and changes only what differs, and nothing restarts the network or drops the current connection.
- Before pushing, run the checks in `.github/workflows/checks.yml`, and add or update a test for any behavior you change. In bats, end a negated assertion with `|| false` (`! grep -q x "$CALLS" || false`); a bare `!` line asserts nothing unless it's the test's last.
- Keep comments for what the code can't say itself: a non-obvious reason, constraint, or side effect. Don't comment what the code already shows.
- Commands the user runs locally must work in fish 4.x as well as bash and zsh.
- Ask before anything destructive, especially writing to block devices (SD cards).
- Never write a filled-in copy of a settings file to disk on the user's computer.
- Plan `infra/bootstrap` to a file (`tofu -chdir=infra/bootstrap plan -out=tfplan`) and leave the apply to the user. Anything `infra/monitoring` manages must stay within the apply role's permissions in `infra/bootstrap/main.tf`. Never create access keys or other secrets as resources, because they'd be stored in the state.
- Work on a branch and open a pull request.
- Check current Tailscale and Raspberry Pi docs instead of relying on memory. Both change often.

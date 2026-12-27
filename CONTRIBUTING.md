# CONTRIBUTING

Thanks for helping out!

Fluorite builds Arch Linux `bootc` images directly from `archlinux:latest` and
the signed Gems Arch `[gems]` repository. See [docs/arch-bootc-plan.md](docs/arch-bootc-plan.md)
for the settled decisions and [build/README.md](build/README.md) for the phase
order, pinning policy, and builder artifact contract.

## Local checks

Before opening a pull request:

```bash
just check
just lint
just test-unit
just validate-brewfiles
```

Use Conventional Commits (`<type>[scope]: <description>`) and end every commit
with `Assisted-by: <Model> via <Tool>`. Confirm before pushing.

## Branches and releases

`main` builds `:stable-testing`; `stable` never rebuilds and receives only the
digest promoted from `main` through the auto-opened squash PR. `stable` takes no
direct commits.

## Triage and ownership

Use the shared [label workflow](https://github.com/projectbluefin/common/blob/main/docs/skills/label-workflow.md):
humans triage and approve, and agents work only on assigned or
`3-clanker-queue` issues. Clankers only transports Hive assignments; keep
template-specific ownership local. Changes stay in this repository;
`ublue-os/*` is read-only.

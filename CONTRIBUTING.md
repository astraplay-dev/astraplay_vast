# Contributing

Run these before you open a pull request:

```sh
dart format .
dart analyze
dart test
```

Write a failing test first. Tests use a fake clock and a fake fetcher, never the
network.

## Branches and commits

`main` is always ready to release. Work on a short-lived branch, such as
`feat/chapter-markers` or `fix/seek-at-end`, and open a pull request to `main`.
Pull requests are squashed, so the title becomes the commit. Titles follow
[Conventional Commits](https://www.conventionalcommits.org): `feat: ...`,
`fix: ...`, `docs: ...`, with a `!` for a breaking change (`feat!: ...`).

## Versions

Versions follow Dart's rules before 1.0.0: `0.1.1` adds features or fixes,
`0.2.0` breaks something. Add your change to `CHANGELOG.md` under
`## Unreleased`. Each release is a tag `vX.Y.Z` on `main` with a GitHub Release.

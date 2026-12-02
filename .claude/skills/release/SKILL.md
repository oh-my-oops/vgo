---
name: release
description: Cut a vgo release — write the CHANGELOG section, then run scripts/release.sh (tests, version bump, tag, source tarball, makepkg check, APK, GitHub Release, AUR fcitx5-vgo update) and verify the result. Use when the user asks to "release", "cắt release", "phát hành vgo", "đẩy lên AUR", or invokes /release.
---

# Release vgo

`scripts/release.sh` does the mechanical work. This skill adds what a script cannot: the
release notes, the go/no-go check with the user, and the verification afterwards.

## Inputs

`patch` (default), `minor`, `major`, or an explicit `vX.Y.Z`. The base version is the higher
of the latest `v*` tag and `versionName` in `android/app/build.gradle.kts`.

## 1. Pre-flight (stop on any failure, show the fix)

Run in parallel:

- `git rev-parse --abbrev-ref HEAD` → must be `main`.
- `git status --short --untracked-files=no` → must be empty. Work in progress (Android edits,
  etc.) is the user's; never commit or stash it on their behalf — ask.
- `gh auth status`.
- `ssh -o BatchMode=yes aur@aur.archlinux.org help` → must succeed, else the AUR step fails.
  If the user has no AUR access yet, offer `--no-aur` or point to CAI-DAT.md "Phát hành".

## 2. Plan + confirm

Compute the target version, list `git log <last tag or first commit>..HEAD --oneline`, and
show a one-line plan (`v0.1.9 → v0.1.10 (patch): GitHub Release + APK + AUR`). Wait for the
user's yes before touching any file. Publishing is outward-facing.

## 3. CHANGELOG

Prepend to `CHANGELOG.md` (create it with a `# Changelog` header if missing):

```markdown
## vX.Y.Z [YYYY-MM-DD]

<1–2 sentences, Vietnamese, plain words: what users get>

### Thêm
### Sửa
### Khác
```

Read the diffs (`git show <sha>`), not just commit subjects. Write for users, not devs.
Commit it alone: `git commit -m "CHANGELOG vX.Y.Z" CHANGELOG.md`.

## 4. Dry run, then the real run

```sh
scripts/release.sh vX.Y.Z --dry-run -y          # build + makepkg + APK, publishes nothing
scripts/release.sh vX.Y.Z -y                    # the real release
```

Run both in the background (APK build takes minutes) and wrap heavy builds with
`systemd-run --user --scope -p MemoryMax=12G`. If the real run fails before pushing, the
script removes the tag and undoes the release commit by itself; fix and rerun.

## 5. Verify (every time)

- `gh release view vX.Y.Z --repo oh-my-oops/vgo --json assets,body` → `fcitx5-vgo-X.Y.Z.tar.gz`
  and `vgo-vX.Y.Z.apk` attached; body is the CHANGELOG section, not an auto one-liner.
- Release also carries one `.deb` per Debian/Ubuntu suite and one `.rpm` per Fedora version.
- Shared repo https://pkg.ohmyoops.org (Cloudflare R2; the script already checks apt):
  `curl -sI https://pkg.ohmyoops.org/arch/x86_64/oh-my-oops.db | grep -i cache-control` → `no-cache`,
  and `curl -s https://pkg.ohmyoops.org/rpm/fedora45/x86_64/repodata/repomd.xml | grep -c fcitx5`.
- The real run reads R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY / R2_ENDPOINT from
  `~/.config/oh-my-oops/r2.env` (chmod 600). Never print, cat, or commit them.
- `curl -s 'https://aur.archlinux.org/rpc/v5/info?arg[]=fcitx5-vgo'` → `Version` is `X.Y.Z-1`.
- Android: the APK asset must be named exactly `vgo-vX.Y.Z.apk` — the in-app updater looks for it.
- The script already checked the downloaded tarball's sha256 and the APK's `versionName`.

## Final report

Short: tag, release URL, APK size, AUR version, and how users update
(`paru -Syu` / `paru -S fcitx5-vgo`; APK from the release page). Offer one follow-up at most
(e.g. install the new APK on the tablet).

## Never

- Never commit `dist/` or APKs to git.
- Never run without the user's yes, and never with `--no-verify` or a forced push.
- Never change the PKGBUILD only on AUR: change `packaging/aur/PKGBUILD` in the repo too.
  A packaging-only fix (same source) is a `pkgrel` bump: edit the AUR clone at
  `~/.cache/vgo-aur/fcitx5-vgo`, regenerate `.SRCINFO` with `makepkg --printsrcinfo`, push
  after the user's yes.

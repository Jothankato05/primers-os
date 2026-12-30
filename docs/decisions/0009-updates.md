# 0009 — Updates for installed PCs: a package and a signed source

- **Status:** accepted (automatic updates chosen by the project owner, 2026-12-30)
- **Date:** 2026-12-30
- **Builds on:** [0001](0001-debootstrap-iso-builder.md), [0004](0004-exam-power-cuts.md),
  [0006](0006-fleet-control.md)

## Context

Up to v1.0.0-rc3 the PRIMERS layer (Lab, Study and Exam Mode, primers-fleet,
Primers ID, Lite Bee, the PRIMERS Brain, the look) is copied into the image.
An installed PC gets Ubuntu's updates but never a PRIMERS one, so an exam or
lab fix means reinstalling every PC. A small team must be able to look after
many schools without visiting each lab.

Nothing holds Ubuntu's background updates back during an exam either: the
exam firewall restricts the candidate's account only.

Hard to undo: an update that breaks a PC reaches every school, and whoever
holds the signing key can change every PC.

## Approaches

| Approach | For | Against |
|---|---|---|
| **A Debian package and a signed source (chosen)** | uses the updater already on each PC; a few MB; signed; one source of truth for the image and for updates | the build's setup steps must become safe to run on a PC in use |
| Replace the whole system image (A/B partitions) | a broken update can't half-apply | about 1.9 GB a time; needs a new disk layout, so a reinstall anyway |
| A home-made update script | quick to write | signing, power cuts and undoing would all be ours to get right |

Who decides: **automatic**, over "staff approve each update", which would
leave many PCs out of date.

## Decisions

| Concern | Decision |
|---|---|
| What updates | One package, `primers-os`, holds the overlay files, the Brain, the knowledge base, the documentation, the brand assets and Lite Bee. The image installs the same package, so an installed PC and an updated PC run the same files. |
| What stays with the image | The installer, the live session, the list of Ubuntu packages, and settings that belong to other packages' files (`/etc/default/grub`, the network, the locale). |
| Setup steps | `/usr/lib/primers/setup` runs after every install or update and may run any number of times. A unit is enabled once, the first time a version brings it, so a unit an administrator switched off stays off. Lab Mode, Exam Mode and pairing are never touched. Artwork is redrawn, and the initramfs rebuilt, only when their inputs change. |
| Settings on each PC | Files in `/etc` that people may edit are conffiles: a changed one is kept and the updater never stops to ask. Program files that live in `/etc` (units, the exam's X session script) always follow the package. |
| Two steps | Suites `pilot` and `stable`. A release goes to `pilot`; promoting it copies the same file, byte for byte, to `stable`. `sudo primers-updates channel pilot` moves a PC to the pilot lab. |
| Never during an exam | The daily download, the daily install and every package change apt makes check first (`/usr/lib/primers/updates-allowed`). `primers-exam start` stops an update in progress cleanly and waits up to two minutes for it; if it can't finish, the exam start says so instead of starting on a half-updated PC. |
| Staff can pause | `sudo primers-updates pause [DAYS]` (7 by default, 30 at most, so a forgotten pause ends by itself) and `resume`; `sudo primers-fleet updates-pause` and `updates-resume` do the lab. |
| Power cut | The updater's journal and the downloaded package survive. A marker written before the first file changes makes `primers-updates-recover.service` finish the update at the next boot, before the login screen. Without the marker that service costs nothing. |
| Trust | The source is signed with the project's own Ed25519 key; the public half ships in the package and is used for this source only. The source may supply `primers-os` and nothing else (apt pin). An unsigned, wrongly signed or changed source is refused by apt. |
| Who holds the key | The project owner makes it with `tools/make-update-key.sh`, keeps a backup, and stores it as a repository secret. A build without the public key works but has no update source, and can't be released. |
| Undoing | The earlier code is released again under a higher version. PCs never go down a version. |
| Seeing it | `primers-updates status`, and a VERSION column in `primers-fleet status` that marks PCs behind the newest one in the lab. |
| Hosting | GitHub Pages of this repository. The address is in the package, so an update can move it. |

## Not included

PCs on rc3 or older have neither the package nor the key: they need one last
reinstall. Moving to a new Ubuntu release, a campus cache and a dashboard are
separate work. The source carries no expiry date, because that would need a
signature every few days; HTTPS and the signature protect it meanwhile.

## Tests

| What | Where |
|---|---|
| Pause, channel, status, waiting for an update, Fleet's commands | unit |
| The package on a clean Ubuntu 22.04: install, a second run changes nothing, edited settings kept, a switched-off unit stays off, a fixed release repairs a broken one | CI (`tests/test-package.sh`) |
| The source: signature, tampering, wrong key, promotion copies the same file, no lower version | CI (`tests/test-update-repo.sh`) |
| An installed PC updates itself from a signed source; a wrongly signed one is refused; an update waits for an exam to end; power cut in the middle | VM (`updates`) |

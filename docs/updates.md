# Updates for installed PCs

From v1.0.0-rc4 a PC with PRIMERS OS keeps itself up to date: PRIMERS OS
itself, Ubuntu's security fixes and Firefox. The design is in
[ADR 0009](decisions/0009-updates.md).

PCs installed from **rc1, rc2 or rc3 can't do this** and need one last
reinstall. Until then, see [the known problem in rc3](releases/v1.0.0-rc3.md#known-problem-found-later-security-updates).

## For the lab

Nothing to do: each PC looks once a day and installs what it finds.

- **Never during an exam.** Downloads and installs wait until it ends. If an
  update is being installed when you start an exam, the start waits up to
  two minutes, then asks you to try again.
- **Never on mobile data** (Data Saver).
- **Your settings stay**: Lab Mode, Fleet pairing, the school's name in the
  privacy notice, services you switched off.
- **After a power cut** the PC finishes the update when it starts again.

| To | Run |
|---|---|
| See the version and what is waiting | `primers-updates status` |
| See every PC's version from the invigilator's PC | `sudo primers-fleet status` |
| Install now | `sudo primers-updates now` |
| Pause this PC (7 days, or up to 30) | `sudo primers-updates pause 14` |
| Pause the whole lab | `sudo primers-fleet updates-pause 14` |
| End the pause | `sudo primers-updates resume`, `sudo primers-fleet updates-resume` |
| Make this PC part of the pilot lab | `sudo primers-updates channel pilot` |

Pause the lab a few days before an exam week, so nothing changes after your
mock exam. A pause ends by itself.

## For the project owner

### First-time setup (once, about 15 minutes)

Every PC installs what this key signs. Whoever has the secret half can change
every PC, and if it is lost no PC can be updated without a reinstall.

1. On your own computer, in a copy of this repository:

   ```bash
   primers-distro/tools/make-update-key.sh ~/primers-update-key
   ```

   It makes `primers-updates.asc` (public) and `primers-updates-PRIVATE.asc`
   (secret). It needs `gpg`: on Ubuntu `sudo apt install gnupg`, on a Mac
   `brew install gnupg`, on Windows use WSL.
2. Copy the secret file to two USB sticks and keep them in different places.
3. On GitHub: **Settings → Secrets and variables → Actions → New repository
   secret**. Name: `UPDATES_KEY`. Value: everything in
   `primers-updates-PRIVATE.asc`.
4. On GitHub: **Settings → Pages → Build and deployment → Source: GitHub
   Actions**.
5. Put the public file in the repository as
   `primers-distro/config/primers-updates.asc`.
6. Delete the secret file from the computer. Never send it to anyone or paste
   it in a chat.

The next release carries the key. A release without it is refused.

### Publish an update

1. Raise `primers-distro/package/VERSION` and merge to `master`. Between
   releases add a number: `1.0.0~rc4+1`, `1.0.0~rc4+2`.
2. Actions tab → **Publish an update for installed PCs** → Run workflow, on
   `master`, channel **pilot**. It builds the package, updates a PC installed
   from the latest released ISO with it in a virtual machine, and offers it to the
   pilot lab only if every check passes.
3. Leave it with the pilot lab for a few days, with a mock exam.
4. Run the workflow again, channel **stable**. Every PC gets the same file
   within about a day.

**Right after releasing a new image**, do steps 2 and 4 for the version in that
image, without raising `VERSION` and before merging anything else. Until the
first one is published the source is empty: PCs still install Ubuntu's security
updates every day, but `sudo apt update` and `sudo primers-updates now` report
an error.

To undo an update, publish the earlier code under a higher version: PCs never
go down a version.

What is published is kept in the branch `updates`. Don't edit it by hand.

### What an update can't do

It changes what PRIMERS OS adds to Ubuntu. New Ubuntu packages work only if the
PC can reach Ubuntu's servers, and disk layout, the installer and moving to a
new Ubuntu release need a new image.

### Changing the key, or if the secret key may have leaked

PCs can move to a new key without a reinstall, as long as you still have the
old one:

1. Make a new key in a new folder with `make-update-key.sh`.
2. Put both public keys in the repository, the new one after the old one:

   ```bash
   cat ~/new-key/primers-updates.asc >> primers-distro/config/primers-updates.asc
   ```

3. Publish an update to pilot, then to stable, still signed with the old key.
   Straight away if the old one leaked.
4. When `sudo primers-fleet status` shows that version on every PC, change
   the secret `UPDATES_KEY` to the new key, remove the old public key from the
   file, and publish another update.

A PC that was off during step 3 and comes back after step 4 needs reinstalling.
A leaked key alone doesn't reach the PCs: they read updates only from this
repository's own address. If someone may also have access to the GitHub
account, secure that first.

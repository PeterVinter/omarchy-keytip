# Changelog

## 1.0.8

Fixes the two Medium findings from the review of 1.0.7 (`add-binding`), each as a class.

- **Class: a recovery copy is durable only when its directory entries are.** `fsync` on a file flushes the file, not the directory entry that names it. Every recovery copy (the displaced save in `latest-edit.lua`, `bindings.lua.before`, `bindings.lua.written`) is now flushed together with its recovery directory, the state directory and every directory above it that the run created (`mkdir -p` can create several levels), up to the first one that already existed. The exchange itself is flushed in the directory of `bindings.lua`. A flush that fails is a failure: nothing is deleted on the strength of a copy that is not on disk, and the displaced save stays where it is.
- **Class: "restored" is true of Hyprland too.** After the file is put back, Keytip reloads Hyprland (three tries, each under the 10 second deadline) and asks `hyprctl binds -j` until the new shortcut is gone. Only that is reported as `restored`. If the reload fails or times out, the shortcut is still live, or Hyprland answers with anything that is not a list of binds, the result is the new `restored-unconfirmed`: the popup says the file was put back but Hyprland did not confirm it, and that the shortcut may stay active until `hyprctl reload`. An answer that is not a list is never read as "not bound".
- Tests (10 new): the new result in four situations (reload fails, reload hangs, shortcut still live, rejected binding whose rollback reload also fails), garbage from `hyprctl binds`, the flush of the displaced save with its directories and of the recovery directory, several new directory levels, and a failing flush that keeps the save. Seven of them fail on 1.0.7; the rest protect behavior that was already there. In the test double `reload-fails` and `hang-reload` now apply to the first reload only (the one that publishes), so the existing roll back tests still test a roll back whose reload works; `*-always` variants cover the new cases. Run against the new script, six of the old 1.0.7 tests fail, all because they expect `restored` when the roll back's own reload also fails; their scenarios are kept in the new suite.
- New text `error.restoredunconfirmed` (English and Swedish). No new capabilities, no new commands, no new network or process use.

## 1.0.7

Fixes the Medium finding from the review of 1.0.6 (`add-binding`): a displaced file is the only copy of a save.

- **Class: every exit after a displacement.** When the atomic exchange hands back a file that is not the one Keytip expected, that file is the only copy of somebody's save (the live file holds Keytip's build). In 1.0.6 only two of the ways out kept it (a failed exchange and running out of rounds); a failed `mktemp`, `cp`, `sync` or builder in the next round ran the cleanup, which deleted it while the stale build stayed live. Now a durable copy is written to `latest-edit.lua` in the run's recovery folder (and flushed) the moment the file arrives, before any step that can fail, and the cleanup refuses to delete a displaced file whose copy is not yet in place. There is no exit path left that skips it. The error names `latest-edit.lua` and the result is `not-restored`, as before.
- Tests (6 new): the next exchange fails after a save was displaced (publishing and rolling back), and `cp`, `mktemp` and `sync` each fail right after the displacement. Four of them fail on 1.0.6; the roll back variants and the loop-exhaustion case already kept the file and pass on both.

## 1.0.6

Fixes the Medium finding from the review of 1.0.5 (`add-binding`): identical bytes are not an identical file.

- **The displaced file is validated as a file, not just as bytes.** 1.0.5 accepted the file the exchange handed back if its bytes matched the copy Keytip had read, so a `chmod`, a `setfacl` or a replacement by another file with the same bytes in the window could be silently reverted. Now the file Keytip reads is described before and after the copy (device, inode, link count, size, modification time to the nanosecond, mode, owner, group, ACL and every extended attribute, which includes an SELinux label), and the file handed back must match that description exactly. If it does not, the change is built again from the displaced file, content and metadata, up to five rounds, and nothing is lost.
- **The new file carries the old file's access settings.** It is made with `cp --preserve=all` and checked to have the same mode, owner, group, ACL and attributes; a default ACL on the folder that would leak onto a new file is removed, and if the settings still differ nothing is published. The same holds for the roll back, which now keeps a mode or ACL change made after the binding was published (1.0.5 put the old settings back together with the old bytes). The content is flushed (`sync`) before it takes the old file's place.
- **Hyprland has a deadline.** `hyprctl binds`, `reload` and `configerrors` run under a 10 second timeout, so a compositor that stalls cannot leave `bindings.lua` changed with the script waiting for ever; a timeout is a failure and rolls back. (The review of Plugin Guard found the same class there: nothing that talks to an outside process may wait without a limit.)
- **When the file keeps changing, the newest content is given back.** If something saves or changes `bindings.lua` in every one of five rounds in a row, 1.0.5 gave up and could leave Keytip's binding in the file with your latest save only in a recovery file (found by running `add-binding` against a script that saved the file every 5 ms). Now it puts the newest content it has seen back, without its own lines, in up to five more rounds, and reports `unchanged` with the message that nothing was added and your latest save is in the file; the roll back gets five more rounds too. Stale lines of its own in the newest content are taken out before every build.
- Needs `getfacl`, `setfacl` and `getfattr` (the `acl` and `attr` packages, installed with coreutils) and `stat`, `timeout` and `sync` from coreutils; the script says which one is missing.
- Tests (15 new): a chmod, an ACL and a same-bytes replacement in the window before publishing and while rolling back, the file keeps its own mode and ACL through a normal change, a default ACL on the folder does not leak, a reload that never answers is cut off and rolled back, and a busy editor (a change that cannot keep up gives the newest content back with every save kept; a few busy saves still end with the binding added; a roll back through many saves removes only its own lines). The test helper now starts every case from a clean folder (it used to leak a file's mode and ACL into the next case). Nine of the new tests fail on 1.0.5; the others pass on both because they guard behavior 1.0.5 already had.

## 1.0.5

Fixes the Medium finding from the review of 1.0.4 (`add-binding`).

- **The helper keeps the exact revision it published.** 1.0.4 appended to `bindings.lua` and then read the live file back to decide what it owned, so a save between the append and that read could be recorded as Keytip's own output, and a later reload failure could put the older backup over that save. `add-binding` now builds the new file beside `bindings.lua` (the content it read plus the binding) and publishes it with the same atomic exchange the restore uses. The exchange hands back the file it replaced; if that is not the content the change was built from, a save slipped in, nothing is lost, and the change is built again from the newer content (up to five rounds). What it published and what it built from are the very files that were swapped, never a copy read back from the live file, so a roll back can tell your save from its own output.
- **Operation-specific recovery files.** Every run keeps its backup in its own folder, `~/.local/state/peter.keytip/change.XXXXXX/bindings.lua.before` (the newest ten are kept), instead of one shared `bindings.lua.before` and `bindings.lua.written`. Runs also take a lock (`flock`, part of util-linux), so two runs can never replace each other's backup or race each other's reload. If a change cannot be placed, the newest content that was not placed is kept as `latest-edit.lua` in that folder and the message names the folder.
- **A save that binds the same key is not overwritten.** If a save during the change already binds the key, the binding is refused, the save is kept, and the result is `unchanged`.
- Tests: a save before the binding is published is kept next to it, and a later roll back keeps it and removes only the binding; two saves in a row are both kept; the backup is exactly the file the change was built from; two runs at once get separate folders and the second one's backup already holds the first one's binding; only the newest ten folders are kept. Eight of the new tests fail on 1.0.4.

## 1.0.4

Fixes the Low finding from the review of 1.0.3 (`add-binding`, `Service.qml`, `i18n/en.json`).

- **A save during the restore can no longer be overwritten.** 1.0.3 compared the file with what it had written and then replaced it, so a save between the two steps was still lost. The restore now builds the new content beside the file and swaps it in with one atomic exchange (`mv --exchange`, coreutils 9.5 or newer). The exchange hands back the file it replaced; if that is not the content the restore was built from, a save slipped in, nothing is lost, and the restore is built again from the newer content (up to five rounds). If the exchange is not available, or five saves in a row get in the way, the restore reports that it did not work instead of guessing.
- **The popup says what really happened.** `add-binding` ends a failed run with `keytip-result: unchanged | restored | not-restored`, and the popup shows a message for each: "bindings.lua is unchanged", "was put back", or "was NOT put back. Remove the lines marked 'added by Keytip'". The fixed text "bindings.lua is unchanged" is gone. If the script says nothing, the popup says only "Check bindings.lua". Swedish texts follow.
- Tests: a save in the window between reading and swapping is kept; two saves in a row are both kept; no temporary files are left; the three results are reported. All five fail on 1.0.3.

## 1.0.3

Fixes the Low finding from the review of 1.0.2 (`add-binding`).

- **A roll back no longer erases an edit saved meanwhile.** When `add-binding` has to undo its change, it checks that `bindings.lua` is still exactly what it wrote. If it is, the backup goes back as before. If the file changed during the reload (an editor saved, another tool wrote), only Keytip's own two lines are removed from the file as it is now. The new content is written next to the file and moved into place, and the result is checked.
- **The message is true.** "bindings.lua restored" is shown only when the restore worked. If it did not, the message says "could NOT restore", names the lines to remove by hand and points to the backup.
- Tests: an edit saved during the reload survives a roll back; a restore that cannot be done is reported as such.

## 1.0.2

Fixes the three Low findings from the review of 1.0.1.

- **The config scan runs in a sandbox.** `scan.lua` still runs your Hyprland Lua config to read the bindings, but the config can no longer start programs (`os.execute`, `io.popen`), write or delete files, or load native modules. The only shell commands that run are the three read-only questions Omarchy's own config asks (dictation backend, cursor theme, the `*.lua` files of a directory); any other command gets an empty answer. Before, a config or module that did work at load time repeated it on every window open (a Superwhisper integration started its shortcut bridge on each scan).
- **A truncated scan is never taken for a complete one.** The scan now ends with `E ok` when it reached the end of the config, and `E partial` when it stopped early (config error, time limit, no `lua`). On an incomplete scan Keytip still shows known shortcuts but offers no new combinations. `add-binding` no longer relies on the scan at all: it asks the running Hyprland (`hyprctl binds`) whether the key is bound, and also checks the file, case-insensitively.
- **`add-binding` no longer reports success it did not verify.** It restores `bindings.lua` if the reload fails, if Hyprland's config errors cannot be read, if they are not empty, or if the new binding is not live in Hyprland afterwards. If Hyprland does not answer at all, it refuses before writing anything. `jq` is now needed (part of Omarchy).
- Tests: `test/scripts.test.sh` runs the sandbox and `add-binding` against a temporary home and a fake `hyprctl`; `test/model.test.js` covers the new `complete` flag.

## 1.0.1

Listing and documentation only; the plugin's behavior is unchanged.

- **A short description.** The manifest description, shown on the marketplace card, is one sentence: "Shows the shortcut for every app you open. No shortcut? Pick a free one and Keytip adds it."
- **A new preview image and a third screenshot.** The preview is now a 1920x1080 poster with the three cards (known shortcut, free suggestions, confirmation) in three Omarchy themes. The gallery has a new `03-shortcut-added.png`. The cards are real captures of the plugin; the confirmation card was triggered with a temporary demo call so that no binding was written.
- **README first screen.** A one-line pitch, the new image, and a short "Why you will want it" list before the details.

## 1.0.0

First release.

- Shows the shortcut that launches an app when its window opens, then fades out.
- Suggests up to three free combinations for apps without a shortcut and adds the chosen one to `~/.config/hypr/bindings.lua`, with a backup and a rollback if Hyprland rejects it.
- Matches Omarchy's launchers: default browser, terminal and editor, web apps, TUIs and `launch-or-focus` bindings.
- Per-app cooldown, once-per-session offers and a permanent "Don't ask for this app".
- English and Swedish.

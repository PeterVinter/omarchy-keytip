#!/bin/bash
# Run: bash test/scripts.test.sh
# Runs scan-binds and add-binding against a temporary HOME and a fake
# hyprctl, so neither the real config nor the real compositor is touched.

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failures=0

check() { # description, condition (0 = pass)
  if (($2 == 0)); then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

# ------------------------------------------------------------- scan-binds

home="$tmp/home"
mkdir -p "$home/.config/hypr" "$tmp/mods"
cat >"$tmp/mods/sidemod.lua" <<LUA
os.execute("touch $tmp/side-require")
return {}
LUA
cat >"$home/.config/hypr/hyprland.lua" <<LUA
package.path = "$tmp/mods/?.lua;" .. package.path
os.execute("touch $tmp/side-execute")
local pipe = io.popen("touch $tmp/side-popen")
if pipe then pipe:close() end
local out = io.open("$tmp/side-write", "w")
if out then out:write("x"); out:close() end
os.remove("$home/.config/hypr/hyprland.lua.keep")
require("sidemod")
hl.bind("SUPER + K", hl.dsp.exec_cmd("kcmd"), { description = "K" })
LUA
touch "$home/.config/hypr/hyprland.lua.keep"

out=$(HOME="$home" XDG_STATE_HOME="$home/state" "$here/scan-binds" 2>/dev/null)
grep -q $'^B\t64\tK\tK\tkcmd$' <<<"$out"; check "scan reads the bind" $?
tail -1 <<<"$out" | grep -qx $'E\tok'; check "complete scan ends with E ok" $?
[[ ! -e $tmp/side-execute ]]; check "os.execute has no effect" $?
[[ ! -e $tmp/side-popen ]]; check "io.popen of an unknown command has no effect" $?
[[ ! -e $tmp/side-write ]]; check "io.open for writing has no effect" $?
[[ ! -e $tmp/side-require ]]; check "a required module cannot run commands" $?
[[ -e $home/.config/hypr/hyprland.lua.keep ]]; check "os.remove has no effect" $?

cat >"$home/.config/hypr/hyprland.lua" <<'LUA'
hl.bind("SUPER + K", hl.dsp.exec_cmd("kcmd"), { description = "K" })
error("config broke")
LUA
out=$(HOME="$home" XDG_STATE_HOME="$home/state" "$here/scan-binds" 2>/dev/null)
grep -q $'^B\t64\tK' <<<"$out"; check "a broken config still yields the binds before the error" $?
tail -1 <<<"$out" | grep -q $'^E\tpartial'; check "a broken config ends with E partial" $?

cat >"$home/.config/hypr/hyprland.lua" <<'LUA'
while true do end
LUA
out=$(HOME="$home" XDG_STATE_HOME="$home/state" "$here/scan-binds" 2>/dev/null)
tail -1 <<<"$out" | grep -q $'^E\tpartial'; check "a config that never ends is reported partial" $?

rm "$home/.config/hypr/hyprland.lua"
out=$(HOME="$home" XDG_STATE_HOME="$home/state" "$here/scan-binds" 2>/dev/null)
tail -1 <<<"$out" | grep -q $'^E\tpartial'; check "no config is reported partial" $?

# ------------------------------------------------------------ add-binding

mkdir -p "$tmp/bin" "$tmp/fake"
cat >"$tmp/bin/hyprctl" <<'SH'
#!/bin/bash
f=$FAKE
case "$1 $2" in
"binds -j") [[ -e $f/down ]] && exit 2; cat "$f/binds.json" ;;
"reload ") n=$(cat "$f/reload-count" 2>/dev/null || echo 0); echo $((n + 1)) >"$f/reload-count"
  # hang-reload / reload-fails act on the first reload only (the one that
  # publishes the binding); the *-always flags act on every reload.
  touch "$f/reloaded"; [[ -e $f/hang-reload-always || ( -e $f/hang-reload && $n == 0 ) ]] && sleep 30; [[ -e $f/slow-reload ]] && sleep 1; [[ -e $f/lock-dir-on-reload ]] && chmod a-w "$XDG_CONFIG_HOME/hypr"
  [[ -e $f/edit-during-reload ]] && printf 'o.bind("SUPER + W", "Edited meanwhile", {})\n' >>"$XDG_CONFIG_HOME/hypr/bindings.lua" && rm -f "$f/edit-during-reload"
  [[ -e $f/reload-fails-always || ( -e $f/reload-fails && $n == 0 ) ]] && exit 1
  if [[ -e $f/after.json ]]; then # live binds follow the file: the new bind is live only while its lines are in it
    [[ -e $f/before.json ]] || cp "$f/binds.json" "$f/before.json"
    if grep -q 'added by Keytip' "$XDG_CONFIG_HOME/hypr/bindings.lua"; then cp "$f/after.json" "$f/binds.json"
    elif [[ -e $f/stay-live ]]; then cp "$f/after.json" "$f/binds.json"
    else cp "$f/before.json" "$f/binds.json"; fi
  fi
  [[ -e $f/garbage-binds && $n -ge 1 ]] && echo '{"error":"x"}' >"$f/binds.json"
  if [[ -e $f/derive-binds ]]; then # live binds follow the file, like the real thing
    grep -o 'SUPER + SHIFT + [A-Z]"' "$XDG_CONFIG_HOME/hypr/bindings.lua" | sed 's/.*+ \(.\)"/\1/' \
      | jq -R '{modmask: 65, key: .}' | jq -s '. + [{modmask: 64, key: "Y"}]' >"$f/binds.json"
  fi
  echo ok ;;
"configerrors ") [[ -e $f/errors-fail ]] && exit 1; [[ -e $f/errors ]] && cat "$f/errors" ;;
esac
exit 0
SH
chmod +x "$tmp/bin/hyprctl"

# A mv that saves an edit into the target right before the atomic swap: the
# window between reading the file and replacing it. "append" flags act on the
# swap that publishes the binding (before the reload), "restore" flags on the
# swap that rolls it back (after the reload).
cat >"$tmp/bin/mv" <<'SH'
#!/bin/bash
if [[ $1 == --exchange ]]; then
  phase=append; [[ -e $FAKE/reloaded ]] && phase=restore
  # A swap that fails after an earlier one slipped a save into the file: the
  # displaced file is then the only copy of that save.
  if [[ -e $FAKE/fail-swap-after-save && -e $FAKE/edited-once-seen ]]; then exit 1; fi
  [[ -e $FAKE/fail-swap-after-save && -e $FAKE/edit-before-$phase-swap ]] && touch "$FAKE/edited-once-seen"
  # Changes that leave the bytes alone: another process changes the mode, the
  # ACL, or replaces the file by another one with the same bytes.
  if [[ -e $FAKE/chmod-before-$phase-swap ]]; then chmod 640 "$3"; rm -f "$FAKE/chmod-before-$phase-swap"; fi
  if [[ -e $FAKE/acl-before-$phase-swap ]]; then setfacl -m u:nobody:r "$3"; rm -f "$FAKE/acl-before-$phase-swap"; fi
  if [[ -e $FAKE/replace-before-$phase-swap ]]; then cp -p "$3" "$3.other" && /usr/bin/mv "$3.other" "$3"; rm -f "$FAKE/replace-before-$phase-swap"; fi
  # A busy editor: every swap finds one more save, as many times as the flag file says.
  if [[ -s $FAKE/edit-many-before-$phase-swap ]]; then
    n=$(cat "$FAKE/edit-many-before-$phase-swap")
    # An editor saves its whole buffer, which holds every save it made so far
    # and knows nothing of what Keytip put in the file.
    [[ -e $FAKE/buffer ]] || cp "$3" "$FAKE/buffer"
    printf 'o.bind("SUPER + ALT + %s", "Busy save %s", {})\n' "$n" "$n" >>"$FAKE/buffer"
    cp "$FAKE/buffer" "$3"
    if ((n > 1)); then echo $((n - 1)) >"$FAKE/edit-many-before-$phase-swap"; else rm -f "$FAKE/edit-many-before-$phase-swap"; fi
  fi
  if [[ -e $FAKE/edit-before-$phase-swap ]]; then
    # An editor writes its whole buffer: the first save's line is always there.
    grep -qF 'Saved in the window' "$3" || printf 'o.bind("SUPER + V", "Saved in the window", {})\n' >>"$3"
    if [[ -e $FAKE/edit-before-$phase-swap-twice && ! -e $FAKE/edited-once ]]; then
      touch "$FAKE/edited-once"
    else
      [[ -e $FAKE/edited-once ]] && printf 'o.bind("SUPER + B", "Saved again", {})\n' >>"$3"
      rm -f "$FAKE/edit-before-$phase-swap"
    fi
  fi
fi
exec /usr/bin/mv "$@"
SH
chmod +x "$tmp/bin/mv"

original=$'o.bind("SUPER + Y", "Yazi", { launch = "yazi" })\n'
run_add() { # keys; env FAKE, XDG_* set by caller
  OUT=$(PATH="$tmp/bin:$PATH" KEYTIP_HYPRCTL_TIMEOUT="${HT:-10}" FAKE="$tmp/fake" XDG_CONFIG_HOME="$tmp/xdg" XDG_STATE_HOME="${SH:-$tmp/state}" \
    "$here/add-binding" "$1" "Test app" "testapp" 2>&1)
}
reset() { # [file content]
  [[ -n $1 ]] && original=$1
  rm -rf "$tmp/state" "$tmp/fake" "$tmp/xdg" && mkdir -p "$tmp/fake" "$tmp/xdg/hypr"
  printf '%s' "$original" >"$tmp/xdg/hypr/bindings.lua"
  echo '[{"modmask":64,"key":"Y"}]' >"$tmp/fake/binds.json"
}
unchanged() { [[ $(cat "$tmp/xdg/hypr/bindings.lua"; echo x) == "${original}x" ]]; }
after_k() { echo '[{"modmask":64,"key":"Y"},{"modmask":65,"key":"K"}]' >"$tmp/fake/after.json"; }

reset; after_k
run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && grep -q 'o.bind("SUPER + SHIFT + K"' "$tmp/xdg/hypr/bindings.lua"; check "adds a free key that becomes active" $?

reset 'o.bind("SUPER + Q", "Close", {})
'; run_add "SUPER + Y"; rc=$?
((rc == 1)) && unchanged; check "refuses a key that is live in Hyprland but not in the file" $?

reset 'o.bind("SUPER + Q", "Close", {})
'; echo '[{"modmask":64,"key":"u"}]' >"$tmp/fake/binds.json"; run_add "SUPER + U"; rc=$?
((rc == 1)) && unchanged; check "key comparison ignores case" $?

reset 'o.bind("SUPER + Z", "x", {})
'; echo '[]' >"$tmp/fake/binds.json"; run_add "SUPER + Z"; rc=$?
((rc == 1)) && unchanged; check "refuses a key that is in the file but not live" $?

reset 'o.bind("SUPER + Y", "Yazi", { launch = "yazi" })
'; touch "$tmp/fake/down"; run_add "SUPER + K"; rc=$?
((rc == 1)) && unchanged; check "refuses when Hyprland does not answer" $?

reset; run_add "SUPER + K"; rc=$?
((rc == 1)) && unchanged; check "rolls back when the new bind never becomes active" $?

reset; after_k; touch "$tmp/fake/reload-fails"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged; check "rolls back when the reload fails" $?

reset; after_k; touch "$tmp/fake/errors-fail"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged; check "rolls back when the config errors cannot be read" $?

reset; after_k; echo "line 3: syntax error" >"$tmp/fake/errors"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged; check "rolls back when Hyprland reports a config error" $?

# An edit saved while Hyprland reloads must survive the roll back.
reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/edit-during-reload"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && grep -q 'Edited meanwhile' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'SUPER + SHIFT + K\|added by Keytip' "$tmp/xdg/hypr/bindings.lua" \
  && grep -q 'bindings.lua restored' <<<"$OUT"; check "a roll back keeps an edit saved during the reload and removes only its own lines" $?

# If the file cannot be put back, the message must not say it was.
reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/lock-dir-on-reload"; run_add "SUPER + SHIFT + K"; rc=$?
chmod u+w "$tmp/xdg/hypr"
((rc == 1)) && grep -q 'could NOT restore' <<<"$OUT" && ! grep -q 'bindings.lua restored' <<<"$OUT"; check "says so when the file could not be put back" $?

# A save in the window between reading the file and swapping it in (the race
# the 1.0.3 review found) must survive too, however many times it happens.
reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/edit-before-restore-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && grep -q 'Saved in the window' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua" \
  && grep -q 'bindings.lua restored' <<<"$OUT"; check "a save between reading and replacing the file is kept" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/edit-before-restore-swap" "$tmp/fake/edit-before-restore-swap-twice"; run_add "SUPER + SHIFT + K"; rc=$?
grep -q 'Saved in the window' "$tmp/xdg/hypr/bindings.lua" && grep -q 'Saved again' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua"; check "two saves in the window are both kept" $?

[[ -z $(ls "$tmp/xdg/hypr" | grep keytip) ]]; check "no temporary files are left beside bindings.lua" $?

# The 1.0.4 review: a save between the helper's read of the file and its
# publication must never be taken for Keytip's own output, and a later
# roll back must not put an older backup over it.
reset; after_k; touch "$tmp/fake/edit-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && grep -q 'Saved in the window' "$tmp/xdg/hypr/bindings.lua" && grep -q 'o.bind("SUPER + SHIFT + K"' "$tmp/xdg/hypr/bindings.lua"; check "a save before the binding is published is kept alongside it" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/edit-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && grep -q 'Saved in the window' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua" \
  && grep -q '^keytip-result: restored$' <<<"$OUT"; check "a roll back after such a save keeps it and removes only the binding" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/edit-before-append-swap" "$tmp/fake/edit-before-append-swap-twice"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && grep -q 'Saved in the window' "$tmp/xdg/hypr/bindings.lua" && grep -q 'Saved again' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua"; check "two saves before the binding is published are both kept" $?

reset; after_k; touch "$tmp/fake/edit-before-append-swap"; run_add "SUPER + SHIFT + K"
b=$(ls -d "$tmp/state/peter.keytip"/change.* | head -1)
grep -q 'Saved in the window' "$b/bindings.lua.before" && ! grep -q 'added by Keytip' "$b/bindings.lua.before"; check "the backup is exactly the file the change was built from" $?
[[ ! -e $b/bindings.lua.written ]]; check "the published copy is not left behind" $?

# A save that already holds the key, landing before the swap: refuse, keep it.
reset; after_k; touch "$tmp/fake/edit-key-before-append-swap"
mv "$tmp/bin/mv" "$tmp/bin/mv.orig"
cat >"$tmp/bin/mv" <<'SH'
#!/bin/bash
if [[ $1 == --exchange && -e $FAKE/edit-key-before-append-swap ]]; then
  printf 'o.bind("SUPER + SHIFT + K", "Added by hand", {})\n' >>"$3"
  rm -f "$FAKE/edit-key-before-append-swap"
fi
exec /usr/bin/mv "$@"
SH
chmod +x "$tmp/bin/mv"
run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && grep -q 'Added by hand' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua" \
  && grep -q '^keytip-result: unchanged$' <<<"$OUT"; check "a save that binds the same key meanwhile is kept and the binding refused" $?
mv "$tmp/bin/mv.orig" "$tmp/bin/mv"

# Two runs at once never share a backup, and the second sees the first's lines.
reset; touch "$tmp/fake/slow-reload" "$tmp/fake/derive-binds"
( run_add "SUPER + SHIFT + K"; echo "$OUT" >"$tmp/out1" ) &
sleep 0.3
run_add "SUPER + SHIFT + L"; rc2=$?; OUT2=$OUT
wait
grep -q 'SUPER + SHIFT + K"' "$tmp/xdg/hypr/bindings.lua" && grep -q 'SUPER + SHIFT + L"' "$tmp/xdg/hypr/bindings.lua" && ((rc2 == 0)); check "two runs at once both add their binding" $?
dirs=$(ls -d "$tmp/state/peter.keytip"/change.* | wc -l)
((dirs == 2)); check "each run keeps its own recovery directory" $?
second=$(grep -l 'SUPER + SHIFT + K"' "$tmp/state/peter.keytip"/change.*/bindings.lua.before | wc -l)
((second == 1)); check "the second run's backup already holds the first run's binding" $?

# Only the newest ten recovery directories are kept.
reset; for i in $(seq 1 12); do mkdir -p "$tmp/state/peter.keytip/change.old$i"; touch -d "2020-01-$(printf %02d $i)" "$tmp/state/peter.keytip/change.old$i"; done
after_k; run_add "SUPER + SHIFT + K"
dirs=$(ls -d "$tmp/state/peter.keytip"/change.* | wc -l)
((dirs == 10)) && [[ -n $(ls -d "$tmp/state/peter.keytip"/change.old12) && ! -e $tmp/state/peter.keytip/change.old1 ]]; check "only the newest ten recovery directories are kept" $?

# The 1.0.5 review: identical bytes are not an identical file. A change of mode,
# ACL or inode in the window must survive the change and the roll back.
mode() { stat -c %a "$tmp/xdg/hypr/bindings.lua"; }
acl_has_nobody() { getfacl -p "$tmp/xdg/hypr/bindings.lua" 2>/dev/null | grep -q '^user:nobody:r--'; }
bound_once() { [[ $(grep -c 'o.bind("SUPER + SHIFT + K"' "$tmp/xdg/hypr/bindings.lua") == 1 ]]; }

reset; after_k; touch "$tmp/fake/chmod-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && [[ $(mode) == 640 ]] && bound_once; check "a chmod before the binding is published is kept" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/chmod-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && [[ $(mode) == 640 ]] && unchanged && grep -q '^keytip-result: restored$' <<<"$OUT"; check "a roll back keeps a chmod made before the binding was published" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/chmod-before-restore-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && [[ $(mode) == 640 ]] && unchanged; check "a roll back keeps a chmod made while it runs (same bytes, other mode)" $?

reset; after_k; touch "$tmp/fake/acl-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && acl_has_nobody && bound_once; check "an ACL set before the binding is published is kept" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/acl-before-restore-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && acl_has_nobody && unchanged; check "a roll back keeps an ACL set while it runs" $?

reset; after_k; touch "$tmp/fake/replace-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && bound_once && [[ $(grep -c 'SUPER + Y' "$tmp/xdg/hypr/bindings.lua") == 1 ]]; check "a replacement by a file with the same bytes before publishing is handled" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/replace-before-restore-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged; check "a roll back survives a replacement by a file with the same bytes" $?

# The file keeps its own mode and ACL through a normal change, and a default ACL
# on the folder does not leak onto it.
reset; after_k; chmod 600 "$tmp/xdg/hypr/bindings.lua"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && [[ $(mode) == 600 ]]; check "a normal change keeps the file's mode" $?

reset; after_k; setfacl -m u:nobody:r "$tmp/xdg/hypr/bindings.lua"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && acl_has_nobody; check "a normal change keeps the file's ACL" $?

reset; after_k; setfacl -d -m u:nobody:rw "$tmp/xdg/hypr"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && ! getfacl -p "$tmp/xdg/hypr/bindings.lua" 2>/dev/null | grep -q '^user:nobody'; check "a default ACL on the folder does not end up on the file" $?

# Hyprland that stalls must not hold the change for ever.
reset; after_k; touch "$tmp/fake/hang-reload"; started=$SECONDS; HT=1 run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && grep -q '^keytip-result: restored$' <<<"$OUT" && ((SECONDS - started < 10)); check "a reload that never answers is cut off and rolled back" $?

# A file that changes on every swap for longer than the change can keep up with:
# the change is given up, and what is left is the newest content without it.
reset; after_k; echo 7 >"$tmp/fake/edit-many-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua" && ! grep -q 'SUPER + SHIFT + K"' "$tmp/xdg/hypr/bindings.lua" \
  && [[ $(grep -c 'Busy save' "$tmp/xdg/hypr/bindings.lua") == 7 ]] && grep -q '^keytip-result: unchanged$' <<<"$OUT"; check "a change that cannot keep up gives back the newest content, every save kept" $?

reset; after_k; echo 3 >"$tmp/fake/edit-many-before-append-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 0)) && bound_once && [[ $(grep -c 'Busy save' "$tmp/xdg/hypr/bindings.lua") == 3 ]]; check "a few busy saves in a row still end with the binding added and every save kept" $?

reset; after_k; touch "$tmp/fake/reload-fails"; echo 8 >"$tmp/fake/edit-many-before-restore-swap"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && ! grep -q 'added by Keytip' "$tmp/xdg/hypr/bindings.lua" && [[ $(grep -c 'Busy save' "$tmp/xdg/hypr/bindings.lua") == 8 ]]; check "a roll back through many busy saves still removes only its own lines" $?

# The caller is told what is true about the file.
reset; after_k; run_add "SUPER + Y"; grep -q '^keytip-result: unchanged$' <<<"$OUT"; check "reports unchanged when refused before writing" $?
reset; after_k; touch "$tmp/fake/reload-fails"; run_add "SUPER + SHIFT + K"; grep -q '^keytip-result: restored$' <<<"$OUT"; check "reports restored after a roll back" $?
reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/lock-dir-on-reload"; run_add "SUPER + SHIFT + K"
chmod u+w "$tmp/xdg/hypr"; grep -q '^keytip-result: not-restored$' <<<"$OUT"; check "reports not-restored when the file could not be put back" $?

# The 1.0.7 review: "restored" must be true of Hyprland too, not only of the file.
reset; after_k; touch "$tmp/fake/reload-fails"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && grep -q '^keytip-result: restored$' <<<"$OUT" && [[ $(cat "$tmp/fake/reload-count") -ge 2 ]] \
  && jq -e 'all(.[]; .modmask != 65)' "$tmp/fake/binds.json" >/dev/null; check "restored means Hyprland reloaded the file and the shortcut is gone" $?

reset; after_k; touch "$tmp/fake/reload-fails-always"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && grep -q '^keytip-result: restored-unconfirmed$' <<<"$OUT" && ! grep -q 'bindings.lua restored' <<<"$OUT" && grep -q 'hyprctl reload' <<<"$OUT"; check "a reload that fails while rolling back is not reported as restored" $?

reset; after_k; touch "$tmp/fake/hang-reload-always"; HT=1 run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && grep -q '^keytip-result: restored-unconfirmed$' <<<"$OUT"; check "a reload that never answers while rolling back is not reported as restored" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/stay-live"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && grep -q '^keytip-result: restored-unconfirmed$' <<<"$OUT"; check "a shortcut that is still live after the roll back is not reported as restored" $?

reset; after_k; echo "line 3: syntax error" >"$tmp/fake/errors"; touch "$tmp/fake/reload-fails-always"; run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && grep -q '^keytip-result: restored-unconfirmed$' <<<"$OUT"; check "a rejected binding whose rollback reload also fails is not reported as restored" $?

# The 1.0.7 review: a recovery copy is durable only after the file AND the
# directories that name it are flushed, and only then may anything be removed.
# A sync that records what it was asked to flush shows the order.
reset; after_k; touch "$tmp/fake/edit-before-append-swap"
cat >"$tmp/bin/sync" <<SH
#!/bin/bash
echo "sync \$*" >>"\$FAKE/ops"
exec $(command -v sync) "\$@"
SH
chmod +x "$tmp/bin/sync"
cat >"$tmp/bin/rm" <<SH
#!/bin/bash
echo "rm \$*" >>"\$FAKE/ops"
exec $(command -v rm) "\$@"
SH
chmod +x "$tmp/bin/rm"
run_add "SUPER + SHIFT + K"; rc=$?
rm -f "$tmp/bin/sync" "$tmp/bin/rm"
b=$(ls -d "$tmp/state/peter.keytip"/change.* | head -1)
# the sync that names latest-edit.lua must also name the recovery directory, the state directory and its parent
syncline=$(grep -n "^sync .*latest-edit.lua" "$tmp/fake/ops" | head -1 | cut -d: -f1)
((rc == 0)) && [[ -n $syncline ]] && sed -n "${syncline}p" "$tmp/fake/ops" | grep -qF "$b " && sed -n "${syncline}p" "$tmp/fake/ops" | grep -qF "$tmp/state/peter.keytip " \
  && sed -n "${syncline}p" "$tmp/fake/ops" | grep -qF "$tmp/state"; check "the displaced save is flushed together with its directory and the directories above it" $?
# the very first recovery directory is flushed too
grep -q "^sync .*$b" "$tmp/fake/ops"; check "the recovery directory itself is flushed" $?

# a flush of the recovery copy that fails keeps the displaced file and stops
reset; after_k; touch "$tmp/fake/edit-before-append-swap"
cat >"$tmp/bin/sync" <<SH
#!/bin/bash
# fail only the flush of the recovery copy of a displaced save
if [[ \$* == *latest-edit* ]]; then exit 1; fi
exec $(command -v sync) "\$@"
SH
chmod +x "$tmp/bin/sync"
run_add "SUPER + SHIFT + K"; rc=$?
rm -f "$tmp/bin/sync"
# the displaced save is then the only copy: it stays beside bindings.lua, and nothing is deleted
((rc == 1)) && grep -q 'Saved in the window' "$tmp"/xdg/hypr/bindings.lua.keytip.* && grep -q 'latest-edit' <<<"$OUT"; check "when the recovery copy cannot be flushed the displaced save is kept, not deleted" $?

# Several new directory levels at once: every one of them is flushed.
reset; after_k
cat >"$tmp/bin/sync" <<SH
#!/bin/bash
echo "sync \$*" >>"\$FAKE/ops"
exec $(command -v sync) "\$@"
SH
chmod +x "$tmp/bin/sync"
SH="$tmp/state/a/b" run_add "SUPER + SHIFT + K"; rc=$?
rm -f "$tmp/bin/sync"
first=$(head -1 "$tmp/fake/ops")
# the sync line is "sync <files> <op> <state> <state parents up to the existing one>"
{ ((rc == 0)); } && [[ " $first " == *" $tmp/state/a/b "* && " $first " == *" $tmp/state/a "* && " $first " == *" $tmp/state "* ]]; check "every newly created directory level is flushed, up to the one that already existed" $?

# Output from Hyprland that is not a list of binds is no answer, never "not bound".
reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/garbage-binds"
run_add "SUPER + SHIFT + K"; rc=$?
((rc == 1)) && unchanged && ! grep -q '^keytip-result: restored$' <<<"$OUT"; check "unexpected output from hyprctl binds is not taken as a confirmation" $?

# The 1.0.6 review: when an exchange hands back a save, that file is the only
# copy of it. No later failure may delete it while the stale build stays live.
reset; after_k; touch "$tmp/fake/edit-before-append-swap" "$tmp/fake/fail-swap-after-save"; run_add "SUPER + SHIFT + K"; rc=$?
b=$(ls -d "$tmp/state/peter.keytip"/change.* | head -1)
((rc == 1)) && grep -q 'Saved in the window' "$b/latest-edit.lua" && grep -q '^keytip-result: not-restored$' <<<"$OUT" && grep -q 'latest-edit.lua' <<<"$OUT"; check "a save displaced by the exchange is kept when the next exchange fails" $?

reset; after_k; touch "$tmp/fake/reload-fails" "$tmp/fake/edit-before-restore-swap" "$tmp/fake/fail-swap-after-save"; run_add "SUPER + SHIFT + K"; rc=$?
b=$(ls -d "$tmp/state/peter.keytip"/change.* | head -1)
((rc == 1)) && grep -q 'Saved in the window' "$b/latest-edit.lua"; check "the same in the roll back: the displaced save is kept when the next exchange fails" $?

# A failing sync, mktemp or cp after the displacement must not lose it either.
for tool in cp mktemp sync; do
  reset; after_k; touch "$tmp/fake/edit-before-append-swap"
  real=$(command -v $tool)
  cat >"$tmp/bin/$tool" <<SH
#!/bin/bash
# fails once the first exchange has run and its displaced file is in place
if [[ -e \$FAKE/edit-before-append-swap-done ]] && [[ ! -e \$FAKE/tool-failed ]] && [[ \$* != *latest-edit* ]]; then touch "\$FAKE/tool-failed"; exit 1; fi
exec $real "\$@"
SH
  chmod +x "$tmp/bin/$tool"
  # mark the displacement moment: the fake mv leaves this file after the first exchange
  mv "$tmp/bin/mv" "$tmp/bin/mv.save"
  cat >"$tmp/bin/mv" <<'SH'
#!/bin/bash
if [[ $1 == --exchange && -e $FAKE/edit-before-append-swap ]]; then
  printf 'o.bind("SUPER + V", "Saved in the window", {})\n' >>"$3"; rm -f "$FAKE/edit-before-append-swap"; touch "$FAKE/edit-before-append-swap-done"
fi
exec /usr/bin/mv "$@"
SH
  chmod +x "$tmp/bin/mv"
  run_add "SUPER + SHIFT + K"; rc=$?
  b=$(ls -d "$tmp/state/peter.keytip"/change.* 2>/dev/null | head -1)
  # either the run still succeeded around the failure, or the save is recoverable; it is never gone
  { grep -q 'Saved in the window' "$tmp/xdg/hypr/bindings.lua" || grep -q 'Saved in the window' "$b/latest-edit.lua" 2>/dev/null; }; check "a failing $tool after the displacement never loses the save" $?
  mv "$tmp/bin/mv.save" "$tmp/bin/mv"; rm -f "$tmp/bin/$tool"
done

echo
((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }

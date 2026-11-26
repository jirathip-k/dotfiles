#!/bin/bash
# Headless Mac setup (owner pick 2026-11-10, "B"): after any restart the Mac logs in by
# itself so launchd agents (drover, shed, cooee) start and external drives mount,
# then the screen locks right away. Trade-off: FileVault off, so whoever holds the Mac
# can read its disk and the saved auto-login password.
#
#   headless-mac.sh            show the current state (default)
#   headless-mac.sh --dry-run  print what `apply` would run
#   headless-mac.sh apply      make the changes; asks for the login password
#   headless-mac.sh apply --reboot   ... then restart so auto-login takes effect
#
# Safe to re-run: each step is skipped when it is already in place. Run it from SSH or
# a terminal; the password prompts come from fdesetup/sysadminctl, never from this file.
set -uo pipefail
USER_NAME=${USER_NAME:-$(id -un)}
AGENT_ID=com.jirathip.lock-at-login
AGENT=$HOME/Library/LaunchAgents/$AGENT_ID.plist
MODE=status REBOOT=0
for a in "$@"; do
  case $a in
    apply) MODE=apply ;;
    --dry-run) MODE=dry ;;
    --reboot) REBOOT=1 ;;
    status) MODE=status ;;
    *) echo "usage: $0 [status|--dry-run|apply [--reboot]]" >&2; exit 2 ;;
  esac
done

fv_on() { fdesetup isactive >/dev/null 2>&1; }
# Auto-login needs both the user setting and /etc/kcpassword (the saved password); the
# setting alone leaves the Mac at the login window.
autologin_user() {
  [ -e /etc/kcpassword ] || { echo "off (no /etc/kcpassword)"; return 1; }
  defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null
}

status() {
  echo "FileVault:        $(fdesetup status | head -1)"
  echo "Auto-login:       $(autologin_user)"
  echo "Screen lock:      $(sysadminctl -screenLock status 2>&1 | sed 's/.*screenLock delay is //' | tail -1)"
  echo "Lock at login:    $([ -f "$AGENT" ] && echo "installed ($AGENT)" || echo "not installed")"
  echo "Restart on power: $(pmset -g | awk '$1 == "autorestart" {print ($2 == 1 ? "on" : "off")}')"
  echo "Desktop session:  $(stat -f %Su /dev/console)"
}

run() {
  if [ "$MODE" = dry ]; then echo "would run: $*"; else echo "+ $*"; "$@"; fi
}

[ "$MODE" = status ] && { status; exit 0; }

# 1. FileVault off. On Apple silicon the disk stays hardware-encrypted; this only drops
#    the password needed at boot, so it finishes in moments.
if fv_on; then
  run sudo fdesetup disable -user "$USER_NAME" || { echo "FileVault disable failed" >&2; exit 1; }
  if [ "$MODE" = apply ]; then
    for _ in $(seq 1 60); do fv_on || break; sleep 5; done
    fv_on && { echo "FileVault is still on: $(fdesetup status | head -1); re-run once it is off" >&2; exit 1; }
  fi
else
  echo "= FileVault already off"
fi

# 2. Auto-login as this user: loginwindow's autoLoginUser plus /etc/kcpassword (the
#    password XORed with Apple's fixed key, padded with NULs to a multiple of 12, at
#    least one), so the login keychain unlocks too. Written here, not by
#    `sysadminctl -autologin set`, which failed with SACSetAutoLoginPassword error:22 on
#    this Mac (macOS 27) even with the right password.
if [ "$(autologin_user)" = "$USER_NAME" ]; then
  echo "= auto-login already $USER_NAME"
elif [ "$MODE" = dry ]; then
  echo "would run: sudo defaults write /Library/Preferences/com.apple.loginwindow autoLoginUser $USER_NAME"
  echo "would write: /etc/kcpassword (root, 0600) from the login password"
else
  read -rsp "Login password for $USER_NAME: " pw; echo
  # Checked through sudo's stdin, so the password never sits in a process's arguments.
  sudo -k
  printf '%s\n' "$pw" | sudo -S -p '' -v 2>/dev/null || { unset pw; echo "wrong password; nothing changed" >&2; exit 1; }
  printf '%s' "$pw" | sudo perl -e '
    local $/; my @p = unpack "C*", <STDIN>;
    my @k = (0x7D,0x89,0x52,0x23,0xD2,0xBC,0xDD,0xEA,0xA3,0xB9,0x1F);
    push @p, 0 for 1 .. 12 - @p % 12;
    my $i = 0; $_ ^= $k[$i++ % @k] for @p;
    umask 077; open my $f, ">", "/etc/kcpassword" or die "kcpassword: $!";
    print $f pack "C*", @p; close $f or die "kcpassword: $!";'
  unset pw
  sudo chown root:wheel /etc/kcpassword && sudo chmod 600 /etc/kcpassword
  sudo defaults write /Library/Preferences/com.apple.loginwindow autoLoginUser "$USER_NAME"
  [ "$(autologin_user)" = "$USER_NAME" ] || { echo "auto-login still not set" >&2; exit 1; }
  echo "+ auto-login set for $USER_NAME"
fi

# 3. Ask for the password the moment the screen sleeps or the screen saver starts.
if sysadminctl -screenLock status 2>&1 | grep -q immediate; then
  echo "= screen lock already immediate"
else
  run sysadminctl -screenLock immediate -password - || echo "screen lock setting failed; set it in System Settings > Lock Screen" >&2
fi

# 4. A login agent that sleeps the display right after login, which locks it (step 3).
#    Locking never stops the agents; it only covers the desktop.
if [ "$MODE" = dry ]; then
  echo "would write: $AGENT (RunAtLoad: sleep 15; pmset displaysleepnow)"
else
  mkdir -p "$(dirname "$AGENT")"
  cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT_ID</string>
  <key>ProgramArguments</key>
  <array><string>/bin/sh</string><string>-c</string><string>sleep 15; /usr/bin/pmset displaysleepnow</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
  plutil -lint "$AGENT" >/dev/null && echo "+ wrote $AGENT"
fi

# 5. Power back on after a power cut.
pmset -g | grep -q 'autorestart *1' && echo "= restart on power already on" || run sudo pmset -a autorestart 1

echo
[ "$MODE" = apply ] && status
if [ "$REBOOT" = 1 ]; then
  run sudo shutdown -r now
elif [ "$MODE" = apply ]; then
  echo "Restart (sudo shutdown -r now) for auto-login to take effect."
fi

MacSDS @VERSION@
================

MacSDS is a Mac app for the Uniden SDS100 and SDS200 scanners.

- Live control over USB (SDS100 and SDS200) or Ethernet (SDS200): see what the scanner
  receives, hold, avoid, step, set the volume and squelch, press keys. An activity log
  records each transmission.
- Listen to the SDS200 on your Mac over the network.
- Update the scanner's database and firmware from Uniden's server, without Sentinel.
  MacSDS backs up the card before every change.

Requirements: macOS 27 or later, on a Mac with Apple silicon.

Not affiliated with Uniden. Uniden, SDS100, SDS200 and Sentinel are Uniden's trademarks.


1. Install
----------

Drag MacSDS to the Applications folder in this window.


2. Open MacSDS the first time
-----------------------------

MacSDS is not notarized by Apple. Thus macOS stops it the first time you open it. You
must allow it one time:

  1. Open MacSDS from Applications. macOS shows "MacSDS" Not Opened.
     Click Done. (Do not click Move to Trash.)
  2. Open System Settings, then Privacy & Security.
  3. Scroll down to Security. Find the line "MacSDS" was blocked to protect your Mac.
     Click Open Anyway.
  4. Enter your Mac password (or use Touch ID) when macOS asks.
  5. macOS asks again. Click Open Anyway.

The Open Anyway button stays for about one hour after step 1. If you do not see it, do
step 1 again.

After this, MacSDS opens normally.

Right-click > Open no longer does this on current macOS. Use the steps above.


3. Questions macOS can ask later
--------------------------------

- "Allow MacSDS to find devices on local networks?": click Allow if you use an SDS200
  on Ethernet. Without it, MacSDS cannot reach the scanner.
  macOS does not always ask. If MacSDS says "macOS does not allow this app on the local
  network", open System Settings, then Privacy & Security, then Local Network. Click +
  at the bottom of the list, select MacSDS in Applications, and turn it on.
- "Do you want the application MacSDS to accept incoming network connections?": click
  Allow. The SDS200 sends its audio to your Mac. Without it, Listen plays nothing.
- A Keychain question about "MacSDS Uniden FTP": click Always Allow. MacSDS keeps the
  login for Uniden's update server in your Keychain.


4. Connect a scanner
--------------------

USB: connect the scanner's USB port to the Mac. If the scanner asks for a USB mode,
select Serial (not Mass Storage). The scanner then shows in Live control.

Ethernet (SDS200 only): connect the scanner to your network, find its IP address in the
scanner's network menu, and type it in Live control. Do not use the scanner on a network
that other people can reach: its control protocol has no password.


5. Update the database or firmware
----------------------------------

Put the scanner's microSD card in the Mac. On the SDS100 you can also use USB Mass
Storage mode. MacSDS shows the card in its sidebar.

- MacSDS needs the login for Uniden's update server. Uniden shares one login for all
  users. Enter it in MacSDS > Settings:
      User name:  homepatrolftp
      Password:   green7Corn
- Every change shows what it will write, and asks first.
- MacSDS backs up the card before every change, in
  ~/Library/Application Support/MacSDS/Backups.
- A firmware update changes the scanner itself, not only the card. Uniden lets you go
  back only to some older versions. Read what MacSDS shows before you continue.
- If the card shows placeholder values (XXXXX), turn the scanner on normally one time.
  Then try again.


6. Command-line tools
---------------------

The folder Command Line Tools has two programs:

- sdscard: the card work of the app, in Terminal: info, favorites, backup, restore,
  db (status, download, apply), fw (status, download, stage).
  Type "sdscard --help" for the full list. sdscard uses the update-server login that the
  app keeps in your Keychain. Without the app, set it in Terminal with:
      security add-generic-password -s "MacSDS Uniden FTP" -a homepatrolftp -w green7Corn
- sdscap: records sessions with a scanner, for reports and tests. Read-only commands
  only.

To install them, open Terminal and type (one line at a time):

  sudo mkdir -p /usr/local/bin
  sudo cp "/Volumes/MacSDS @VERSION@/Command Line Tools/"* /usr/local/bin/
  sudo xattr -d com.apple.quarantine /usr/local/bin/sdscard /usr/local/bin/sdscap

The last line tells macOS that you allow the two tools. If you do not do it, macOS stops
each tool the first time it runs. Then use Open Anyway as in part 2.


7. License
----------

MacSDS is free software under the GNU General Public License, version 3 or later. See the
folder Licenses. The command-line tools use Apple's swift-argument-parser (Apache 2.0).

More from the same station: https://bigjim.tv

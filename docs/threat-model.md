# Threat model and limits

Chaff is built for one main case: someone else has your phone. Everything here
assumes an ordinary Android device that has not been compromised.

## What Chaff protects against

| Situation | What Chaff does |
|---|---|
| The phone is lost or taken while no space is open | Storage holds one fixed-size file with no readable structure |
| The storage is copied and attacked offline | Each passphrase guess costs an Argon2id run with 256 MB of memory. A weak passphrase is still a weak passphrase |
| You are made to open a space | The container holds no list or count of spaces that would contradict you |
| Someone looks through the phone briefly | The container size never changes, the first screen shows one field, and the app-switcher preview is blank |
| Copies left behind by Android | Photos and audio are captured in memory; nothing goes to the gallery, a temporary file or a system backup |

## What Chaff does not protect against

- **An open space.** If the phone is taken while a space is open, there is no
  protection. Leaving the app hides the space at once, but keys stay in memory
  until the session is saved. That took up to about two seconds on a Pixel 6
  and can take longer on slower phones, or while a photo or recording is
  still being finished.
- **A compromised phone.** Root access, a modified system or spyware can read
  the passphrase as you type it.
- **Your keyboard.** The keyboard app sees what you type, including notes.
- **Someone who does not believe you.** You cannot prove that no other space
  exists. Chaff removes the technical evidence, not the pressure.
- **Being noticed.** The app does not hide itself, or the fact that you use it.
- **Repeated copies over time.** Comparing several images of the same container
  reveals some activity. Fixed write amounts reduce this and do not remove it.
- **Measuring free space.** Someone with an open space can fill it until it
  stops accepting data, and estimate how much the rest of the container holds.
  Someone who can run their own code on the unlocked phone may be able to read
  the total occupancy.
- **Traces in flash memory.** Overwritten blocks can survive in the chip.
  Never reveal the passphrase of a destroyed space.
- **Sound.** Playback uses the loudspeaker unless headphones are connected.

## Data loss

Chaff has no recovery, backup or export.

- A forgotten passphrase cannot be reset.
- Uninstalling the app or clearing its data destroys everything.
- A session is saved when you leave the space. If the app is killed first, the
  whole session is lost, including its photos and recordings.
- Creating a space can fail while there is still room.

Two optional features destroy data on purpose:

- **Wipe after ten failed attempts.** It is off by default. Anyone who holds the
  phone can trigger it by entering ten wrong passphrases. Only attempts made
  with an ordinary tap count. Attempts made with a long press, which also
  creates spaces, are not limited. An ordinary space in a copy of the container
  made earlier still opens with its passphrase. Spaces created to burn do not,
  with the same exception as for the duress passphrase below. If the wipe is
  interrupted, the next launch tries to finish it with an empty screen, which
  took more than two minutes on one tablet. Touching the screen during that time
  can make Android offer to close the app. If the app cannot write its own small
  state file, for example because storage is full, the wipe waits until it can,
  and a failed attempt that cannot be saved does not count. If the app cannot
  read or write its state file, earlier mistakes can stay on record even after
  you open a space. What a sudden power loss does to that file has not been
  tested: an older state may come back.
- **Duress passphrase.** It opens an ordinary space and destroys every space
  that was created to burn. Typing it by mistake has the same effect, even if
  the ordinary space then fails to open. It can be undone by someone who holds
  both the phone and a full image of its storage taken beforehand. It can also
  fail. If every attempt to delete the key fails, those spaces survive, and the
  app does not show it. The app tries up to three times, which makes this less
  likely but does not rule it out.

## Evidence

The design has been tested by its author on a small number of devices. It has
not been independently audited. Statistical tests did not separate encrypted
blocks from filler blocks; that is evidence, not a proof.

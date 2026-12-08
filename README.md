# Huawei MateBook D 15 2022 audio fix for Linux

[Русская версия](README.ru.md)

Enable the built-in digital microphone (DMIC) and keep analog audio playback
on the Intel Tiger Lake Huawei MateBook D 15 2022. The installer selects
Linux's Intel AVS driver and uses DSP firmware extracted locally from Huawei's
Windows driver package. It targets Arch Linux and Omarchy with systemd and
mkinitcpio.

## Compatibility

| Identifier | Expected value |
| --- | --- |
| DMI product | `BoDE-WXX9` |
| DMI board | `BoDE-WXX9-PCB-B3` or `BoDE-WXX9-PCB-B4` |
| PCI audio / subsystem | `8086:a0c8` / `152d:1371` |
| HDA codec | Conexant SN6140 (`14f1:1f87`) |

AVS and the DMIC and HDAudio ALSA cards were observed on a B4 running
Omarchy with kernel `7.3.6-15-omarchy` and the earlier configuration.
Akira documents the same approach on B3. The revised installer has not yet
been tested through a cold boot and recording/playback on hardware. Other
MateBook variants, including the similarly named `BOD-WXX9`, are outside
the supported scope. [Akira's technical write-up](https://akiralyu.com/en/posts/linux-matebook-sound-fix/)

## Installation

1. Check the model and current driver with `./matebook-avs-fix.sh --status`.
2. Install the dependencies on Arch. The running kernel needs the
   `snd_soc_avs` module. If you just updated the kernel, boot into the new
   kernel before installing.

   ```bash
   sudo pacman -S --needed 7zip alsa-utils linux-firmware-intel
   ```

3. Download `HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip` for the
   2022 Intel model. Allow about 500 MB of free space in `/tmp` for
   unpacking. [Huawei driver downloads](https://consumer.huawei.com/ru/support/laptops/matebook-d-15-2022/)
4. Extract the firmware as your regular user and pass the printed path to
   the installer. Run the second command only after extraction succeeds.

   ```bash
   ./matebook-avs-fix.sh --prepare-only ~/Downloads/HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip
   sudo ./matebook-avs-fix.sh --install '/tmp/matebook-avs.XXXXXXXX/payload/IntelSST/Fw/dsp_fw_release.bin'
   ```

   Replace the example path with the actual output. If the same firmware is
   already installed, use `sudo ./matebook-avs-fix.sh --install`. A different
   SHA-256 is rejected. The image extracted from the official archive was verified byte for
   byte against the image on the B4 reference machine. If preparation leaves a path after success, you
   can delete its temporary directory after installing.
5. Save your work and run `sudo poweroff`. Power on with the laptop's
   button.

The installer checks for existing `dsp_driver` overrides in modprobe and
the kernel command line. If you previously configured legacy HDA or SOF,
save a copy of that setting and remove the conflicting override before
installing. Reapply your saved setting separately if you want it back
after rollback.

## Verify playback and recording

```bash
./matebook-avs-fix.sh --status
wpctl status
```

Look for `snd_soc_avs`, `DMIC` and `HDAudio`. Check playback separately
through the speakers and headphones. In sound settings select the internal
microphone, then record and play back five seconds:

```bash
recording=$(mktemp --suffix=.wav)
arecord -D plughw:CARD=DMIC,DEV=0 -f S32_LE -r 48000 -c 2 -d 5 "$recording"
aplay "$recording"
rm -- "$recording"
```

If ALSA reports the device busy, use your desktop recorder with the DMIC
source selected. If the DMIC card exists but capture is silent, check
`amixer -c DMIC sget DMIC` and `systemctl status matebook-d15-dmic.service`.
If an ALSA card is missing, inspect the boot log with
`sudo journalctl -b -k -g 'avs|tplg|firmware'`.

## Rollback

```bash
sudo ./matebook-avs-fix.sh --revert
sudo poweroff
```

The installer records its own files in `/var/lib/matebook-d15-avs-fix`.
Rollback removes those files and rebuilds initramfs. Pre-existing identical
files are reused and preserved. If a managed file has been edited, rollback
stops before removing anything. If mkinitcpio fails, resolve the reported
error and retry the same operation.

The older script used `/etc/modprobe.d/huawei-audio.conf`,
`avs-dmic-volume.service` and a per-user `51-avs-labels.conf` for
WirePlumber. Those files are outside the new installer's rollback records.
Keep the old configuration if it already works. Before switching over,
review its settings and disable its volume service if it is enabled.

## How it works

Legacy HDA can drive the analog codec on this hardware. The internal
digital microphone needs the Intel DSP. The AVS driver (`dsp_driver=4`)
provides both paths when it can load the Tiger Lake base firmware and AVS
topologies. The installer adds an ALSA control-device rule that sets DMIC
capture gain to 100% when the card appears. It does not save the full ALSA
mixer state or edit WirePlumber configuration. [Kernel AVS configuration](https://github.com/torvalds/linux/blob/master/sound/soc/intel/Kconfig)

When reporting an issue, include your board, kernel version, driver and
ALSA card list. Remove serial numbers, account names and any other private
information before posting logs.

The script and documentation are available under the [MIT License](LICENSE).
Obtain the Intel DSP firmware separately from Huawei.

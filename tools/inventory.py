import collections
import json
import os
import re
import sys



def image_platforms():
    found = []
    with open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "config/release/image.conf"), encoding="utf-8") as handle:
        for line in handle:
            platform = line.split("#", 1)[0].strip().split("|")[0].upper()
            if platform and platform not in found:
                found.append(platform)
    return found


PLATFORMS = image_platforms()

LIBRARY_RULES = [
    (r"^(c|m|dl|pthread|rt|resolv|nsl|anl|util|mvec|thread_db|nss_(dns|files|compat|hesiod)|BrokenLocale|memusage|pcprofile|SegFault|ld-linux.*|CNS|GB|ISOIR165|JIS|JISX0213|KSC)$", "glibc"),
    (r"^nss_(winbind|wins)$", "samba"),
    (r"^(gcc_s|stdc\+\+|atomic|gomp|ssp|quadmath|asan|ubsan)$", "gcc"),
    (r"^crypt$", "libxcrypt"),
    (r"^SDL2-2\.0$", "sdl2"),
    (r"^SDL2_gfx", "sdl2_gfx"), (r"^SDL2_image", "sdl2_image"), (r"^SDL2_mixer_ext", "sdl2_mixer_ext"),
    (r"^SDL2_mixer", "sdl2_mixer"), (r"^SDL2_net", "sdl2_net"), (r"^SDL2_ttf", "sdl2_ttf"),
    (r"^SDL-1\.2$", "sdl12-compat"), (r"^SDL_gfx$", "sdl_gfx"), (r"^SDL_image", "sdl_image"),
    (r"^SDL_mixer", "sdl_mixer"), (r"^SDL_net", "sdl_net"), (r"^SDL_sound", "sdl_sound"), (r"^SDL_ttf", "sdl_ttf"),
    (r"^(avcodec|avdevice|avfilter|avformat|avutil|avresample|postproc|swresample|swscale)$", "ffmpeg"),
    (r"^(pipewire|spa)(-|$)", "pipewire"), (r"^asound_module_(ctl|pcm)_pipewire$", "pipewire"),
    (r"^wireplumber", "wireplumber"),
    (r"^asound_module_(ctl|pcm)_bluealsa$", "bluez-alsa"),
    (r"^(asound|atopology)$", "alsa-lib"), (r"^tinyalsa$", "tinyalsa"),
    (r"^bluetooth$", "bluez5"),
    (r"^(IMGegl|GLES_CM|PVROCL|PVRScopeServices|VK_IMG|srv_um|usc|ufwriter|glslcompiler|pvrNULL_WSEGL)$", "vendor-powervr"),
    (r"^(mali|MaliOpenCL)$", "vendor-mali"),
    (r"^(rga|rockchip_mpp|rockchip_vpu)$", "vendor-rockchip"),
    (r"^(EGL|GL|GLESv1_CM|GLESv2|gbm|OpenGL|GLX|GLdispatch)$", "gpu-gl"),
    (r"^drm", "libdrm"),
    (r"^(X11|X11-xcb)$", "libx11"), (r"^Xau$", "libxau"), (r"^Xdmcp$", "libxdmcp"), (r"^xcb", "libxcb"),
    (r"^wayland-", "wayland"), (r"^xkbcommon", "libxkbcommon"), (r"^pixman", "pixman"),
    (r"^curl$", "curl"), (r"^(ssl|crypto)$", "openssl"), (r"^z$", "zlib"), (r"^bz2$", "bzip2"),
    (r"^lzma$", "xz"), (r"^zstd$", "zstd"), (r"^lz4$", "lz4"), (r"^lzo2$", "lzo"),
    (r"^png16$", "libpng"), (r"^(jpeg|turbojpeg)$", "libjpeg-turbo"), (r"^tiff", "tiff"),
    (r"^(webp|webpdemux|webpmux|sharpyuv)$", "libwebp"), (r"^gif$", "giflib"), (r"^openjp2$", "openjpeg"),
    (r"^freetype$", "freetype"), (r"^harfbuzz", "harfbuzz"), (r"^fontconfig$", "fontconfig"), (r"^fribidi$", "fribidi"),
    (r"^expat$", "expat"), (r"^(xml2|xml2mod)$", "libxml2"), (r"^(xslt|exslt)$", "libxslt"),
    (r"^(glib|gio|gobject|gmodule|gthread|girepository)-2\.0$", "glib2"), (r"^ffi$", "libffi"),
    (r"^pcre2-", "pcre2"), (r"^pcre(cpp|posix)?$", "pcre"), (r"^icu", "icu"),
    (r"^dbus-1$", "dbus"), (r"^udev$", "udev"), (r"^systemd$", "systemd"),
    (r"^(blkid|mount|fdisk|smartcols|uuid|pylibmount|lastlog2)$", "util-linux"),
    (r"^(ext2fs|e2p|com_err|ss)$", "e2fsprogs"),
    (r"^(ncurses|ncursesw|tinfo|form|formw|menu|menuw|panel|panelw)$", "ncurses"), (r"^(readline|history)$", "readline"),
    (r"^python3", "python3"), (r"^lua$", "lua"), (r"^luajit", "luajit"), (r"^tcl", "tcl"), (r"^expect", "expect"),
    (r"^sqlite3$", "sqlite"), (r"^gnutls", "gnutls"), (r"^(nettle|hogweed)$", "nettle"), (r"^gmp$", "gmp"),
    (r"^tasn1$", "libtasn1"), (r"^unistring$", "libunistring"), (r"^idn2$", "libidn2"), (r"^iconv$", "libiconv"),
    (r"^gcrypt$", "libgcrypt"), (r"^gpg-error$", "libgpg-error"), (r"^assuan$", "libassuan"),
    (r"^nghttp2$", "nghttp2"), (r"^brotli", "brotli"), (r"^usb-1\.0$", "libusb"), (r"^evdev$", "libevdev"),
    (r"^kmod$", "kmod"), (r"^fuse3$", "fuse3"), (r"^ao$", "libao"), (r"^mad$", "libmad"),
    (r"^(mpg123|out123|syn123|output_.*)$", "mpg123"), (r"^ogg$", "libogg"), (r"^vorbis", "libvorbis"),
    (r"^opus$", "opus"), (r"^opusenc$", "libopusenc"), (r"^opus(file|url)$", "opusfile"), (r"^FLAC", "flac"),
    (r"^sndfile$", "libsndfile"), (r"^samplerate$", "libsamplerate"), (r"^speexdsp$", "speexdsp"), (r"^speex$", "speex"),
    (r"^sbc$", "sbc"), (r"^fluidsynth$", "fluidsynth"), (r"^openal$", "openal"), (r"^portaudio$", "portaudio"),
    (r"^modplug$", "libmodplug"), (r"^xmp$", "libxmp"), (r"^WildMidi$", "wildmidi"), (r"^zmusic", "zmusic"),
    (r"^faad$", "faad2"), (r"^mp3lame$", "lame"), (r"^mpeg2", "libmpeg2"), (r"^theora", "libtheora"),
    (r"^vpx$", "libvpx"), (r"^x264$", "x264"), (r"^x265$", "x265"), (r"^openh264$", "openh264"),
    (r"^rtmp$", "rtmpdump"), (r"^ass$", "libass"), (r"^placebo$", "libplacebo"), (r"^(v4l2|v4lconvert)$", "libv4l"),
    (r"^cec$", "libcec"), (r"^p8-platform$", "libplatform"), (r"^Magick", "imagemagick"), (r"^physfs$", "physfs"),
    (r"^enet$", "enet"), (r"^janet$", "janet"), (r"^inih$", "inih"), (r"^yaml", "libyaml"), (r"^archive$", "libarchive"),
    (r"^zip$", "libzip"), (r"^magic$", "file"), (r"^pcap$", "libpcap"), (r"^nl-", "libnl"),
    (r"^(xtables|ip4tc|ip6tc)$", "iptables"), (r"^(bfifo|blackhole|fq_codel|hfsc|htb|ingress|pfifo|plug)$", "iptables"),
    (r"^boost_", "boost"), (r"^avahi-", "avahi"), (r"^asyncns$", "libasyncns"), (r"^pulse", "pulseaudio"),
    (r"^cgroup$", "libcgroup"), (r"^popt$", "popt"), (r"^proc2$", "procps-ng"), (r"^(bsd|md)$", "libbsd"),
    (r"^elf$", "elfutils"), (r"^(bfd|opcodes|ctf|ctf-nobfd|sframe)", "binutils"), (r"^serialport$", "libserialport"),
    (r"^miniupnpc$", "miniupnpc"), (r"^SAASound$", "saasound"), (r"^CAPSImage$", "capsimage"), (r"^daemon$", "libdaemon"),
    (r"^apparmor$", "apparmor"), (r"^lockfile$", "liblockfile"), (r"^havege$", "haveged"),
    (r"^(glslang|SPIRV|shaderc)", "shaderc"), (r"^vulkan$", "vulkan-loader"), (r"^VkLayer_", "vulkan-wsi-layer"),
    (r"^display-info$", "libdisplay-info"), (r"^gst", "gstreamer"), (r"^parted", "parted"), (r"^rsync$", "librsync"),
    (r"^wrap$", "tcp-wrappers"), (r"^dep$", "kmod"), (r"^basic$", "pipewire"), (r"^alsa$", "alsa-lib"),
    (r"^unrar$", "unrar"), (r"^7z$", "p7zip"), (r"^gstcore", "gstreamer"),
]

COMMAND_RULES = [
    (r"^(pipewire.*|pw-.*|spa-.*)$", "pipewire"), (r"^(wireplumber|wpctl|wpexec)$", "wireplumber"),
    (r"^(alsa-info\.sh|alsaconf|alsactl|alsaloop|alsamixer|amixer|aplay|arecord|speaker-test)$", "alsa-utils"),
    (r"^(tinymix|tinyplay)$", "tinyalsa"),
    (r"^(avahi-.*)$", "avahi"), (r"^(bluemoon|bluetoothctl|btattach|btmgmt|hciattach|hciconfig|hcidump|hcitool|hex2hcd|l2ping|l2test|rctest|mpris-proxy|isotest)$", "bluez5"),
    (r"^rtk_hciattach$", "vendor-realtek-bt"),
    (r"^(dbus-.*)$", "dbus"), (r"^(udevadm|udevd)$", "udev"),
    (r"^(agetty|addpart|blkdiscard|blkid|blkpr|blkzone|blockdev|cfdisk|chcpu|choom|col|colcrt|colrm|column|ctrlaltdel|delpart|dmesg|enosys|exch|fadvise|fallocate|fdisk|fincore|findfs|findmnt|flock|fsck|fsfreeze|fstrim|getopt|hexdump|hwclock|ionice|isosize|kill|lastlog2|ldattach|line|look|lsblk|lsclocks|lscpu|lsipc|lsirq|lslocks|lsns|mcookie|mkfs|mkswap|more|mount|mountpoint|namei|partx|pipesz|prlimit|readprofile|rename|renice|resizepart|rev|rfkill|rtcwake|script|scriptlive|scriptreplay|setarch|setpgid|setsid|setterm|sfdisk|swaplabel|swapoff|swapon|taskset|uclampset|umount|uname26|uuidgen|uuidparse|whereis|zramctl|linux32|linux64|wdctl|mesg|wall|write|lsfd)$", "util-linux"),
    (r"^(badblocks|chattr|compile_et|debugfs|dumpe2fs|e2freefrag|e2fsck|e2image|e2label|e2mmpstatus|e2undo|e4crypt|filefrag|fsck\.ext[234]|logsave|lsattr|mk_cmds|mke2fs|mkfs\.ext[234]|mklost\+found|resize2fs|tune2fs)$", "e2fsprogs"),
    (r"^(dosfsck|dosfslabel|fatlabel|fsck\.fat|fsck\.msdos|fsck\.vfat|mkdosfs|mkfs\.fat|mkfs\.msdos|mkfs\.vfat)$", "dosfstools"),
    (r"^(dump\.exfat|exfat2img|fsck\.exfat|mkfs\.exfat|tune\.exfat|exfatlabel)$", "exfatprogs"),
    (r"^(dumpexfat|exfatattrib|exfatfsck|mkexfatfs|mount\.exfat|mount\.exfat-fuse)$", "fuse-exfat"),
    (r"^(fusermount3|mount\.fuse3)$", "fuse3"),
    (r"^(iptables.*|ip6tables.*|xtables-legacy-multi)$", "iptables"),
    (r"^(iw)$", "iw"), (r"^(iwconfig|iwgetid|iwlist|iwpriv|iwspy|ifrename)$", "wireless-tools"),
    (r"^(wpa_cli|wpa_passphrase|wpa_supplicant)$", "wpa_supplicant"), (r"^dhcpcd$", "dhcpcd"), (r"^dnsmasq$", "dnsmasq"),
    (r"^(ntpd|ntpdate|ntpdc|ntpq|ntptime|tickadj)$", "ntp"), (r"^(ifdown|ifquery|ifup)$", "ifupdown"),
    (r"^(ssh|ssh-.*|scp|sftp|sftp-server|sshd|sshd-session)$", "openssh"), (r"^(curl)$", "curl"), (r"^wget$", "wget"),
    (r"^(rsync|rsync-ssl)$", "rsync"), (r"^rdiff$", "librsync"), (r"^openssl$", "openssl"),
    (r"^(ffmpeg|ffplay|ffprobe)$", "ffmpeg"), (r"^mpv$", "mpv"), (r"^(mpg123|out123)$", "mpg123"), (r"^lame$", "lame"),
    (r"^(flac|metaflac)$", "flac"), (r"^(oggenc|oggdec|ogginfo|ogg123)$", "vorbis-tools"), (r"^opusenc$", "opus-tools"),
    (r"^fluidsynth$", "fluidsynth"), (r"^faad$", "faad2"), (r"^mpeg2dec$", "libmpeg2"), (r"^plplay$", "libplacebo"),
    (r"^(animate|compare|composite|conjure|convert|display|identify|import|magick|magick-script|mogrify|montage|stream)$", "imagemagick"),
    (r"^(cwebp|dwebp)$", "libwebp"), (r"^pngquant$", "pngquant"), (r"^fbgrab$", "fbgrab"), (r"^fbv$", "fbv"),
    (r"^(fc-.*)$", "fontconfig"), (r"^fribidi$", "fribidi"),
    (r"^(evemu-.*)$", "evemu"), (r"^(evtest)$", "evtest"), (r"^(evdev-joystick|ff-rumble|fftest)$", "linuxconsoletools"),
    (r"^(bash)$", "bash"), (r"^(nano)$", "nano"), (r"^(vim|vi|view|vimdiff|rview|rvim|ex|xxd)$", "vim"),
    (r"^(htop)$", "htop"), (r"^btop$", "btop"), (r"^ncdu$", "ncdu"), (r"^(ranger|rifle)$", "ranger"), (r"^tree$", "tree"),
    (r"^jq$", "jq"), (r"^dust$", "dust"), (r"^neofetch$", "neofetch"), (r"^file$", "file"),
    (r"^(python.*|smtpd\.py\.11|event_rpcgen\.py)$", "python3"), (r"^(lua|luac)$", "lua"), (r"^luajit$", "luajit"),
    (r"^(expect.*)$", "expect"), (r"^janet$", "janet"), (r"^sqlite3$", "sqlite"),
    (r"^(captoinfo|clear|infocmp|infotocap|reset|tabs|tic|toe|tput|tset)$", "ncurses"),
    (r"^(ar|as|ld|nm|objdump|ranlib|readelf|size|strings|strip)$", "binutils"),
    (r"^(ldconfig|ldd|getconf|locale|libiconv)$", "glibc"),
    (r"^(bzip2|bunzip2|bzcat|bzcmp|bzdiff|bzegrep|bzfgrep|bzgrep|bzip2recover|bzless|bzmore)$", "bzip2"),
    (r"^(xz|unxz|xzcat|xzcmp|xzdec|xzdiff|xzegrep|xzfgrep|xzgrep|xzless|xzmore|lzcat|lzcmp|lzdiff|lzegrep|lzfgrep|lzgrep|lzless|lzma|lzmadec|lzmainfo|lzmore|unlzma)$", "xz"),
    (r"^(gzip|gunzip|gzexe|uncompress|zcat|zcmp|zdiff|zegrep|zfgrep|zforce|zgrep|zless|zmore|znew)$", "gzip"),
    (r"^(zstd|zstdcat|zstdgrep|zstdless|zstdmt|unzstd)$", "zstd"), (r"^(lz4|lz4c|lz4cat|unlz4)$", "lz4"),
    (r"^lzip$", "lzip"), (r"^lzop$", "lzop"), (r"^brotli$", "brotli"),
    (r"^(zip|zipcloak|zipnote|zipsplit)$", "zip"), (r"^unzip$", "unzip"), (r"^bsdunzip$", "libarchive"),
    (r"^(7z|7zr|7z\.so)$", "p7zip"), (r"^unrar$", "unrar"),
    (r"^(mksquashfs|unsquashfs|sqfscat|sqfstar)$", "squashfs-tools"),
    (r"^(parted|partprobe)$", "parted"), (r"^sgdisk$", "gptfdisk"), (r"^mmc$", "mmc-utils"),
    (r"^(depmod|insmod|kmod|lsmod|modinfo|modprobe|rmmod)$", "kmod"),
    (r"^(dos2unix|unix2dos|mac2unix|unix2mac)$", "dos2unix"), (r"^(vmstat|pidof|uptime|free|pgrep|pkill|ps|top|w|watch|slabtop|tload|pmap|pwdx|sysctl)$", "procps-ng"),
    (r"^(grep|egrep|fgrep)$", "grep"), (r"^sed$", "sed"), (r"^patch$", "patch"), (r"^time$", "time"),
    (r"^(start-stop-daemon)$", "dpkg-start-stop-daemon"), (r"^(lockfile-.*|dotlockfile|mail-lock|mail-touchlock|mail-unlock)$", "liblockfile"),
    (r"^haveged$", "haveged"), (r"^cpulimit$", "cpulimit"), (r"^macchanger$", "macchanger"), (r"^darkhttpd$", "darkhttpd"),
    (r"^(input-event-daemon)$", "input-event-daemon"), (r"^umtprd$", "umtprd"), (r"^adbd$", "android-tools"),
    (r"^(rtc|rtc-range|rtc-sync)$", "rtc-tools"), (r"^pyCecClient$", "libcec"), (r"^(gst-.*)$", "gstreamer"),
    (r"^(gio)$", "glib2"), (r"^(xml|xmllint)$", "libxml2"), (r"^wayland-scanner$", "wayland"), (r"^sdl-config$", "sdl12-compat"),
    (r"^(fbset)$", "fbset"), (r"^fbterm$", "fbterm"), (r"^di-edid-decode$", "libdisplay-info"),
    (r"^(init|halt|poweroff|reboot|shutdown|killall5|busybox)$", "busybox"),
    (r"^pvrsrvctl$", "vendor-powervr"), (r"^(trimui_inputd_brick|trimui_inputd_smart_pro)$", "vendor-trimui"),
    (r"^(retroarch|retroarch-cg2glsl)$", "retroarch"), (r"^OpenBOR7530$", "openbor"),
    (r"^(batteryplus|gpu-boost|idlewatcher|setalpha|fb-flush|uinput_joystick|hp-detect\.sh|external-ip\.sh)$", "mustardos-tools"),
    (r"^(abxtest|qpaeq)$", "pulseaudio"), (r"^(fftw-wisdom-to-conf)$", "fftw"),
]

PATH_RULES = [
    (r"^/usr/lib/libmali", "vendor-mali"),
    (r"^/usr/lib/(libnotosans_.*|libmux.*|libui|liblookup)\.so$", "mustardos-legacy"),
    (r"^/usr/libexec/bluetooth", "bluez5"), (r"^/usr/share/tcltk", "tcl"), (r"^/usr/share/macchanger", "macchanger"),
    (r"^/usr/share/openal", "openal"), (r"^/usr/lib/(ossl-modules|engines-)", "openssl"), (r"^/usr/bin/Codecs", "p7zip"),
    (r"^/usr/lib/libretro", "batocera-leftover"), (r"^/usr/aarch64-buildroot-linux-gnu", "binutils"),
    (r"^/usr/share/metainfo", "docs"), (r"^/usr/lib/firmware", "firmware"),
    (r"^/opt/zulu", "zulu-jdk"), (r"^/lib/modules", "kernel-modules"), (r"^/lib/firmware", "firmware"),
    (r"^/usr/lib/python3", "python3"), (r"^/usr/lib32/python3", "python3"), (r"^/usr/share/alsa", "alsa-lib"),
    (r"^/usr/share/alsa-card-profile", "pipewire"), (r"^/usr/share/pipewire", "pipewire"), (r"^/usr/lib/(spa|pipewire)-0", "pipewire"),
    (r"^/usr/share/wireplumber", "wireplumber"), (r"^/usr/lib/wireplumber", "wireplumber"),
    (r"^/usr/share/vim", "vim"), (r"^/usr/share/terminfo", "ncurses"), (r"^/usr/share/zoneinfo", "tzdata"),
    (r"^/usr/share/fonts", "fonts"), (r"^/usr/share/X11", "libx11"), (r"^/usr/share/hwdata", "hwdata"),
    (r"^/usr/share/(misc/magic|file)", "file"), (r"^/usr/lib/gconv", "glibc"), (r"^/usr/share/i18n", "glibc"),
    (r"^/usr/lib/locale", "glibc"), (r"^/usr/lib32/locale", "glibc"), (r"^/usr/lib32/gconv", "glibc"),
    (r"^/usr/share/(ImageMagick|doc/ImageMagick)", "imagemagick"), (r"^/usr/lib/ImageMagick", "imagemagick"),
    (r"^/etc/ssl|^/usr/share/ca-certificates", "ca-certificates"), (r"^/usr/share/dbus-1|^/etc/dbus-1", "dbus"),
    (r"^/(usr/)?lib/udev", "udev"), (r"^/etc/udev", "udev"), (r"^/usr/share/bluetooth|^/etc/bluetooth", "bluez5"),
    (r"^/usr/lib/gstreamer", "gstreamer"), (r"^/usr/share/glib-2\.0", "glib2"), (r"^/usr/lib/gio", "glib2"),
    (r"^/usr/lib/lua|^/usr/share/lua", "lua"), (r"^/usr/share/luajit", "luajit"), (r"^/usr/lib/tcl|^/usr/lib/expect", "expect"),
    (r"^/usr/share/(mpv|doc/mpv)", "mpv"), (r"^/usr/share/(fontconfig)|^/etc/fonts", "fontconfig"),
    (r"^/usr/share/(sounds|soundfonts)", "soundfonts"), (r"^/usr/share/(retroarch|libretro)", "retroarch"),
    (r"^/usr/share/(icu)", "icu"), (r"^/usr/share/(nano)", "nano"), (r"^/usr/share/(htop|btop)", "htop"),
    (r"^/usr/lib/(xtables|iptables)", "iptables"), (r"^/usr/share/ranger|^/usr/lib/python.*/ranger", "ranger"),
    (r"^/usr/share/(libdrm)", "libdrm"), (r"^/usr/share/(vulkan|egl|glvnd)", "gpu-gl"), (r"^/usr/lib32/", "lib32-other"),
    (r"^/lib32/", "lib32-other"), (r"^/usr/share/(zsh|bash-completion|fish|man|info|doc|gtk-doc|locale)", "docs"),
    (r"^/etc/", "etc"),
]

CATEGORIES = {
    "vendor": {"vendor-powervr", "vendor-mali", "vendor-rockchip", "vendor-realtek-bt", "vendor-trimui", "gpu-gl", "firmware", "kernel-modules"},
    "mustardos": {"mustardos-tools", "retroarch", "openbor", "zulu-jdk"},
    "developer": {"binutils", "elfutils", "expect", "tcl", "wayland-scanner"},
    "remove": {"systemd", "apparmor", "pulseaudio", "samba", "mustardos-legacy", "batocera-leftover", "docs"},
}


def classify(rules, name):
    for pattern, package in rules:
        if re.search(pattern, name):
            return package
    return None


def stem(soname):
    return re.sub(r"^lib", "", re.sub(r"\.so.*$", "", soname))


def library_version(path, soname):
    name = os.path.basename(path)
    match = re.search(r"\.so\.([0-9][0-9.]*)$", name)
    return match.group(1) if match and name != soname else ""


def main():
    data_dir, out_dir = sys.argv[1], sys.argv[2]
    packages = collections.defaultdict(lambda: {"platforms": collections.defaultdict(lambda: {"size": 0, "files": 0, "versions": set()}), "libs": set(), "cmds": set()})
    unmapped = collections.defaultdict(lambda: collections.defaultdict(int))
    owners = collections.defaultdict(list)

    for platform in PLATFORMS:
        items = json.load(open(os.path.join(data_dir, f"{platform}.json")))
        for item in items:
            path = item["path"]
            if item["type"] == "link":
                continue
            base = os.path.basename(path)
            package = None
            if "soname" in item:
                package = classify(LIBRARY_RULES, stem(item["soname"]))
                if package:
                    packages[package]["libs"].add(item["soname"])
                    version = library_version(path, item["soname"])
                    if version:
                        packages[package]["platforms"][platform]["versions"].add(f"{item['soname']}={version}")
            if not package and os.path.dirname(path) in ("/bin", "/sbin", "/usr/bin", "/usr/sbin", "/usr/libexec"):
                package = classify(COMMAND_RULES, base)
                if package:
                    packages[package]["cmds"].add(base)
            if not package:
                package = classify(PATH_RULES, path)
            if not package and item.get("elf"):
                package = classify(COMMAND_RULES, base)
            if not package:
                unmapped[platform][os.path.dirname(path)] += item.get("size", 0)
                continue
            owners[platform].append((path, package))
            entry = packages[package]["platforms"][platform]
            entry["size"] += item.get("size", 0)
            entry["files"] += 1

    def category(name):
        for label, members in CATEGORIES.items():
            if name in members:
                return label
        return "base"

    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "packages.tsv"), "w") as handle:
        handle.write("package\tcategory\t" + "\t".join(f"{p}_kib" for p in PLATFORMS) + "\tlibraries\tcommands\tversions\n")
        for name in sorted(packages):
            info = packages[name]
            sizes = [str(info["platforms"][p]["size"] // 1024) if p in info["platforms"] else "-" for p in PLATFORMS]
            versions = "; ".join(f"{p}: {', '.join(sorted(info['platforms'][p]['versions']))}" for p in PLATFORMS if p in info["platforms"] and info["platforms"][p]["versions"])
            handle.write(f"{name}\t{category(name)}\t" + "\t".join(sizes) + f"\t{' '.join(sorted(info['libs']))}\t{' '.join(sorted(info['cmds']))}\t{versions}\n")

    with open(os.path.join(out_dir, "unmapped.tsv"), "w") as handle:
        handle.write("platform\tfolder\tkib\n")
        for platform in PLATFORMS:
            for folder, size in sorted(unmapped[platform].items(), key=lambda kv: -kv[1]):
                handle.write(f"{platform}\t{folder}\t{size // 1024}\n")

    if len(sys.argv) > 3:
        files_dir = sys.argv[3]
        os.makedirs(files_dir, exist_ok=True)
        for platform in PLATFORMS:
            with open(os.path.join(files_dir, f"{platform.lower()}.tsv"), "w") as handle:
                for path, package in sorted(owners[platform]):
                    handle.write(f"{package}\t{category(package)}\t{path}\n")

    totals = {p: sum(packages[n]["platforms"][p]["size"] for n in packages if p in packages[n]["platforms"]) for p in PLATFORMS}
    left = {p: sum(unmapped[p].values()) for p in PLATFORMS}
    print("packages:", len(packages))
    for p in PLATFORMS:
        print(f"{p}: mapped {totals[p] // 1048576}MiB, unmapped {left[p] // 1048576}MiB")


main()

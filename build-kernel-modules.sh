#!/bin/bash
# Build out-of-tree GKI kernel modules (cfg80211, mac80211, virt_wifi, rtw89, btusb/btrtl/btintel)
# and stage signed mica modules + firmware for the Realtek RTL8851BU USB Wi-Fi/Bluetooth adapter.
# Requires Docker (for a case-sensitive Linux build volume `gbos-kernel`).
# Output: $WORK/kernel/out/{modules,signed,firmware}
. "$(dirname "$0")/lib.sh"

need docker "Docker Desktop or OrbStack"
need brew "https://brew.sh"
need dump.erofs "brew install erofs-utils"

KDIR="$WORK/kernel"
OUT="$KDIR/out"
KSRC_COMMIT="08dd7534bf440945cf2b5f83876eb22a42375adb"
KCI_BUILD="16287118"
RTW89_REPO="https://github.com/morrownr/rtw89.git"
RTW89_COMMIT="f2ce66e"

KERNEL_TAR_URL="https://android.googlesource.com/kernel/common/+archive/${KSRC_COMMIT}.tar.gz"
KERNEL_TAR_SHA256="357f4369be4bdc53b68c50e19430f304c6bbd31a73735abd570dbc6b6b006b1c"
MOD_SYMVERS_URL="https://ci.android.com/builds/submitted/${KCI_BUILD}/kernel_aarch64/latest/raw/Module.symvers"
MOD_SYMVERS_SHA256="57dff1340bf3cc6733dc020adea199d6344e76e7b073a5b1f6258f488ec5e324"
VMLINUX_SYMVERS_URL="https://ci.android.com/builds/submitted/${KCI_BUILD}/kernel_aarch64/latest/raw/vmlinux.symvers"
VMLINUX_SYMVERS_SHA256="dc603e606735f7472b3a7c71d0ab1eb12ca638ad8f0a3a318a7dd3e0ba6711bb"
RTW_FW_URL="https://raw.githubusercontent.com/morrownr/rtw89/${RTW89_COMMIT}/fw/rtw8851b_fw-1.bin"
RTW_FW_SHA256="1c4ccb5fa06bf5649146025e95993db66876a1fbc0bd766ec05686587f69c1b7"
BT_FW_URL="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/rtl_bt/rtl8851bu_fw.bin"
BT_FW_SHA256="7fcf88c00b2548a5ff157102a35722db5e4be655dab1ce8d9bddb6df85f88f24"

MICA_RAW="$WORK/googlebook/mica-recovery.raw"
KERNEL_IMAGE="$WORK/image/kernel.Image"
[ -f "$MICA_RAW" ] || die "missing $MICA_RAW (run ./fetch.sh)"
[ -f "$KERNEL_IMAGE" ] || die "missing $KERNEL_IMAGE (run ./build-image.sh)"

say "Fetching kernel sources, symvers and firmware"
mkdir -p "$KDIR" "$OUT/modules" "$OUT/signed" "$OUT/firmware/rtw89" "$OUT/firmware/rtl_bt"
fetch_big "$KERNEL_TAR_URL" "$KDIR/common-08dd7534bf44.tar.gz" "$KERNEL_TAR_SHA256"
fetch "$MOD_SYMVERS_URL" "$KDIR/kernel_aarch64_Module.symvers" "$MOD_SYMVERS_SHA256"
fetch "$VMLINUX_SYMVERS_URL" "$KDIR/vmlinux.symvers" "$VMLINUX_SYMVERS_SHA256"
fetch "$RTW_FW_URL" "$OUT/firmware/rtw89/rtw8851b_fw-1.bin" "$RTW_FW_SHA256"
fetch "$BT_FW_URL" "$OUT/firmware/rtl_bt/rtl8851bu_fw.bin" "$BT_FW_SHA256"

say "Extracting signed GKI modules from mica system_dlkm"
for m in bluetooth.ko btbcm.ko libarc4.ko; do
  dump.erofs --offset=8188329984 --path="/lib/modules/$m" --cat "$MICA_RAW" > "$OUT/signed/$m.tmp"
  mv "$OUT/signed/$m.tmp" "$OUT/signed/$m"
done

say "Preparing rtw89 backport ($RTW89_COMMIT)"
RTW89_SRC="$WORK/src/rtw89"
checkout "$RTW89_REPO" "$RTW89_COMMIT" "$RTW89_SRC"
# The GKI kernel lacks CONFIG_RTW89_LEDS_MC / multicolor LED exports.
git -C "$RTW89_SRC" checkout -q -- Makefile
sed -i '' -e 's/-DCONFIG_RTW89_LEDS_MC//g' -e 's/led_mc\.o//g' "$RTW89_SRC/Makefile"

say "Building Docker image gbos-kbuild:1"
docker build -q -t gbos-kbuild:1 "$ROOT/kernel" >/dev/null
docker volume inspect gbos-kernel >/dev/null 2>&1 || docker volume create gbos-kernel >/dev/null

say "Building GKI kernel modules inside Docker"
docker run --rm \
  -v gbos-kernel:/k \
  -v "$KDIR:/in:ro" \
  -v "$RTW89_SRC:/rtw89-src:ro" \
  -v "$KERNEL_IMAGE:/kernel.Image:ro" \
  -v "$OUT/modules:/out" \
  gbos-kbuild:1 bash -euo pipefail -c '
    if [ ! -f /k/src/Makefile ]; then
      mkdir -p /k/src
      tar -xzf /in/common-08dd7534bf44.tar.gz -C /k/src
    fi
    cd /k/src
    cp /in/kernel_aarch64_Module.symvers /k/src/Module.symvers
    if [ ! -f /k/real.config ]; then
      /k/src/scripts/extract-ikconfig /kernel.Image > /k/real.config
    fi
    if [ ! -f /k/src/protected_module_names_list ]; then
      python3 -c "
import pathlib, re
text = pathlib.Path(\"/k/src/modules.bzl\").read_text()
m = re.search(r\"_COMMON_GKI_MODULES_LIST\\s*=\\s*\\[(.*?)\\]\", text, re.S)
names = re.findall(r\"\\\"([^\\\"]+)\\\"\", m.group(1)) if m else []
pathlib.Path(\"/k/src/protected_module_names_list\").write_text(\"\\n\".join(names) + (\"\\n\" if names else \"\"))
"
    fi

    cp /k/real.config .config
    scripts/config \
      --module CFG80211 \
      --module MAC80211 \
      --module BT_HCIBTUSB \
      --module BT_RTL \
      --module VIRT_WIFI \
      --enable MAC80211_RC_MINSTREL \
      --enable NL80211_TESTMODE \
      --enable CFG80211_CERTIFICATION_ONUS \
      --enable CFG80211_REG_CELLULAR_HINTS \
      --enable BT_HCIBTUSB_RTL \
      --enable CFI_ICALL_NORMALIZE_INTEGERS \
      --enable EXT_GROUP_SCHED \
      --enable DEBUG_INFO_BTF \
      --enable DEBUG_INFO_BTF_MODULES \
      --enable SCHED_CLASS_EXT \
      --enable MODULE_ALLOW_BTF_MISMATCH \
      --enable PROBE_EVENTS_BTF_ARGS

    M="make -s ARCH=arm64 LLVM=1 -j$(nproc)"
    $M olddefconfig modules_prepare
    $M M=net/wireless modules
    $M M=net/mac80211 KBUILD_EXTRA_SYMBOLS=/k/src/net/wireless/Module.symvers modules
    $M M=drivers/net/wireless/virtual KBUILD_EXTRA_SYMBOLS=/k/src/net/wireless/Module.symvers modules

    rm -rf /k/rtw89 && cp -a /rtw89-src /k/rtw89
    $M -C /k/src M=/k/rtw89 \
      KBUILD_EXTRA_SYMBOLS="/k/src/net/wireless/Module.symvers /k/src/net/mac80211/Module.symvers" \
      modules

    rm -rf /k/bt && mkdir -p /k/bt
    cp /k/src/drivers/bluetooth/{btusb.c,btrtl.c,btrtl.h,btintel.c,btintel.h,btbcm.h,btmtk.h} /k/bt/
    printf "obj-m += btusb.o btrtl.o btintel.o\nccflags-y += -DCONFIG_BT_HCIBTUSB_RTL=1\n" > /k/bt/Makefile
    $M -C /k/src M=/k/bt modules

    for ko in \
      /k/src/net/wireless/cfg80211.ko \
      /k/src/net/mac80211/mac80211.ko \
      /k/src/drivers/net/wireless/virtual/virt_wifi.ko \
      /k/rtw89/rtw89_core_git.ko \
      /k/rtw89/rtw89_usb_git.ko \
      /k/rtw89/rtw89_8851b_git.ko \
      /k/rtw89/rtw89_8851bu_git.ko \
      /k/bt/btusb.ko \
      /k/bt/btrtl.ko \
      /k/bt/btintel.ko; do
      llvm-strip --strip-debug "$ko" -o "/out/$(basename "$ko")"
    done
  '

say "Kernel modules ready in $OUT"
ls -lh "$OUT/modules" "$OUT/signed"

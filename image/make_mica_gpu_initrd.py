#!/usr/bin/env python3
"""Build the VM ramdisk: the original ramdisks, the original signed virtio-pci and virtio-console
modules, and Cuttlefish's virtio GPU, input and block modules, its DMA-heap module, and the
Wi-Fi stack virt_wifi needs (rfkill, cfg80211, virt_wifi; see guest_wifi.sh). Modules load here,
at first stage: once Android is up, this kernel takes no more."""
from pathlib import Path
import hashlib,json,os,stat,subprocess
from cpio_tools import write
R=Path(__file__).resolve().parents[1];base=R/'artifacts/mica/normal'
donor=R/'artifacts/cuttlefish-arm17/modules';original=R/'artifacts/mica/transport-modules';original.mkdir(exist_ok=True)
kout_env=os.environ.get('GOOGLEBOOK_KERNEL_OUT','')
kout=Path(kout_env) if kout_env and Path(kout_env,'modules').is_dir() else None
names=['virtio_pci_legacy_dev.ko','virtio_pci_modern_dev.ko','virtio_pci.ko','virtio_dma_buf.ko','virtio-gpu.ko','virtio_input.ko','virtio_console.ko',
       'system_heap.ko','virtio_blk.ko','rfkill.ko','cfg80211.ko','virt_wifi.ko']
# Protected core modules must be this kernel's own signed builds, and the rest built for it:
# rfkill from the Googlebook's system_dlkm, cfg80211 from its vendor_dlkm (Qualcomm's build for
# this kernel), virt_wifi from the virtual device (it matches that cfg80211 symbol for symbol).
# When GOOGLEBOOK_KERNEL_OUT is provided, replace cfg80211/virt_wifi with our GKI builds and add
# the RTL8851BU Wi-Fi + Bluetooth stack and firmware.
OWN={'rfkill.ko':8188329984}
if not kout:OWN['cfg80211.ko']=8197767168
EXTRA_SIGNED=['libarc4.ko','bluetooth.ko','btbcm.ko']
EXTRA_BUILT=['mac80211.ko','rtw89_core_git.ko','rtw89_usb_git.ko','rtw89_8851b_git.ko','rtw89_8851bu_git.ko','btrtl.ko','btintel.ko','btusb.ko']
if kout:
    names=['virtio_pci_legacy_dev.ko','virtio_pci_modern_dev.ko','virtio_pci.ko','virtio_dma_buf.ko','virtio-gpu.ko','virtio_input.ko','virtio_console.ko',
           'system_heap.ko','virtio_blk.ko','rfkill.ko','cfg80211.ko','virt_wifi.ko',
           'libarc4.ko','mac80211.ko','rtw89_core_git.ko','rtw89_usb_git.ko','rtw89_8851b_git.ko','rtw89_8851bu_git.ko',
           'bluetooth.ko','btrtl.ko','btintel.ko','btbcm.ko','btusb.ko']
e={'lib':(stat.S_IFDIR|0o755,b''),'lib/modules':(stat.S_IFDIR|0o755,b'')};manifest={}
for n in names:
    if kout and n in EXTRA_SIGNED:
        b=(kout/'signed'/n).read_bytes();source='original signed Mica system_dlkm (kernel out)'
    elif kout and (n in EXTRA_BUILT or n in ('cfg80211.ko','virt_wifi.ko')):
        b=(kout/'modules'/n).read_bytes();source='GKI out-of-tree build'
    elif n.startswith('virtio_pci') or n=='virtio_console.ko' or n in OWN:
        b=subprocess.check_output([str(R/'experiments/erofs-utils/1.9.4/bin/dump.erofs'),f'--offset={OWN.get(n,8188329984)}',f'--path=/lib/modules/{n}','--cat',str(R/'artifacts/mica-recovery.raw')]);assert b[:4]==b'\x7fELF'
        p=original/n
        if p.exists():assert p.read_bytes()==b
        else:p.write_bytes(b)
        source='original Mica vendor_dlkm' if n=='cfg80211.ko' else 'original signed Mica system_dlkm'
    else:b=(donor/n).read_bytes();source='Android CI 16373615 virtual-device vendor module'
    e['lib/modules/'+n]=(stat.S_IFREG|0o644,b);manifest[n]={'source':source,'sha256':hashlib.sha256(b).hexdigest()}
if kout:
    fw_root=kout/'firmware'
    e['lib/firmware']=(stat.S_IFDIR|0o755,b'')
    for sub,fn in [('rtw89','rtw8851b_fw-1.bin'),('rtl_bt','rtl8851bu_fw.bin')]:
        e[f'lib/firmware/{sub}']=(stat.S_IFDIR|0o755,b'')
        b=(fw_root/sub/fn).read_bytes()
        e[f'lib/firmware/{sub}/{fn}']=(stat.S_IFREG|0o644,b)
        manifest[f'firmware/{sub}/{fn}']={'source':'pinned upstream firmware','sha256':hashlib.sha256(b).hexdigest()}
for n in ['modules.alias','modules.dep','modules.softdep','modules.options']:
    e['lib/modules/'+n]=(stat.S_IFREG|0o644,(donor/n).read_bytes())
mode,dep=e['lib/modules/modules.dep']
for n in ['virtio_console.ko','system_heap.ko','virtio_blk.ko']:
    if f'/{n}:'.encode() not in dep:dep+=f'\n/lib/modules/{n}:\n'.encode()
if b'/virt_wifi.ko:' not in dep:dep+=b'\n/lib/modules/virt_wifi.ko: /lib/modules/cfg80211.ko /lib/modules/rfkill.ko\n'
if kout:
    extra_deps=[
        '/lib/modules/cfg80211.ko: /lib/modules/rfkill.ko',
        '/lib/modules/libarc4.ko:',
        '/lib/modules/mac80211.ko: /lib/modules/libarc4.ko /lib/modules/cfg80211.ko /lib/modules/rfkill.ko',
        '/lib/modules/rtw89_core_git.ko: /lib/modules/mac80211.ko /lib/modules/libarc4.ko /lib/modules/cfg80211.ko /lib/modules/rfkill.ko',
        '/lib/modules/rtw89_usb_git.ko: /lib/modules/rtw89_core_git.ko /lib/modules/mac80211.ko /lib/modules/libarc4.ko /lib/modules/cfg80211.ko /lib/modules/rfkill.ko',
        '/lib/modules/rtw89_8851b_git.ko: /lib/modules/rtw89_core_git.ko /lib/modules/mac80211.ko /lib/modules/libarc4.ko /lib/modules/cfg80211.ko /lib/modules/rfkill.ko',
        '/lib/modules/rtw89_8851bu_git.ko: /lib/modules/rtw89_usb_git.ko /lib/modules/rtw89_8851b_git.ko /lib/modules/rtw89_core_git.ko /lib/modules/mac80211.ko /lib/modules/libarc4.ko /lib/modules/cfg80211.ko /lib/modules/rfkill.ko',
        '/lib/modules/bluetooth.ko: /lib/modules/rfkill.ko',
        '/lib/modules/btrtl.ko: /lib/modules/bluetooth.ko /lib/modules/rfkill.ko',
        '/lib/modules/btintel.ko: /lib/modules/bluetooth.ko /lib/modules/rfkill.ko',
        '/lib/modules/btbcm.ko: /lib/modules/bluetooth.ko /lib/modules/rfkill.ko',
        '/lib/modules/btusb.ko: /lib/modules/btintel.ko /lib/modules/btbcm.ko /lib/modules/btrtl.ko /lib/modules/bluetooth.ko /lib/modules/rfkill.ko',
    ]
    lines=[l for l in dep.decode().splitlines() if l.strip()]
    existing={l.split(':')[0]:l for l in lines}
    for ed in extra_deps:existing[ed.split(':')[0]]=ed
    dep=('\n'.join(existing.values())+'\n').encode()
e['lib/modules/modules.dep']=(mode,dep)
e['lib/modules/modules.load']=(stat.S_IFREG|0o644,('\n'.join(names)+'\n').encode())
e['lib/modules/modules.load.recovery']=e['lib/modules/modules.load']
data=(base/'vendor_0_platform.cpio').read_bytes()+(base/'init_ramdisk.cpio').read_bytes()+write(e)
blob=subprocess.check_output(['lz4','-l','-c'],input=data)
out=base/'virtio_gpu_signed_transport_initrd.img';assert not out.exists();out.write_bytes(blob)
(base/'virtio_gpu_signed_transport_manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
print(out,len(blob),hashlib.sha256(blob).hexdigest())

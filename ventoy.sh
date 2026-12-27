#!/bin/sh
# Runs only in a private temporary directory. Never attach a host device.
set -eu
iso=$1
sectors=$2
reserve=$3
[ -f stick.raw ] && [ ! -L stick.raw ] || exit 1
bsdtar -xf "$iso" EFI/boot/initrd EFI/boot/vmlinuz
bsdtar -xOf EFI/boot/initrd VTOY/init | sed '/^exec .*switch_root/,$d' > prepare
cat >>prepare <<'EOF'
for d in dev proc sys; do mount -o bind /$d /union/$d; done
cp /install /union/
cp /union/usr/local/sbin/busybox /busybox
chmod +x /busybox
/busybox chroot /union /bin/sh /install
sync
poweroff -f
EOF
printf 'sectors=%s\nreserve=%s\n' "$sectors" "$reserve" > install
cat >>install <<'EOF'
export PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/sbin
/usr/local/sbin/busybox --install /usr/local/sbin/
modprobe ata_piix
modprobe sd_mod
sleep 2
cd /ventoy || exit 1
[ "$(cat /sys/block/sda/size)" = "$sectors" ] || exit 1
ifconfig lo 127.0.0.1 up
sh VentoyWeb.sh >/tmp/web 2>&1 &
sleep 2
post(){ /usr/local/sbin/busybox wget -qO- --post-data="$1" http://127.0.0.1:24680/vtoy/json; }
token=$(post '{"method":"sysinfo"}' | sed -n 's/.*"token" *: *"\([^"]*\)".*/\1/p')
[ -n "$token" ] || exit 1
api(){ post "{\"token\":\"$token\",$1}"; }
api '"method":"get_dev_list","alldev":1'
api '"method":"install","disk":"sda","reserve_space":"'"$reserve"'","partstyle":1,"secure_boot":1,"align_4kb":1'
for i in $(seq 1 60); do
    sleep 1
    if grep -q 'ventoy install success' log.txt; then
        sync
        echo OK >/dev/sdb
        sync
        exit 0
    fi
done
EOF
chmod +x prepare install
printf 'prepare\ninstall\n' | cpio -o -H newc >extra
cat EFI/boot/initrd extra >ram
dd if=/dev/zero of=status.raw bs=1m count=2 2>/dev/null
exec qemu-system-x86_64 -m 1536 -nic none -display none -monitor none -no-reboot \
    -kernel EFI/boot/vmlinuz -initrd ram -append 'console=tty0 debug loglevel=3 rdinit=/prepare panic=1' \
    -drive file=status.raw,format=raw,if=ide,index=1 -drive index=0,file=stick.raw,format=raw,if=ide

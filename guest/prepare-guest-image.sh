#!/bin/sh
# Seed the guests' image, debian-13-nocloud-amd64.qcow2 at the root of the
# repository, for Ansible: sshd, python3, your SSH key for root, and the
# answers to what a first boot asks.
#
# A script, not commands in README.md to paste: -e stops it at the first
# that fails. Those after the mount write as root into the image, and
# without the image there they would write into the host. Run from the repo
# on the LXC host.
#
# It needs /dev/nbd0 free. When it stops halfway, undo what it had done:
#   sudo umount /run/facts-sandbox-guest-image
#   sudo rmdir /run/facts-sandbox-guest-image
#   sudo qemu-nbd --disconnect /dev/nbd0
# Not the last when it stopped at qemu-nbd --connect: /dev/nbd0 is then in
# use by something else.
set -eu

SRC="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="$SRC/debian-13-nocloud-amd64.qcow2"
# Its own directory, not /mnt: on a host others work on, /mnt may be
# theirs. mkdir stops at one a run that stopped halfway left.
ROOTFS=/run/facts-sandbox-guest-image

test -f "$IMAGE" || {
	echo "error: $IMAGE missing; download it first (see README.md)" >&2
	exit 1
}

sudo modprobe nbd max_part=8
# --format: a file that is not a qcow2 image, a page saved in place of the
# download, is refused here and not attached as a raw disk.
sudo qemu-nbd --connect /dev/nbd0 --format=qcow2 "$IMAGE"
# The partitions of a device just connected are not there yet.
sudo udevadm wait --timeout=30 /dev/nbd0p1
sudo mkdir "$ROOTFS"
sudo mount /dev/nbd0p1 "$ROOTFS"

# The image's resolv.conf is a link to a file that is there while it runs:
# apt resolves nothing until the host's stands in for it.
sudo install -D /etc/resolv.conf "$ROOTFS/run/systemd/resolve/stub-resolv.conf"
sudo deb-rootfs.py packages        --dir "$ROOTFS" --name openssh-server python3
sudo deb-rootfs.py authorized_keys --dir "$ROOTFS" --user root
sudo rm -r "$ROOTFS/run/systemd"

# What a first boot asks on the console, answered here: a guest that waits
# for a key starts no sshd.
sudo systemd-firstboot --root="$ROOTFS" --locale=C.UTF-8 --keymap=us \
	--timezone=UTC --root-password-hashed='*' --force

sudo umount "$ROOTFS"
sudo rmdir "$ROOTFS"
sudo qemu-nbd --disconnect /dev/nbd0
echo "seeded $IMAGE"

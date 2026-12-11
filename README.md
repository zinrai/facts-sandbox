# facts-sandbox

The facts family on one host: the services in LXC containers, and two QEMU
guests whose facts they keep. The guests run
[hostfacts](https://github.com/zinrai/hostfacts) and
[hostfacts-dpkg](https://github.com/zinrai/hostfacts-dpkg) and send what
these print to [facts-inventory](https://github.com/zinrai/facts-inventory)
once a day; [facts-ui](https://github.com/zinrai/facts-ui) shows it, and
[facts-trivy-sbom](https://github.com/zinrai/facts-trivy-sbom) writes the
SBOMs Trivy scans. Ansible installs and configures all of it.

![The facts-sandbox on one host](architecture.svg)

The hosts whose facts are kept are guests, not containers: hostfacts reads
a machine's hardware, and a container has its host's. They boot from one
image and differ by what they are started with: a MAC address, by which
the dhcp container gives each its address and its name, and a number of CPUs and an
amount of memory.

The facts family has nothing that sends records: its hosts send them "with
whatever HTTP client they have". Here that is a systemd service and timer
per producer, in
[ansible/node/roles](ansible/node/roles): the producer writes its file with
`-output`, and curl posts it. Why the family sends nothing
itself is in
[facts-design](https://github.com/zinrai/facts-design).

## Prerequisites

On the host:

```
sudo apt install lxc lxc-templates debootstrap nftables qemu-system-x86 qemu-utils ansible curl
```

Tools on PATH:

- [netshed](https://github.com/zinrai/netshed)
- [declxc](https://github.com/zinrai/declxc)
- [deb-rootfs](https://github.com/zinrai/deb-rootfs)
- [imageboot-guest](https://github.com/zinrai/imageboot-guest), the QEMU
  guests

An SSH key of yours in `~/.ssh`: it is what Ansible reaches the containers
and the guests with.

The facts family itself is installed into the containers and the guests by
Ansible, from the packages of its releases; it is not needed on the host.

## Stand up the substrate

```
sudo netshed create -config network.yaml            # the facts0 bridge
sudo declxc create  -f containers.yaml              # 5 stopped containers

# seed each rootfs: your SSH key for root, sshd + python3 for Ansible, and reset
# networking to loopback only so the container does not run a DHCP client on eth0
# (declxc assigns the static IP)
for n in $(grep -oP '(?<=name: )\S+' containers.yaml); do
  sudo deb-rootfs.py packages        --dir /var/lib/lxc/$n/rootfs --name openssh-server python3
  sudo deb-rootfs.py authorized_keys --dir /var/lib/lxc/$n/rootfs --user root
  sudo deb-rootfs.py interfaces      --dir /var/lib/lxc/$n/rootfs
done

sudo declxc start -f containers.yaml
```

## Prepare the guest image

The guests boot from a Debian image with sshd and your SSH key in it.
imageboot-guest boots a prepared image and prepares none, so
[guest/prepare-guest-image.sh](guest/prepare-guest-image.sh) opens the
image on the host and seeds it there, without booting it:

```
curl -fLO https://cloud.debian.org/images/cloud/trixie/latest/debian-13-nocloud-amd64.qcow2
sh guest/prepare-guest-image.sh
```

It needs `/dev/nbd0` free, and stops at the first command that fails; how
to undo a run that stopped is at its head.

The image keeps no `machine-id`: each guest makes its own on its first
boot, which is what tells the records of one from those of the other. The
SSH host keys are the image's, and so the same in every guest.

## Configure the services with Ansible

Each playbook is self-contained (its own `ansible.cfg`, `inventory`, and
`group_vars`). Run them in order:

```
cd ansible/dhcp             && ansible-playbook dhcp.yml             && cd -
cd ansible/postgresql       && ansible-playbook postgresql.yml       && cd -
sudo lxc-attach -n postgresql -- systemctl restart postgresql
cd ansible/facts-inventory  && ansible-playbook facts-inventory.yml  && cd -
cd ansible/facts-ui         && ansible-playbook facts-ui.yml         && cd -
cd ansible/facts-trivy-sbom && ansible-playbook facts-trivy-sbom.yml && cd -
```

Order matters: the guests get their addresses from the dhcp container,
facts-inventory creates its tables in the database when it starts, and
facts-ui reads from facts-inventory. facts-trivy-sbom and Trivy are
installed and neither is run: see [Verify](#verify).

The third line restarts PostgreSQL. Where it listens, and the file that
says whom it lets in, are read at its start alone, and no playbook restarts
a database: that is left to whoever runs it, here and after a change to
either.

facts-inventory and facts-ui listen on their containers' addresses, with
no proxy in front as their READMEs say to put one: facts0 is not reached
from outside the host. The password of the database is in
[ansible/standard/group_vars/facts_database.yml](ansible/standard/group_vars/facts_database.yml),
for the sandbox only.

## Start the guests

Two guests stand in for two hosts, each started as a machine of its own:

- `node-0`: MAC `52:54:00:fa:c7:01`, 1 CPU, 1024 MB, address `10.0.40.101`
- `node-1`: MAC `52:54:00:fa:c7:02`, 2 CPUs, 2048 MB, address `10.0.40.102`

Each guest is a foreground process of imageboot-guest; systemd keeps it in
the background, and its console is in the journal
(`journalctl -u imageboot-guest-node-0`).

```
sudo systemd-run --unit imageboot-guest-node-0 --collect -- imageboot-guest.py up \
    --mac 52:54:00:fa:c7:01 --disk $PWD/node-0.qcow2 \
    --image $PWD/debian-13-nocloud-amd64.qcow2 --bridge facts0 --cpus 1 --memory 1024
sudo systemd-run --unit imageboot-guest-node-1 --collect -- imageboot-guest.py up \
    --mac 52:54:00:fa:c7:02 --disk $PWD/node-1.qcow2 \
    --image $PWD/debian-13-nocloud-amd64.qcow2 --bridge facts0 --cpus 2 --memory 2048
```

The MAC addresses are those the dhcp container knows
([ansible/dhcp/roles/dnsmasq_conf/defaults/main.yml](ansible/dhcp/roles/dnsmasq_conf/defaults/main.yml)):
a guest started with another gets no address. A guest answers SSH half a
minute after it starts.

## Configure the guests with Ansible

```
cd ansible/node && ansible-playbook node.yml && cd -
```

It installs hostfacts and hostfacts-dpkg and a service and a timer for
each. The timers run once a day, and ten seconds after they start: some
twenty seconds after the playbook ends the guests are in the inventory,
without anything else being done.

## Verify

The two guests, each with eight records, seven of hostfacts and one of
hostfacts-dpkg:

```
curl -s 'http://10.0.40.21:8080/api/hosts?host=node&match=prefix'
```

facts-ui is at `http://10.0.40.31:8081` on the host. A search for `node`
by the start of a name finds both guests, and their pages differ in the
CPUs and the memory they were started with. From another machine, forward
a port to it:

```
ssh -L 8081:10.0.40.31:8081 USER@HOST
```

The SBOM of each guest, and what Trivy finds in one:

```
sudo lxc-attach -n facts-trivy-sbom -- facts-trivy-sbom -inventory http://10.0.40.21:8080 -out /root/sbom
sudo lxc-attach -n facts-trivy-sbom -- sh -c 'trivy sbom /root/sbom/node-0.*.cdx.json'
```

facts-trivy-sbom writes into a directory it makes, and stops when it is
there: remove it to write the SBOMs again.

```
sudo lxc-attach -n facts-trivy-sbom -- rm -r /root/sbom
```

To send a guest's records again without waiting for the day to turn:

```
cd ansible/node && ansible node -a 'systemctl start hostfacts.service hostfacts-dpkg.service' && cd -
```

## Tear down

```
sudo systemctl stop 'imageboot-guest-*'
sudo imageboot-guest.py delete --mac 52:54:00:fa:c7:01 --disk ./node-0.qcow2
sudo imageboot-guest.py delete --mac 52:54:00:fa:c7:02 --disk ./node-1.qcow2
sudo declxc destroy -f containers.yaml
sudo netshed delete  -config network.yaml
```

The prepared image stays, for the next time.

## License

This project is licensed under the [MIT License](./LICENSE).

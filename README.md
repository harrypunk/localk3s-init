# Air-gapped single-server K3s with Ansible

This project rebuilds and manages a small LAN K3s cluster using the official
K3s installation script and locally staged release artifacts.

## Architecture

| Inventory host | Kubernetes name | Address | Role |
| --- | --- | --- | --- |
| `linux3.lan` | `center` | `192.168.249.1` | K3s server, SQLite datastore |
| `linux1.lan` | `fedora1` | `192.168.249.3` | K3s agent |
| `linux2.lan` | `fedora2` | `192.168.249.4` | K3s agent |

The server is schedulable and remains the control-plane/datastore single point
of failure. All nodes use embedded containerd. Docker, external PostgreSQL,
MetalLB, and custom K3s systemd units are not used.

K3s ServiceLB and Gateway API CRDs are enabled. Traefik is disabled because
Envoy Gateway provides the HTTP and TCP routing used by the applications.
ServiceLB exposes Envoy through node IPs rather than MetalLB-style virtual IPs.

The existing shared gateway uses these external TCP ports:

- `80` and `443`: HTTP and HTTPS
- `9022`: Gitea SSH, forwarded to Gitea port 22
- `9030`: TiDB, forwarded to TiDB port 4000

Envoy Gateway and application workloads are managed outside this repository.
Install Envoy before restoring HTTPRoute or TCPRoute workloads. Ensure its
images, proxy images, and chart/manifests are available locally.

## Air-gap artifacts

The selected release is configured in `playbook/group_vars/all.yaml`.
The initial target is `v1.37.2+k3s1`. Artifacts are read from `/tmp/k3s` by
default, so the versioned download directory can be linked once:

```sh
ln -sfn "$HOME/Downloads/k3s-v1.37.2" /tmp/k3s
```

The resolved directory must contain:

```text
k3s
k3s-airgap-images-amd64.tar.gz
k3s-install.sh
sha256sum-amd64.txt
```

Set `K3S_ARTIFACT_DIR` to use another location without creating a symlink:

```sh
export K3S_ARTIFACT_DIR="$HOME/Downloads/k3s-v1.37.2"
```

The binary and image archive are checked against pinned SHA-256 values before
installation or upgrade. The playbook also checks the version reported by each
staged binary. Keep the version, selected artifacts, and both hashes in sync
when selecting another release.

Only Ansible built-in modules are required; `community.docker` is no longer
needed. The current Fedora hosts have SELinux disabled. If SELinux is enabled
later, stage and install the appropriate K3s SELinux package before running the
installer in an air-gapped environment.

## Local container registries

Every node receives `/etc/rancher/k3s/registries.yaml` with these HTTP endpoints:

```yaml
mirrors:
  "registry.lan:9002":
    endpoint:
      - "http://registry.lan:9002"
  "git.z.lan:80":
    endpoint:
      - "http://git.z.lan:80"
```

Edit `containerd_http_registries` to change the exact host-and-port list.
Containerd supports `"*"` as a default for all registries, but not partial
hostname patterns such as `*.z.lan`; list each registry explicitly instead of
broadening HTTP access to every registry.

The K3s archive contains K3s system images only. Application and Envoy images
can be published to these local registries or imported separately. Registry DNS
is needed only when pulling images and is not an installation or upgrade
dependency.

Core installation and upgrade do not require local DNS. Agents and the generated
admin kubeconfig use the server inventory address `192.168.249.1`. The optional
`k3s.lan` name and that address are included as TLS SANs.

## Optional Pi-hole DNS and DHCP on center

`playbook/local-dns.yml` manages the standalone Docker Pi-hole on `center`; it is
not part of K3s installation or upgrade. It uses the `pihole-lan` Compose project
in `/home/op/pihole-compose`, with persistent data in `etc-pihole`. The previous
Compose file is backed up before changes.

Link the offline image to the default path, then start the service:

```sh
ln -sfn "$HOME/Downloads/images/pihole2611.tar" /tmp/pihole2611.tar
make local-dns
```

The home-LAN web password defaults to `password123`. Set `PIHOLE_WEB_PASSWORD`
only if you want to override it.

Set `PIHOLE_IMAGE_ARCHIVE` to override the image path. The playbook verifies the
pinned image checksum and loads `pihole:2611` only when necessary. Host networking
allows DHCP broadcasts to work without a relay. DNS listens on port 53, DHCP on
UDP port 67, and the admin interface uses `pihole_web_port` (default `7080`), at
`http://192.168.249.1:7080/admin/`.
It also configures `systemd-resolved` on center to use Pi-hole and disables the
local stub listener. Configure LAN clients or the router to use
`192.168.249.1` for DNS/DHCP, and avoid running a second DHCP server on the LAN.

Ansible is the source of truth for Pi-hole. Configuration lives in
`playbook/group_vars/all.yaml` and the local templates:

- DHCP range `192.168.249.100-120`, with router `192.168.249.1`. Verify that
  center is the intended LAN gateway before enabling another DHCP server.
- Blocklist subscriptions in `pihole_adlists`.
- Wildcard and other custom records through `pihole_dnsmasq_extra`, written as
  `99-extra.conf`.

Fresh data volumes are seeded through `adlists.list`. On every run, Pi-hole's
authenticated API reconciles blocklist subscriptions to exactly the addresses in
`pihole_adlists`, adding missing entries and removing unmanaged entries. Gravity
is updated only when subscriptions change. Updating gravity requires access to
the configured adlist URLs. Dnsmasq-only changes trigger a container restart;
repeated runs do not restart containers or resolved when configuration is
unchanged.

## Rebuild the cluster

**Removal permanently deletes the old cluster, its local datastore, and
local-path persistent-volume data. Verify all backups first.**

Check the inventory, playbooks, and release artifacts before removing the
working cluster:

```sh
make ping
make syntax
make preflight
```

`make preflight` makes no changes. It must succeed before continuing.

For the one-time migration from the old manually installed three-server
cluster, remove it explicitly:

```sh
make legacy-uninstall CONFIRM_DESTROY=destroy-k3s
```

`playbook/legacy-remove.yml` is the one-time migration path for the old manually
installed Docker-based cluster. It generates the official cleanup scripts,
removes only labeled Kubernetes containers, and leaves Docker volumes,
non-Kubernetes containers, and external PostgreSQL data alone. It does not
reboot hosts. This file can be deleted after migration.

Install the new single-server cluster:

```sh
make install
export KUBECONFIG="$HOME/.kubeconfig"
kubectl get nodes -o wide
kubectl get crd gateways.gateway.networking.k8s.io \
  httproutes.gateway.networking.k8s.io \
  tcproutes.gateway.networking.k8s.io
```

The admin kubeconfig is written to `$HOME/.kubeconfig` by default with mode
`0644` and points to `https://192.168.249.1:6443`. Set `K3S_KUBECONFIG` before running
`make install` to select another destination. The server generates the
node-join token dynamically; no shared token is stored in the repository.

After installation:

1. Install Envoy Gateway using locally available charts and images.
2. Restore the GatewayClass, shared Gateway, routes, and applications.
3. Verify that ServiceLB advertises the intended node IPs and that ports 80,
   443, 9022, and 9030 are reachable.
4. Restore application data and update DNS records away from old MetalLB IPs.
5. Retire the old external PostgreSQL service separately only after verifying
   the new cluster and restored applications.

## Upgrades

Back up the SQLite datastore, K3s server state, and application persistent data
before every upgrade. A single server does not provide control-plane redundancy
during the operation.

Download and verify a complete matching artifact set, then update the version
and hashes in `playbook/group_vars/all.yaml`. Point the `/tmp/k3s` symlink or
`K3S_ARTIFACT_DIR` at the new artifacts. Run:

```sh
make upgrade
```

The playbook upgrades the server first and then each agent. It forces the
official installer to restart services so newly staged binaries and configuration
become active. It rejects downgrades, including patch and K3s build downgrades,
and upgrades that skip a Kubernetes minor release. Future upgrades must still
follow the official K3s version-skew requirements.

## Uninstall

```sh
make uninstall CONFIRM_DESTROY=destroy-k3s
```

This uses `/usr/local/bin/k3s-uninstall.sh` on the server and
`/usr/local/bin/k3s-agent-uninstall.sh` on agents. It refuses to run if those
scripts are unavailable; legacy support is intentionally kept separate in
`playbook/legacy-remove.yml`. As documented by K3s, uninstalling deletes local
cluster and local-path data. External datastores and external persistent volumes
are not removed.

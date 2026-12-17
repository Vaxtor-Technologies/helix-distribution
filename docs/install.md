# Install Helix

Use a dedicated Linux host and empty `identity` and `platform` databases.
The signed release starts Caddy and Helix in the reserved `helix-core`
Compose project. This pilot does not convert an existing manual Compose
installation in place.

Run the Bash commands on the Helix server. The package installation
commands are for Ubuntu 24.04 LTS. On other distributions, use their
package instructions.

## Prepare the host

### Find the server address

```bash
cat /etc/os-release
ip -br -4 address show scope global
```

Record the IPv4 address of the interface Helix will listen on, without
the `/` or subnet length.

### Check the command-line tools

```bash
openssl version
command -v bash jq tar gzip curl flock ip sha256sum stat
```

If OpenSSL reports version 3 and every command prints a path, continue.
Otherwise, install the tools and repeat the checks:

```bash
sudo apt update
sudo apt install bash openssl jq tar coreutils gzip curl util-linux iproute2
```

### Check Docker

```bash
sudo docker info --format '{{.ServerVersion}}'
sudo docker compose version
```

If both print a version, continue. If Docker is missing on a fresh
Ubuntu host, install Docker Engine and Compose v2 and repeat the checks:

```bash
sudo apt update
sudo apt install docker.io docker-compose-v2
```

If Docker is installed but the daemon is unavailable, check
`sudo systemctl status docker`. If only Compose is missing, install the
plugin from the same package source as Docker Engine.

### Check PostgreSQL

```bash
psql --version
sudo -u postgres psql -X -d postgres -c 'SHOW server_version;'
```

The second check connects over the local Unix socket. If the server
reports PostgreSQL 18, continue. If PostgreSQL is missing on a fresh
Ubuntu host, configure the [official PostgreSQL APT repository](https://www.postgresql.org/download/linux/ubuntu/):

```bash
sudo apt update
sudo apt install postgresql-common
sudo /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh
```

Install the server and client and repeat the checks:

```bash
sudo apt install postgresql-18 postgresql-client-18
```

If PostgreSQL is already running on a different major version, identify
the cluster Helix will use before provisioning anything. The steps above
are for a fresh host.

## Install the Helix CLI

Use the public installer to select the version announced on the stable
channel. You do not need a GitHub account.

```bash
curl -fsSL "https://vaxtor-technologies.github.io/helix-distribution/install" | sudo bash
```

To select an approved version explicitly, or if no stable version is
announced, replace `0.0.5` with the version in
[GitHub Releases](https://github.com/Vaxtor-Technologies/helix-distribution/releases):

```bash
curl -fsSL "https://vaxtor-technologies.github.io/helix-distribution/install" | sudo bash -s -- --version 0.0.5
```

Run `helix version` to confirm the installed CLI version. To inspect the
installer before running it, download `/install` to a file and run the
downloaded file with `sudo bash`.

If the server cannot download the installer or release, see
[Install from a downloaded package](#install-from-a-downloaded-package).

## Prepare the databases and image access

### Prepare PostgreSQL

For a fresh, dedicated PostgreSQL 18 cluster, use the installed CLI to
create the databases and configure PostgreSQL TLS:

```bash
sudo helix postgres prepare
```

Expect `PostgreSQL databases prepared: identity and platform. TLS verified.`
Installation reuses the saved connection settings and credentials.

See the PostgreSQL reference if you need to
[supply your own passwords](../postgres/README.md#use-your-own-passwords),
[retry an interrupted preparation](../postgres/README.md#automatic-preparation),
or [prepare a DBA-managed cluster](../postgres/README.md#dba-managed-preparation).

### Sign in to the container registry

The release files are public on GitHub. Application images are in the
private registry. Obtain a username and token with `read_registry` access
to the release images. Helix pulls images as root, so run:

```bash
sudo docker login gitlab.vaxtor.com:5050
```

Enter the token at the password prompt. Expect `Login Succeeded`.

### Decide whether to configure backups now

For a dedicated cluster prepared by Helix, you can configure managed
PostgreSQL backups at install time or later. Follow
[Manage PostgreSQL backups](../postgres/README.md#manage-postgresql-backups)
if you want to configure them now. Otherwise, continue with the standard
install below.

## Choose the hostname and HTTPS mode

Pick a stable hostname before running `helix install`. Enter it without
`https://`. Browsers, cameras and Auth use that same name, so set up DNS
to resolve it to the Helix interface from the networks that will use it.
Make ports 80 and 443 reachable from those networks.

- **`private` (default):** Use for an isolated network or VPN. Caddy
  creates an installation CA and issues and renews the HTTPS certificate
  without Internet access. Each HTTPS client must trust the public CA
  certificate once. Keep the CA private key on the server.
- **`public`:** Use a public hostname that the certificate authority can
  validate. Allow the authority to reach port 80 or 443 and allow outbound
  HTTPS. Caddy obtains and renews the certificate through ACME.

## Install and check the server

```bash
sudo helix install
sudo helix status
```

Helix uses the installed CLI's release by default. Enter the hostname
and HTTPS mode you chose. With automatic PostgreSQL preparation, Helix
reuses the interface address and database settings. For a DBA-managed
cluster, supply the bind address, database certificate hostname, port,
CA path and service passwords when prompted.

Helix verifies the downloaded release, pulls the images, prepares Auth
and starts HTTPS before starting the application.

The installer checks HTTPS, both web apps and their runtime settings,
Platform health, Ingestion startup and the Auth issuer. In `helix status`,
check that the expected release is active and no operation is pending.
If installation stops, see [Troubleshoot an installation](operate.md#troubleshoot-an-installation).

To check the Compose containers separately:

```bash
sudo docker ps -a --filter label=com.docker.compose.project=helix-core \
  --format 'table {{.Names}}\t{{.Status}}'
```

Expect long-running services to show `Up` or `Up ... (healthy)`.
One-time initialization tasks should show `Exited (0)`.

## Check a client and sign in

Open the hostname from a client on the network that will use Helix.
For `private` HTTPS, install the public CA certificate on the client
first. Both steps are illustrated below for Windows.

### Check Windows connectivity and DNS

In Windows PowerShell, replace the example values with your server's
address and hostname:

```powershell
Test-NetConnection 192.0.2.10 -Port 443
Resolve-DnsName helix.example.test -Type A
```

If the address is reachable but the name does not resolve, add a DNS
record. For a test on one Windows client, you can instead open the hosts
file as an administrator from PowerShell:

```powershell
Start-Process notepad.exe -Verb RunAs -ArgumentList "$env:SystemRoot\System32\drivers\etc\hosts"
```

Add a line with your server address and hostname, then save:

```text
192.0.2.10  helix.example.test
```

Check connectivity by name in PowerShell:

```powershell
Test-NetConnection helix.example.test -Port 443
```

### Trust the CA on Windows (private HTTPS only)

In the Bash shell on the Helix server, export the public certificate:

```bash
sudo helix ca > "$HOME/helix-root-ca.crt"
```

In Windows PowerShell, copy the file using the same SSH account that
exported it. Replace the example account and address with your own:

```powershell
scp operator@192.0.2.10:helix-root-ca.crt "$env:TEMP\helix-root-ca.crt"
```

After the copy succeeds, import it for your Windows user:

```powershell
certutil -user -addstore Root "$env:TEMP\helix-root-ca.crt"
```

Confirm the prompt if Windows asks. This is a one-time step per Windows
user while the installation keeps the same CA.

### Sign in to both web apps

1. On the Helix server, read the initial credentials privately from the
   root-owned file printed by the installer:

   ```bash
   sudo cat /var/lib/helix/configuration/initial-credentials.txt
   ```

2. Save **Helix initial password** in your password manager and sign in as
   `admin@vaxtor.com` at `https://<helix-hostname>/admin/`. In **Security**,
   change the password, sign in again and update the password manager.
   The file keeps the initial value and also lists a separate Grafana password.
3. Open `https://<helix-hostname>/` with an account that belongs to an active
   organization and has a role for the operation you want to test. The
   initial administrator starts without organization access. For a read-only
   check, use a test account with `PlatformReader` and confirm **Sites** loads.
   If Auth logs `NoOrganizations`, check the account's membership.

## Install from a downloaded package

For an offline host, download the approved release assets on a connected
machine and copy them to the host. Keep the signed package and its three
SQL files together. Run the matching `bootstrap.sh` with `sudo bash`.

On the Helix server, replace `DIR` with the package directory. Pass it to
both commands so they use the same release:

```bash
sudo helix postgres prepare --package DIR
sudo helix install --package DIR
```

Add `--pull` to the install command if the host can pull the private
images using Docker's login. On an offline host, load the images by digest
before installation and omit `--pull`.

Use the same [hostname and HTTPS choices](#choose-the-hostname-and-https-mode)
and [server checks](#install-and-check-the-server) as an online installation.
When the release is active and no operation is pending, you can remove your
download directory after keeping any copy needed for offline recovery.
Installation state lives separately under `/var/lib/helix`.

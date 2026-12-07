# oci-deploy-kit

From a GitHub repo to a live HTTPS site on Oracle Cloud, with automatic deploys on every push.

```
git push → GitHub Actions builds image → GHCR → server pulls it → health check → Caddy serves https://yourapp.com
```

| Piece | What it does |
|---|---|
| `terraform/` | Network, firewall, VM and a reserved public IP. `terraform apply` builds it all; `-replace` rebuilds the server identically and the IP moves with it. |
| `terraform/cloud-init.yaml.tftpl` | First boot: installs Docker and Caddy, opens 80/443 in Oracle's host firewall, creates a locked-down `deploy` user, disables password SSH. |
| `server/deploy-app.sh` | Blue/green deploys: new release starts in the idle slot, must pass `/healthz`, then Caddy switches. A failed release never goes live. `rollback` switches back in seconds. |
| `.github/workflows/deploy.yml` | Builds the image (ARM or x86), tags it with the commit SHA, pushes to GHCR and calls the deploy script over SSH. |
| `example-app/` | A tiny stdlib Python app with `/healthz`, to prove the pipeline end to end. |

## Costs and the $300 trial credits

* The default server (`VM.Standard.A1.Flex`, 2 OCPU / 12 GB ARM, 50 GB disk) fits inside **Always Free** (4 OCPU / 24 GB / 200 GB total). It costs nothing and keeps running after the trial.
* The trial credits are useful as a fallback: if A1 says *Out of host capacity*, switch to `VM.Standard.E4.Flex` (x86) and it is paid from credits. Paid resources are stopped when the 30-day trial ends unless you upgrade to Pay As You Go (upgrading keeps Always Free resources free).
* Reserved public IP, VCN, and Object Storage for state are free at this size.

## 1. One-time setup on your laptop (PowerShell)

```powershell
winget install Hashicorp.Terraform
winget install Oracle.OCI-CLI          # optional, handy for `oci os ns get`
oci setup config                        # creates ~/.oci/config + API key; upload the public key in the console
                                        # (Profile > API keys) if you skip the CLI, create the key there and paste the config it shows

ssh-keygen -t ed25519 -f $HOME\.ssh\oci_admin   -C "you@laptop"
ssh-keygen -t ed25519 -f $HOME\.ssh\oci_deploy  -C "github-deploy" -N '""'
```

## 2. Create the server

```powershell
cd terraform
copy terraform.tfvars.example terraform.tfvars    # fill in region, compartment, the two .pub keys
terraform init
terraform apply
```

Outputs give you `public_ip` and `site_url`. After ~2–3 minutes of first boot, `site_url` shows *"Server is ready. No app deployed yet."* over HTTPS. With an empty `domain`, the URL is `https://<ip-with-dashes>.sslip.io`. To use your own domain, add an `A` record pointing at `public_ip`, set `domain` in tfvars, and rebuild (below).

Check the first boot if something is off:

```bash
ssh -i ~/.ssh/oci_admin ubuntu@<ip>
sudo cloud-init status --long
sudo deploy-app status
```

## 3. Connect the app repo

In the repo you want to deploy (this one works for the demo):

1. Copy `.github/workflows/deploy.yml` into it.
2. **Settings → Secrets and variables → Actions**
   * Secrets: `DEPLOY_HOST` = public IP, `DEPLOY_SSH_KEY` = contents of `oci_deploy` (private key), `DEPLOY_KNOWN_HOSTS` = output of `ssh-keyscan -t ed25519 <ip>`
   * Variables (optional): `IMAGE_PLATFORM` (`linux/amd64` for x86 shapes), `APP_CONTEXT` (folder with the Dockerfile), `BUILD_RUNNER` = `ubuntu-24.04-arm` for fast native ARM builds (free on public repos)
3. Push to `main`. Watch the Actions tab.

The app must listen on `app_port` (default 8080) and answer `GET /healthz` with 2xx. Both are Terraform variables.

App secrets (`DATABASE_URL` and so on) go in `/etc/deploy-app.env` on the server, one `KEY=value` per line, picked up on the next deploy.

## Day-2 commands

```bash
sudo deploy-app status      # which slot is live, which image
sudo deploy-app logs 200
sudo deploy-app rollback    # back to the previous release
```

Rebuild the server from scratch (same IP, same config, ~5 minutes), then re-run the last workflow:

```powershell
terraform apply -replace=oci_core_instance.app
```

Tear everything down: `terraform destroy`.

## Remote state (recommended before using this for clients)

See `terraform/backend.tf.example` — stores state in an OCI Object Storage bucket through the S3-compatible API, so losing your laptop doesn't lose the ability to manage the server.

## Security notes

* The `deploy` user can run exactly one command as root: `/usr/local/bin/deploy-app`. It validates its arguments.
* The GitHub job token used to pull private images is sent over SSH stdin, used once, and never written to the server's disk.
* Containers bind to `127.0.0.1` only; the internet reaches them only through Caddy.
* SSH is key-only. Port 22 is open to the world by default because GitHub's runner IPs change; tighten `ssh_allowed_cidr` if you deploy from a self-hosted runner.

# oci-deploy-kit

**From `git push` to a live HTTPS site on Oracle Cloud, with zero-downtime deploys and a health-checked rollback.**

Terraform builds the server, cloud-init sets it up on first boot, Caddy handles HTTPS, and GitHub Actions deploys every push to `main`. A broken release is caught by its health check and never reaches users.

**Live demo:** https://68-233-115-151.sslip.io  ·  **Video (53 s):** [docs/demo.mp4](docs/demo.mp4)

[![Demo: terraform apply, first deploy, V2 update, rollback and a blocked broken release](docs/demo.gif)](docs/demo.mp4)

---

## How it works

```mermaid
flowchart LR
    subgraph once["Once: terraform apply (from your laptop)"]
        TF[terraform apply] --> OCI[Oracle Cloud API]
        OCI --> NET[VCN, firewall,<br/>reserved IP, VM]
        NET --> CI[cloud-init:<br/>Docker, Caddy, deploy user]
    end

    subgraph push["Every git push to main"]
        GP[git push] --> BUILD[GitHub Actions<br/>build image]
        BUILD --> GHCR[(GHCR<br/>tagged by commit)]
        GHCR --> DEPLOY[deploy-app over SSH<br/>start idle slot]
        DEPLOY --> HC{Health check<br/>/healthz}
        HC -- pass --> CADDY[Caddy switches<br/>HTTPS traffic]
        HC -- fail --> KEEP[Old release<br/>keeps serving]
    end

    CI -. installs .-> DEPLOY
    CADDY --> USER([Visitor])
```

| Step | What happens | Where |
|---|---|---|
| 1. Infrastructure | `terraform apply` creates the network, firewall rules, a VM and a reserved public IP. Delete and rebuild it identically in minutes. | `terraform/` |
| 2. First boot | cloud-init installs Docker and Caddy, opens ports 80/443 in Oracle's host firewall, creates a locked-down `deploy` user, and turns off password SSH. | `terraform/cloud-init.yaml.tftpl` |
| 3. HTTPS | Caddy gets and renews a Let's Encrypt certificate on its own. With no domain set, it uses `<ip>.sslip.io`. | `server/deploy-app.sh` |
| 4. Deploy | Each push builds a Docker image, tags it with the commit SHA, pushes it to GHCR, then SSHes in and runs `deploy-app`. | `.github/workflows/deploy.yml` |
| 5. Blue/green | The new release starts in the idle slot (blue on :8081, green on :8082). Caddy switches only after `/healthz` passes. The previous release is kept stopped for instant rollback. | `server/deploy-app.sh` |

---

## Proof it works

All three tests below ran on the live server.

### 1. Zero-downtime update

Pushing V2 started it in the green slot. It passed its health check, and Caddy switched traffic, with no downtime.

| Before (blue) | After push (green) |
|---|---|
| ![V1 live](docs/images/live-v1.png) | ![V2 live](docs/images/live-v2.png) |

![GitHub Actions deploy job with status output](docs/images/actions-deploy.png)

### 2. Rollback in seconds

Real output from the server:

```text
ubuntu@deploykit:~$ sudo deploy-app status
blue  port 8081  exited   ghcr.io/sujahathmsm/oci-deploy-kit:97e9723451c9
green port 8082  running  ghcr.io/sujahathmsm/oci-deploy-kit:0fca00a013a4  <- LIVE

ubuntu@deploykit:~$ sudo deploy-app rollback
[deploy-app] rolling back to ghcr.io/sujahathmsm/oci-deploy-kit:97e9723451c9 (slot blue)
[deploy-app] waiting up to 60s for http://127.0.0.1:8081/healthz
[deploy-app] app-blue is healthy
[deploy-app] caddy -> 8081 for https://68-233-115-151.sslip.io
[deploy-app] LIVE: ghcr.io/sujahathmsm/oci-deploy-kit:97e9723451c9 (slot blue)
```

Running `rollback` again switches forward to the newer release.

### 3. A broken release is blocked

I changed `/healthz` to return 500 and pushed it.

![Diff: /healthz changed from 200 to 500](docs/images/broken-healthcheck-diff.png)

The deploy failed at the health check, so Caddy was never switched and the site stayed on V2. A `git revert` and push restored a clean release.

![Commit and production deployment marked failed](docs/images/deploy-blocked.png)

---

## Repository layout

```text
.github/workflows/deploy.yml   build -> GHCR -> SSH deploy (copy into any app repo)
terraform/                     VCN, subnet, security list, VM, reserved IP, cloud-init
  cloud-init.yaml.tftpl        first-boot setup
  terraform.tfvars.example     settings template (your real tfvars is git-ignored)
  backend.tf.example           optional remote state in OCI Object Storage
server/deploy-app.sh           blue/green deploy, health check, rollback, status, logs
example-app/                   tiny stdlib Python app with /healthz, for the demo
docs/                          demo video, GIF and screenshots
```

---

## Quick start (Windows, PowerShell)

You need an Oracle Cloud account (Free Tier is fine) and a GitHub account.

### 1. Tools and keys

```powershell
winget install Hashicorp.Terraform        # then open a new PowerShell window

ssh-keygen -t ed25519 -f $HOME\.ssh\oci_admin  -C "you@laptop"     # your login
ssh-keygen -t ed25519 -f $HOME\.ssh\oci_deploy -C "github-deploy"  # GitHub's key: press Enter twice, no passphrase
```

### 2. Oracle API key

In the Oracle Console, go to **Profile → My profile → API keys → Add API key → Generate API key pair**. Download the private key, then click **Add**. Copy the **Configuration file preview** it shows into `$HOME\.oci\config`, and point `key_file` at the key:

```powershell
mkdir $HOME\.oci -Force
move $HOME\Downloads\*.pem $HOME\.oci\oci_api_key.pem
notepad $HOME\.oci\config          # paste the preview, save as "All files" so it isn't config.txt
$cfg = "$HOME\.oci\config"
(Get-Content $cfg) -replace '^key_file=.*', "key_file=$HOME\.oci\oci_api_key.pem" | Set-Content $cfg -Encoding ascii
```

### 3. Settings

```powershell
cd terraform
copy terraform.tfvars.example terraform.tfvars
notepad terraform.tfvars
```

Fill in `region`, `compartment_ocid` (your tenancy OCID, in quotes), and the two `.pub` keys (`Get-Content $HOME\.ssh\oci_admin.pub`). See [Choosing a server](#choosing-a-server-and-what-it-costs) for `shape`.

### 4. Create the server

```powershell
terraform init
terraform plan      # 7 to add
terraform apply
```

After 3–4 minutes, the printed `site_url` shows *"Server is ready. No app deployed yet."* over HTTPS.

### 5. Connect GitHub

In the repo, go to **Settings → Secrets and variables → Actions**.

| Kind | Name | Value |
|---|---|---|
| Secret | `DEPLOY_HOST` | `public_ip` from Terraform |
| Secret | `DEPLOY_SSH_KEY` | `Get-Content -Raw $HOME\.ssh\oci_deploy \| Set-Clipboard` |
| Secret | `DEPLOY_KNOWN_HOSTS` | see below |
| Variable | `IMAGE_PLATFORM` | `linux/amd64` for x86 shapes, `linux/arm64` for A1 |

Windows' `ssh-keyscan` can't negotiate with Ubuntu 24.04. Read the host key from the server instead:

```powershell
$k = ssh -i $HOME\.ssh\oci_admin ubuntu@<ip> "cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub"
"<ip> $k" | Set-Clipboard
```

### 6. Push

Run `git init` in the **repo root**, not in `terraform/`. Otherwise `.gitignore` doesn't apply and your tfvars and state would be committed.

```powershell
git init; git add .; git status     # terraform.tfvars, *.tfstate and .terraform/ must NOT be listed
git commit -m "Initial commit"; git branch -M main
git remote add origin https://github.com/<you>/oci-deploy-kit.git
git push -u origin main
```

The **Actions** tab shows build, then deploy, in about 2 minutes. Then open the site.

To deploy your own app instead, copy `.github/workflows/deploy.yml` into its repo. It needs a `Dockerfile`, must listen on `app_port` (default 8080), and must answer `GET /healthz` with a 2xx.

---

## Choosing a server and what it costs

| Shape | Arch | Cost | Notes |
|---|---|---|---|
| `VM.Standard.A1.Flex` (2 OCPU / 12 GB) | ARM | **Always Free** (up to 4 OCPU / 24 GB in total) | Default. Keeps running after the trial. Often "Out of host capacity" in busy regions. |
| `VM.Standard.E5.Flex` (2 OCPU / 16 GB) | x86 | Roughly $0.10/hour, paid from trial credits | What the live demo runs on. E4 was out of capacity in Hyderabad. |

* On a **Free Trial** account, your card isn't charged unless you upgrade. When the trial ends, paid instances are **reclaimed** and Always Free ones keep running.
* To move between shapes, change `shape`, `ocpus` and `memory_gbs`, run `terraform apply`, and update `IMAGE_PLATFORM`. The reserved IP stays the same.
* If one shape is out of capacity, try others without editing files:
  ```powershell
  foreach ($s in "VM.Standard.E5.Flex","VM.Standard3.Flex","VM.Standard.E6.Flex") {
    terraform apply -auto-approve -var "shape=$s"; if ($LASTEXITCODE -eq 0) { "Created with $s"; break }
  }
  ```
  Then put the shape that worked into `terraform.tfvars`.

---

## Day-2 operations

```bash
sudo deploy-app status          # which slot is live, which image
sudo deploy-app logs 200        # logs of the live container
sudo deploy-app rollback        # switch to the other slot's release
```

* App secrets such as `DATABASE_URL` go in `/etc/deploy-app.env` (`KEY=value` per line). The next deploy picks them up.
* Rebuild the server from scratch, with the same IP and config: `terraform apply -replace=oci_core_instance.app`, then re-run the last workflow.
* Tear everything down: `terraform destroy`.
* Remote state: see `terraform/backend.tf.example`.

---

## Security

* The `deploy` user can run exactly one command as root, `/usr/local/bin/deploy-app`, and it validates its arguments (image references are checked against a strict pattern).
* The GitHub job token used to pull private images is sent over SSH stdin, used once in a throwaway Docker config, and never stored on the server.
* Containers bind to `127.0.0.1`, so they're reachable only through Caddy.
* SSH is key-only, root login is off, and the host key is pinned in CI (`DEPLOY_KNOWN_HOSTS`).
* `terraform.tfvars`, state files and `.terraform/` are git-ignored. `.gitattributes` forces LF on scripts so Windows checkouts can't break bash on the server.

---

## Lessons learned

These problems all came up while building this:

* **Oracle's Ubuntu images block 80/443 in iptables**, even when the cloud security list allows them. cloud-init opens them and saves the rules.
* **"Out of host capacity" happens for paid shapes too.** E4 failed in Hyderabad and E5 worked. Keep the shape a variable.
* **The image architecture must match the server.** An ARM image on x86 fails with `exec format error`, so `IMAGE_PLATFORM` sets the build target.
* **CRLF line endings break shell scripts.** Terraform embeds `deploy-app.sh` from the Windows working copy, so `.gitattributes` keeps it LF.
* **A failed deploy must not destroy the rollback target.** The previous release is parked under another name and put back if the new one fails. A test caught this bug before release.
* **Notepad saves `config` as `config.txt`**, and Windows hides the extension.

---

## Roadmap

- [ ] Remote Terraform state in OCI Object Storage
- [ ] Switch the demo to the free ARM shape before the trial ends
- [ ] Custom domain instead of sslip.io
- [ ] Deploy a real service (an LLM proxy) with the same workflow

Built by Sujahath Siddeek.
